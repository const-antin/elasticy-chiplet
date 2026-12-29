#!/usr/bin/env python3
"""Reproduce the PMUMaxPerformance sweep; see membench.md for usage."""

import argparse
import csv
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import os
from pathlib import Path
import re
import signal
import shutil
import subprocess
import sys
import time
from threading import Event

ROOT = Path(__file__).resolve().parent
PROGRAM = Path("test/Programs/Compiled/PMUMaxPerformance.bsv")
SYSTEM = "src/System/ModernHeteroSystem.bsv"
SIMULATORS = {
    "full": (SYSTEM, "mkModernHeteroSystemTest"),
    "small": ("test/PMUSmallFabric.bsv", "mkPMUSmallFabric"),
}
SIZES = [2**i for i in range(1, 11)]  # N=1 is removed by the compiler.
END = "Printer received end token"
CYCLE = re.compile(r"\[CC:\s*(\d+)\]")
SAVE = re.compile(r"VC Interconnect -> CU \[Port\s+0\]\s+\([^)]*\) to \(4,\s*9\):.*?\bpid:\s*0\b")
DATA = re.compile(r"\bTag_Data\s*(?:<|\{\s*tpl_1:)\s*(?:tagged\s+)?Tag_(?:Tile|Scalar)\b")
PAYLOAD = re.compile(r"\bTag_(Tile|Scalar)\s+'h([0-9a-fA-F]+)\b")
PARAMETER = re.compile(r"\btypedef\s+\d+\s+NUM_TILES_PER_GROUP\s*;")
STORAGE = re.compile(r"\bstorage_limit:\s*\d+")
BUFFER_RANK = re.compile(r"Tag_(?:Bufferize|Shuffle|RetileTranspose)\s+\w+Config\s*\{[^{}]*?\brank:\s*(\d+)")
PMU1_FIELD = re.compile(r"pmu1:\s*tagged\s+Valid\s+\(tagged\s+Tag_Bufferize\s+BufferizeConfig\s*\{[^{}]*(?:\{[^{}]*\}[^{}]*)*\}\)")
ACCUM_RANK = re.compile(r"\baccum_rank:\s*tagged\s+Invalid\b")
REPEAT_CFG = re.compile(r"\brepeat_cfg:\s*RepeatConfig\s*\{[^{}]*\}")
PARALLEL = re.compile(r"\bparallel:\s*tagged\s+Invalid\b")
PASSTHROUGH = re.compile(r"\bpassthrough:\s*False\b")
BUFFERIZE_RANK = re.compile(r"(Tag_Bufferize\s+BufferizeConfig\s*\{[^{}]*?\brank:\s*)\d+")
OUT_SHAPE = re.compile(r"out_shape:\s*vecFromListPad\(.*?, 0\)(?=\s*,\s*stride:)", re.S)
TENSOR_SHAPE = re.compile(r"tensor_shape:\s*vecFromListPad\(.*?, 0\)(?=\s*,\s*out_shape:)", re.S)

CHUNKS = 32                        # the program always emits 32 chunks per stream
TILES = "fromInteger(valueOf(NUM_TILES_PER_GROUP))"
HALF_TILES = "fromInteger(valueOf(TDiv#(NUM_TILES_PER_GROUP, 2)))"
REPEAT_COUNT = 4                   # repeat mode replays each chunk this many times
ACCUM_GROUPS = 8                   # accum_group: 8 groups x 4 chunks == CHUNKS
ACCUM_CHUNKS = CHUNKS // ACCUM_GROUPS
RETILE_N = 2                       # retile block geometry, mirroring PMUParallel{L2B,B2L}Test
RETILE_M = 2
SHUFFLE_REGIONS = 1                # single region (no inter-region store/drain dead time)
SHUFFLE_CHUNKS = 4                 # 4 chunks x masks (1,2,3,4) -> 5*N buffered tiles (5120t = 5 PMUs @ N=1024)
SHUFFLE_MASKS = (1, 2, 3, 4)       # 3 buckets {0,1,2} w/ multi-segment chaining & Top-2 fanout (5 copies / 4 chunks)
SHUFFLE_COPIES_PER_REGION = sum(m.bit_count() for m in SHUFFLE_MASKS)
PARALLEL_RETILE_MODES = ("retile_l2b", "retile_b2l")
TRANSPOSE_RETILE_MODES = ("retile_streamify", "accum_retile", "retile_transpose")


def retile_geometry(tiles):
    """Use the fewest power-of-two column blocks that fit ParallelConfig."""
    if tiles < 2 or tiles % 2:
        raise ValueError("Retile requires an even number of columns, at least two")
    chunks = RETILE_N
    while tiles // chunks > 255:
        chunks *= 2
    if tiles % chunks:
        raise ValueError("Retile columns must divide evenly into column blocks")
    groups = RETILE_M
    # A group must be buffered before its first read. Keep new large fixtures
    # within 4096 tiles (512 spill pages), leaving local SRAM for overlap.
    # Existing N<=256 geometries remain identical to the historical sweep.
    while (CHUNKS // groups) * tiles > 4096:
        groups *= 2
    return {"n": chunks, "m": groups,
            "rows_per_mgroup": CHUNKS // groups,
            "cols_per_chunk": tiles // chunks}


def shape_literal(dims):
    """Build a vecFromListPad(Cons(..)) shape literal; innermost dimension last."""
    body = "Nil"
    for dim in reversed(dims):
        body = f"Cons({dim}, {body})"
    return f"vecFromListPad({body}, 0)"


def retile_mode(direction, rank):
    """A retile (ParallelConfig) sweep in one direction.

    Linear input has shape [rows, columns]. Blocked input has shape
    [row groups, column chunks, rows per group, columns per chunk], matching
    the four stop-token levels in PMUParallelB2LTest. Both contain 32*N tiles.
    """
    return {
        "fields": {
            "rank": rank,
            "repeat_cfg": f"repeat_cfg: RepeatConfig {{ count: 1, rank: {rank}, promotes: False }}",
            "parallel": ("parallel: tagged Valid ParallelConfig { "
                         f"n: {RETILE_N}, m: {RETILE_M}, "
                         f"rows_per_mgroup: {CHUNKS // RETILE_M}, "
                         f"cols_per_chunk: {HALF_TILES}, mode: {direction} }}"),
        },
        # A permutation: every stored tile is read back exactly once.
        "shape": ([CHUNKS, TILES] if direction == "Linear_To_Blocked" else
                  [RETILE_M, RETILE_N, CHUNKS // RETILE_M, HALF_TILES]),
        "save": lambda n: CHUNKS * n,
        "read": lambda n: CHUNKS * n,
        "targets": ("save", "read"),
        # storage_limit 2 cannot hold an m x n block group, so that sweep is skipped.
        "limits": (20,),
        # cols_per_chunk = N / RETILE_N must be a whole number, so N == 1 is excluded.
        "sizes": [n for n in SIZES if n >= RETILE_N],
        "doc": f"Retile {direction} with m={RETILE_M}; column blocks fit the 8-bit width field.",
    }


# Each mode specialises the shared PMUMaxPerformance program and declares the
# exact flit counts a correct run must produce on each port. The issue requires
# tx > 0.9 only on the ports named in "targets", but both are always measured.
MODES = {
    "baseline": {
        "fields": {},
        "shape": None,
        "save": lambda n: CHUNKS * n,
        "read": lambda n: CHUNKS * n,
        "targets": ("save", "read"),
        "limits": (2, 20),
        "sizes": SIZES,
        "doc": "The issue's attached rank-1 baseline.",
    },
    "accum_chunk": {
        # npDrain(2) == 1, so the accumulator drains at the st=1 chunk close, and
        # npSub(2) == 0 rewinds the RMW cursor on every tile: a chunk's N tiles
        # collapse element-wise onto one accumulator slot and emit one tile.
        "fields": {"accum_rank": "accum_rank: tagged Valid 2"},
        "shape": None,
        "save": lambda n: CHUNKS * n,
        "read": lambda n: CHUNKS,
        "targets": ("save",),
        "limits": (2, 20),
        "sizes": SIZES,
        "doc": "Accumulate within a chunk: N tiles -> 1 tile, 32 tiles out.",
    },
    "accum_group": {
        # out_shape [1,1,8,4,N] promotes the 4-chunk group to a real stop-token
        # level (st=2), which the flat baseline shape does not have. npDrain(3) == 2
        # drains at that group close and npSub(3) == 1 rewinds per chunk, so four
        # chunks accumulate element-wise into N tiles per group.
        "fields": {"accum_rank": "accum_rank: tagged Valid 3"},
        "shape": [1, 1, ACCUM_GROUPS, ACCUM_CHUNKS, TILES],
        "save": lambda n: CHUNKS * n,
        "read": lambda n: ACCUM_GROUPS * n,
        "targets": ("save",),
        "limits": (2, 20),
        "sizes": SIZES,
        "doc": f"Accumulate across chunks: {ACCUM_CHUNKS} chunks -> 1, {ACCUM_GROUPS} groups out.",
    },
    "repeat": {
        # rank 1 replays the unit closed by st=1, i.e. one chunk. The baseline's
        # repeat_cfg rank of 2 would never fire: no st=2 exists in that stream.
        "fields": {"repeat_cfg": f"repeat_cfg: RepeatConfig {{ count: {REPEAT_COUNT}, rank: 1, promotes: False }}"},
        "shape": None,
        "save": lambda n: CHUNKS * n,
        "read": lambda n: REPEAT_COUNT * CHUNKS * n,
        "targets": ("read",),
        "limits": (2, 20),
        "sizes": SIZES,
        "doc": f"Replay each chunk {REPEAT_COUNT}x on the read side.",
    },
    "passthrough": {
        # Cut-through streaming. The bufferize self-drains: no read token is ever
        # produced or consumed, and rank/repeat/accum/parallel are all ignored, so
        # every stored tile leaves once with its own st/t_st untouched. Same flit
        # counts as the baseline on both ports, which makes it the direct
        # comparison point for the cost of the self-draining read path.
        "fields": {"passthrough": "passthrough: True"},
        "shape": None,
        "save": lambda n: CHUNKS * n,
        "read": lambda n: CHUNKS * n,
        "targets": ("save", "read"),
        "limits": (2, 20),
        "sizes": SIZES,
        "doc": "Cut-through passthrough: self-draining, no read token, boundaries preserved.",
    },
    "retile_l2b": retile_mode("Linear_To_Blocked", 1),
    "retile_b2l": retile_mode("Blocked_To_Linear", 2),
    "shuffle": {
        "fields": {},
        "shape": [1, SHUFFLE_CHUNKS, 1, TILES],
        "save": lambda n: SHUFFLE_REGIONS * SHUFFLE_CHUNKS * n,
        "read": lambda n: SHUFFLE_REGIONS * SHUFFLE_COPIES_PER_REGION * n,
        "targets": ("save", "read"),
        "limits": (20,),
        "sizes": SIZES,
        "doc": "Single-region multi-bucket MoE shuffle (masks [1,2,3,4] -> 5/4x fanout, 5-PMU neighbor spill at N=1024).",
    },
    "retile_streamify": {
        "fields": {},
        "shape": None,
        "rt_cfg": ("RetileTransposeConfig { data_input_idx: 0, data_output_idx: 0, "
                   "mode: Retile_SplitRows, in_granularity: 16, out_granularity: 8, "
                   "rank: 2, block_tiles: 16, repeat_count: 1 }"),
        "save": lambda n: CHUNKS * n,
        "read": lambda n: 2 * CHUNKS * n,
        "targets": ("read",),
        "limits": (20,),
        "sizes": SIZES,
        "doc": "Transpose-buffer RetileStreamify (SplitRows 16->8: 1 tile in -> 2 half-tiles out).",
    },
    "accum_retile": {
        "fields": {},
        "shape": None,
        "rt_cfg": ("RetileTransposeConfig { data_input_idx: 0, data_output_idx: 0, "
                   "mode: Retile_AccumRows, in_granularity: 8, out_granularity: 16, "
                   "rank: 2, block_tiles: 16, repeat_count: 1 }"),
        "save": lambda n: CHUNKS * n,
        "read": lambda n: (CHUNKS * n) // 2,
        "targets": ("save",),
        "limits": (20,),
        "sizes": SIZES,
        "doc": "Transpose-buffer AccumRetile (AccumRows 8->16: 2 half-tiles in -> 1 full tile out).",
    },
    "retile_transpose": {
        "fields": {},
        "shape": None,
        "rt_cfg": ("RetileTransposeConfig { data_input_idx: 0, data_output_idx: 0, "
                   "mode: Retile_Reblock, in_granularity: 16, out_granularity: 16, "
                   "rank: 1, block_tiles: 16, repeat_count: 1 }"),
        "save": lambda n: CHUNKS * n,
        "read": lambda n: CHUNKS * n,
        "targets": ("save", "read"),
        "limits": (20,),
        "sizes": SIZES,
        "doc": "Transpose-buffer 16x16 diagonal Reblock (32-slot skew banks + barrel rotators).",
    },
}


def _specialize_shuffle_program(source):
    """Add mask AddressStream reader + off-node index-output sink and switch PMU to Tag_Shuffle."""
    pmu_repl = (
        "pmu1: tagged Valid (tagged Tag_Shuffle ShuffleConfig { "
        "data_input_idx: 0, index_input_idx: 1, data_output_idx: 0, index_output_idx: 1, "
        "num_buckets: 128, rank: 3, logical_rank: 1, "
        "index_offset: fromInteger(valueOf(TSub#(SizeOf#(Tile), 64))), "
        "evict_priority: tagged Valid 4 })"
    )
    source, n_pmu = PMU1_FIELD.subn(pmu_repl, source)
    if n_pmu != 1:
        raise ValueError("Expected exactly one pmu1 Tag_Bufferize field to rewrite for shuffle")
    # Route index_output_idx (pid 1) to config_idx_sink at placeholder (7, 9) so only
    # shuffled data tiles enter config_1's local Printer in chip_0.log.
    old_self = (
        "Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, "
        "compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), "
        "y: fromInteger(9) } }, "
    )
    new_sink_target = (
        "Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:2, "
        "compute_type:ComputeType_IO }, pid: 0 }, location: Location{ x: fromInteger(7), "
        "y: fromInteger(9) } }, "
    )
    if source.count(old_self) != 1:
        raise ValueError("Expected one PMU token output target to redirect to shuffle index sink")
    source = source.replace(old_self, new_sink_target, 1)

    extra_cfgs = f"""
function AddressStreamCfg mkShuffleMaskStreamCfg();
    AddressStreamCfg c = defaultAddressStreamCfg();
    c.shape = vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons({SHUFFLE_REGIONS}, Cons({SHUFFLE_CHUNKS}, Nil)))))))), 0);
    c.stride = vecFromListPad(Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Nil)))))))), 0);
    c.base = 1;
    return c;
endfunction
ReconfigurableIO_3META_Config config_mask = ReconfigurableIO_3META_Config {{
    io1: tagged Valid (tagged Tag_AddressStream mkShuffleMaskStreamCfg()),
    mu1: tagged Invalid,
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{{ id:1, compute_type: ComputeType_IO }},
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{{ gpid: GlobalPortID{{ sid: StreamID{{ id:0, compute_type:ComputeType_PMU }}, pid: 1 }}, location: Location{{ x: fromInteger(4), y: fromInteger(9) }} }}, Nil), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{{ x: fromInteger(6), y: fromInteger(9) }},
    order_index: 0
}};
ReconfigurableIO_3META_Config config_idx_sink = ReconfigurableIO_3META_Config {{
    io1: tagged Invalid,
    mu1: tagged Valid (tagged Tag_Printer PrinterConfig {{ input_idx: 0 }}),
    mu2: tagged Invalid,
    mu3: tagged Invalid,
    id: StreamID{{ id:2, compute_type: ComputeType_IO }},
    targets: replicate(tagged Invalid),
    ready: True,
    placement: tagged Valid Location{{ x: fromInteger(7), y: fromInteger(9) }},
    order_index: 0
}};
"""
    anchor = "(* synthesize *)\nmodule mkPackedConfigsSmoke(Empty);"
    if anchor not in source:
        raise ValueError("Cannot locate mkPackedConfigsSmoke anchor for shuffle specialization")
    source = source.replace(anchor, extra_cfgs + anchor, 1)
    enc_anchor = "  1: encoder.writeInstruction(tagged Tag_PMU_3META_COMPUTE config_1);"
    enc_repl = (
        enc_anchor + "\n"
        "  2: encoder.writeInstruction(tagged Tag_IO_3META config_mask);\n"
        "  3: encoder.writeInstruction(tagged Tag_IO_3META config_idx_sink);"
    )
    if enc_anchor not in source:
        raise ValueError("Cannot locate encoder table for shuffle specialization")
    source = source.replace(enc_anchor, enc_repl, 1)
    return source


def parameterize(source, tiles, storage_limit, mode="baseline"):
    if len(PARAMETER.findall(source)) != 1 or len(STORAGE.findall(source)) != 1:
        raise ValueError("Expected exactly one NUM_TILES_PER_GROUP typedef and storage_limit field")
    source = STORAGE.sub(f"storage_limit: {storage_limit}",
                         PARAMETER.sub(f"typedef {tiles} NUM_TILES_PER_GROUP;", source))
    # Only ordinary rank-sized chunks have this simple exact input length.
    # Parallel retile, shuffle, and transpose-retile do not use Bufferize SmallPool.
    hint = 0 if (mode in PARALLEL_RETILE_MODES or mode in TRANSPOSE_RETILE_MODES or mode == "shuffle") else tiles
    source = re.sub(r"\bsize_hint:\s*\d+", f"size_hint: {hint}", source)
    spec = MODES[mode]
    fields, shape = spec["fields"], spec["shape"]
    if mode in PARALLEL_RETILE_MODES:
        geometry = retile_geometry(tiles)
        if geometry["n"] != RETILE_N or geometry["m"] != RETILE_M:
            fields = dict(fields)
            fields["parallel"] = fields["parallel"].replace(
                f"n: {RETILE_N},", f"n: {geometry['n']},", 1).replace(
                    HALF_TILES, str(geometry["cols_per_chunk"])).replace(
                    f"m: {RETILE_M},", f"m: {geometry['m']},", 1).replace(
                    f"rows_per_mgroup: {CHUNKS // RETILE_M},",
                    f"rows_per_mgroup: {geometry['rows_per_mgroup']},", 1)
            if mode == "retile_b2l":
                shape = [geometry["m"], geometry["n"],
                         geometry["rows_per_mgroup"], geometry["cols_per_chunk"]]
    if mode in TRANSPOSE_RETILE_MODES:
        source, n_rt = PMU1_FIELD.subn(
            f"pmu1: tagged Valid (tagged Tag_RetileTranspose {spec['rt_cfg']})", source)
        if n_rt != 1:
            raise ValueError(f"Expected one pmu1 field to rewrite for {mode}")
    elif mode == "shuffle":
        source = _specialize_shuffle_program(source)
    patterns = {"accum_rank": ACCUM_RANK, "repeat_cfg": REPEAT_CFG, "parallel": PARALLEL,
                "passthrough": PASSTHROUGH}
    for field, replacement in fields.items():
        if field == "rank":
            pattern, replacement = BUFFERIZE_RANK, lambda m, r=replacement: f"{m[1]}{r}"
        else:
            pattern = patterns[field]
        source, count = pattern.subn(replacement, source)
        if count != 1:
            raise ValueError(f"Expected exactly one {field} field to specialise for mode {mode}; "
                             f"substituted {count}")
    if shape is not None:
        literal = shape_literal(shape)
        for name, pattern in (("tensor_shape", TENSOR_SHAPE), ("out_shape", OUT_SHAPE)):
            source, count = pattern.subn(f"{name}: {literal}", source)
            if count != 1:
                raise ValueError(f"Expected exactly one {name} to rewrite for mode {mode}; "
                                 f"substituted {count}")
    return source


def point_color(throughput):
    return "green" if throughput >= 0.99 else "yellow" if throughput >= 0.9 else "red"


def measure(lines, expected=None):
    """Count payload transfers over an inclusive cycle window, including gaps."""
    ports = {name: {"count": 0, "first_cycle": None, "last_cycle": None}
             for name in ("save", "read")}
    ended = False
    for line in lines:
        if line.startswith("Error:") or re.search(r"\b(?:FAIL|FATAL):?\s", line):
            raise ValueError(f"Simulation reported an error: {line.strip()}")
        if END in line:
            ended = True
            break
        if not DATA.search(line):
            continue
        name = "save" if SAVE.search(line) else "read" if "Printer received message:" in line else None
        if name is None:
            continue
        match = CYCLE.search(line)
        if match is None:
            raise ValueError(f"Missing cycle in {name} data event")
        cycle = int(match[1])
        port = ports[name]
        if port["last_cycle"] is not None and cycle < port["last_cycle"]:
            raise ValueError(f"Nonmonotonic {name} cycles")
        if port["first_cycle"] is None:
            port["first_cycle"] = cycle
        port["last_cycle"] = cycle
        port["count"] += 1
    if not ended:
        raise ValueError("Incomplete simulation: no Printer end token")
    for name, port in ports.items():
        if port["count"] < 2 or port["last_cycle"] <= port["first_cycle"]:
            raise ValueError(f"Undefined {name} throughput: fewer than two data cycles")
        port["throughput"] = port["count"] / (port["last_cycle"] - port["first_cycle"] + 1)
    if expected is None:
        if ports["save"]["count"] != ports["read"]["count"]:
            raise ValueError(f"Save/read data counts differ: {ports}")
    else:
        for name, want in expected.items():
            if ports[name]["count"] != want:
                raise ValueError(f"Expected {want} {name} data flits, observed {ports[name]['count']}")
    return ports


def measure_retile_groups(lines, size):
    """Supplement the full-window metric with fixed, geometry-defined groups.

    Boundaries come from the retile shape, never from observed idle gaps. This
    describes timing; it does not assume every group was fully ready at first read.
    """
    cycles = []
    ended = False
    for line in lines:
        if END in line:
            ended = True
            break
        if "Printer received message:" in line and DATA.search(line):
            match = CYCLE.search(line)
            if match is None:
                raise ValueError("Missing cycle in retile output")
            cycles.append(int(match[1]))
    if not ended or len(cycles) != CHUNKS * size:
        raise ValueError("Incomplete retile group timing")
    if any(b <= a for a, b in zip(cycles, cycles[1:])):
        raise ValueError("Retile output cycles must increase")
    group_size = retile_geometry(size)["rows_per_mgroup"] * size
    groups = []
    for start in range(0, len(cycles), group_size):
        group = cycles[start:start + group_size]
        groups.append({
            "group": start // group_size, "count": len(group),
            "first_cycle": group[0], "last_cycle": group[-1],
            "throughput": len(group) / (group[-1] - group[0] + 1),
            "idle_cycles_within_group": group[-1] - group[0] - (len(group) - 1),
            "idle_cycles_before_group": None if start == 0 else group[0] - cycles[start - 1] - 1,
        })
    return {"grouping": "rows_per_mgroup * matrix_columns output tiles",
            "groups": groups}


def retile_indices(rows, cols, row_groups, col_chunks):
    """Row-major indices visited by a blocked traversal of a tile matrix."""
    if rows % row_groups or cols % col_chunks:
        raise ValueError("Retile dimensions must divide the matrix")
    block_rows, block_cols = rows // row_groups, cols // col_chunks
    return [row * cols + col
            for group in range(row_groups) for chunk in range(col_chunks)
            for row in range(group * block_rows, (group + 1) * block_rows)
            for col in range(chunk * block_cols, (chunk + 1) * block_cols)]


def add_payloads(payloads, scalar_width):
    """Sum integer tile lanes modulo their width, without cross-lane carries."""
    if any(kind != "Tile" for kind, _ in payloads):
        raise ValueError("Accumulation oracle requires tile payloads")
    values = [value for _, value in payloads]
    mask = (1 << scalar_width) - 1
    result = 0
    for shift in range(0, max((value.bit_length() for value in values), default=0), scalar_width):
        result |= (sum((value >> shift) & mask for value in values) & mask) << shift
    return ("Tile", result)


def accumulation_scalar_width():
    """Require the source's integer lane layout used by Types.add_tile."""
    parameters = (ROOT / "src/Parameters.bsv").read_text()
    types = (ROOT / "src/Types.bsv").read_text()
    scalar = re.search(r"^#define\s+SCALAR_C\s+(\d+)\b", parameters, re.M)
    if scalar is None and re.search(r"^#define\s+SCALAR_C\s+`SIM_SCALAR_BITS\b", parameters, re.M):
        # The normal full-fabric benchmark uses the source default. DAM's
        # separately configured node builds are not benchmark simulators.
        scalar = re.search(r"^`define\s+SIM_SCALAR_BITS\s+(\d+)\b", parameters, re.M)
    lane = re.search(r"\btypedef\s+(\d+)\s+SCALAR_W\s*;", types)
    derived_lane = re.search(r"\btypedef\s+SizeOf#\(Scalar\)\s+SCALAR_W\s*;", types)
    if (scalar is None or (not derived_lane and (lane is None or scalar[1] != lane[1]))
            or "typedef Int#(SCALAR_C) Scalar;" not in parameters):
        raise ValueError("Accumulation oracle requires matching integer Scalar and SCALAR_W widths")
    return int(scalar[1])


def validate_boundaries(lines, size, mode):
    """Check physical/logical stops against reduction, replay, or reshape semantics."""
    tags = {"save": [], "read": []}
    pattern = re.compile(r"Tag_(?:Tile|Scalar)\s+'h[0-9a-fA-F]+,\s*(\d+),\s*(\d+)")
    ends = 0
    for line in lines:
        if END in line:
            ends += 1
        if not DATA.search(line):
            continue
        port = "save" if SAVE.search(line) else "read" if "Printer received message:" in line else None
        if port is None:
            continue
        match = pattern.search(line)
        if match is None:
            raise ValueError(f"Cannot decode {port} stop tokens")
        if port == "read" and ends:
            raise ValueError("Data followed the Printer end token")
        tags[port].append(tuple(map(int, match.groups())))
    if ends != 1:
        raise ValueError(f"Expected one Printer end token, observed {ends}")
    saved = tags["save"]
    if len(saved) != MODES[mode]["save"](size):
        raise ValueError("Unexpected input count for boundary oracle")
    expected = list(saved)
    if mode == "repeat":
        expected = []
        for start in range(0, len(saved), size):
            chunk = saved[start:start + size]
            for repeat in range(REPEAT_COUNT):
                expected.extend((min(st, 1) if repeat + 1 < REPEAT_COUNT else st, tst)
                                for st, tst in chunk)
    elif mode == "accum_chunk":
        expected = [(saved[end][0] - 1, saved[end][1]) for end in range(size - 1, len(saved), size)]
    elif mode == "accum_group":
        expected = []
        for start in range(0, len(saved), ACCUM_CHUNKS * size):
            expected.extend(saved[start:start + size - 1])
            st, tst = saved[start + ACCUM_CHUNKS * size - 1]
            expected.append((st - 1, tst))
    elif mode in PARALLEL_RETILE_MODES:
        geometry = retile_geometry(size)
        order = retile_indices(CHUNKS, size, geometry["m"], geometry["n"])
        if mode == "retile_l2b":
            dims = [geometry["m"], geometry["n"], geometry["rows_per_mgroup"], geometry["cols_per_chunk"]]
            expected = []
            for index, original in enumerate(order):
                count, stop = index + 1, 0
                for extent in reversed(dims):
                    if count % extent:
                        break
                    stop += 1
                    count //= extent
                if index + 1 == len(order):
                    stop = saved[-1][0] + 2
                expected.append((stop, saved[original][1]))
        else:
            expected = [None] * len(saved)
            for source, target in enumerate(order):
                stop = 1 if (target + 1) % size == 0 else 0
                if target + 1 == len(saved):
                    stop = saved[-1][0] - 2
                expected[target] = (stop, saved[source][1])
    elif mode == "shuffle":
        sys.path.insert(0, str(ROOT / "test/golden_model"))
        from pmu_shuffle_model import PhysicalTile, shuffle_physical
        masks = list(SHUFFLE_MASKS) * SHUFFLE_REGIONS
        phys_in = [PhysicalTile(idx, st, tst) for idx, (st, tst) in enumerate(saved)]
        expected = [(t.st, t.t_st) for t in shuffle_physical(phys_in, masks, 1, 2, 0)]
    elif mode == "retile_streamify":
        expected = []
        for st, tst in saved:
            expected.append((0, 0))
            expected.append((st, tst))
    elif mode == "accum_retile":
        expected = []
        for i in range(0, len(saved), 2):
            st1, tst1 = saved[i + 1]
            expected.append((st1 - 2 if st1 >= 2 else 0, tst1))
    elif mode == "retile_transpose":
        expected = []
        for start in range(0, len(saved), 16):
            last_st, last_tst = saved[start + 15]
            expected.extend([(0, 0)] * 15)
            expected.append((last_st, last_tst))
    if tags["read"] != expected:
        mismatch = next((i for i, pair in enumerate(zip(tags["read"], expected)) if pair[0] != pair[1]),
                        min(len(tags["read"]), len(expected)))
        raise ValueError(f"Stop-token mismatch at output {mismatch}: "
                         f"got {tags['read'][mismatch:mismatch+1]}, expected {expected[mismatch:mismatch+1]}")
    return {"status": "passed", "checked_flits": len(expected), "end_tokens": ends}


def validate_payloads(lines, size, mode, scalar_width=None):
    """Check PMU output against its captured input, preserving chunk order.

    Baseline, repeat, and retile preserve payload bits; accumulation performs
    lane-wise modular integer addition, matching the configured Scalar format.
    Counts are checked by measure before this function is called.
    """
    if mode not in MODES:
        raise ValueError(f"No payload oracle for mode {mode}")
    payloads = {"save": [], "read": []}
    save_stops = []
    stop_pattern = re.compile(r"Tag_(?:Tile|Scalar)\s+'h[0-9a-fA-F]+,\s*(\d+),\s*(\d+)")
    for line in lines:
        if END in line:
            break
        if not DATA.search(line):
            continue
        name = "save" if SAVE.search(line) else "read" if "Printer received message:" in line else None
        if name is None:
            continue
        match = PAYLOAD.search(line)
        if match is None:
            raise ValueError(f"Cannot decode {name} payload")
        payloads[name].append((match[1], int(match[2], 16)))
        if name == "save" and mode == "shuffle":
            sm = stop_pattern.search(line)
            if sm is None:
                raise ValueError("Cannot decode save stop tokens for shuffle payload oracle")
            save_stops.append((int(sm[1]), int(sm[2])))
    saved = payloads["save"]
    copies = REPEAT_COUNT if mode == "repeat" else 1
    expected = [payload for start in range(0, len(saved), size)
                for _ in range(copies) for payload in saved[start:start + size]]
    if mode in PARALLEL_RETILE_MODES:
        geometry = retile_geometry(size)
        order = retile_indices(CHUNKS, size, geometry["m"], geometry["n"])
        if len(saved) != len(order):
            raise ValueError("Retile input does not contain one complete matrix")
        if mode == "retile_l2b":
            expected = [saved[index] for index in order]
        else:
            # Each input position names a row-major output position.
            expected = [None] * len(saved)
            for index, payload in zip(order, saved):
                expected[index] = payload
    elif mode == "shuffle":
        sys.path.insert(0, str(ROOT / "test/golden_model"))
        from pmu_shuffle_model import PhysicalTile, shuffle_physical
        if len(saved) != MODES[mode]["save"](size) or len(save_stops) != len(saved):
            raise ValueError("Unexpected shuffle input count")
        phys_in = [PhysicalTile(p, st, tst) for p, (st, tst) in zip(saved, save_stops)]
        masks = list(SHUFFLE_MASKS) * SHUFFLE_REGIONS
        expected = [pt.payload for pt in shuffle_physical(phys_in, masks, 1, 2, 0)]
    elif mode in TRANSPOSE_RETILE_MODES:
        width = accumulation_scalar_width() if scalar_width is None else scalar_width
        row_bits = 16 * width
        row_mask = (1 << row_bits) - 1
        half_bits = 8 * row_bits
        half_mask = (1 << half_bits) - 1
        if mode == "retile_streamify":
            expected = []
            for kind, val in saved:
                expected.append((kind, val & half_mask))
                expected.append((kind, (val >> half_bits) & half_mask))
        elif mode == "accum_retile":
            expected = []
            for i in range(0, len(saved), 2):
                k0, v0 = saved[i]
                _, v1 = saved[i + 1]
                expected.append((k0, (v0 & half_mask) | ((v1 & half_mask) << half_bits)))
        elif mode == "retile_transpose":
            expected = []
            for start in range(0, len(saved), 16):
                blk = saved[start:start + 16]
                for r in range(16):
                    out_val = 0
                    for t in range(16):
                        row_v = (blk[t][1] >> (r * row_bits)) & row_mask
                        out_val |= row_v << (t * row_bits)
                    expected.append((blk[0][0], out_val))
    elif mode in ("accum_chunk", "accum_group"):
        width = accumulation_scalar_width() if scalar_width is None else scalar_width
        if mode == "accum_chunk":
            expected = [add_payloads(saved[start:start + size], width)
                        for start in range(0, len(saved), size)]
        else:
            expected = [add_payloads([saved[start + chunk * size + col]
                                      for chunk in range(ACCUM_CHUNKS)], width)
                        for start in range(0, len(saved), ACCUM_CHUNKS * size)
                        for col in range(size)]
    if len(expected) != len(payloads["read"]):
        raise ValueError("Payload sequence lengths differ")
    for index, (want, got) in enumerate(zip(expected, payloads["read"])):
        if want != got:
            raise ValueError(f"Output payload mismatch at flit {index}: expected {want}, observed {got}")
    return {"status": "passed", "checked_flits": len(expected),
            "oracle": "captured PMU input payloads in mode-specific order"}


def run_logged(command, cwd, log, timeout, stop_at_end=False, cancel=None):
    """Watch a disk log without retaining huge traces; reap the whole process group."""
    env = {**os.environ, "LC_ALL": "C", "LANG": "C"}
    log.parent.mkdir(parents=True, exist_ok=True)
    with log.open("wb") as output, log.open("rb") as reader:
        process = subprocess.Popen(command, cwd=cwd, env=env, stdout=output,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        deadline = time.monotonic() + timeout
        tail = b""
        found = False
        try:
            while True:
                if cancel is not None and cancel.is_set():
                    raise RuntimeError(f"Cancelled; see {log}")
                chunk = reader.read(1024 * 1024)
                tail = tail + chunk
                if stop_at_end and END.encode() in tail:
                    found = True
                    break
                tail = tail[-len(END):]
                status = process.poll()
                if status is not None:
                    # Drain bytes written just before exit before checking the marker.
                    rest = reader.read()
                    found = stop_at_end and END.encode() in tail + rest
                    if found:
                        break
                    if status != 0 or stop_at_end:
                        raise RuntimeError(f"Command exited {status} without successful completion; see {log}")
                    break
                if time.monotonic() >= deadline:
                    raise RuntimeError(f"Timed out after {timeout:g}s; see {log}")
                if not chunk:
                    time.sleep(0.05)
        finally:
            # Best-effort, as in sim/dam/backend.py run_process: once the child
            # has exited, a group we can no longer signal (gone, zombie-only, or
            # its pgid recycled to another owner) must not fail a finished run.
            try:
                os.killpg(process.pid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
            try:
                process.wait(timeout=2)
            except subprocess.TimeoutExpired:
                pass
            # Also terminate descendants if the make parent already exited.
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            process.wait()


def prepare_runtime(root, point_dir):
    """Give each simulation private input files while sharing read-only build assets."""
    runtime = point_dir / "runtime"
    runtime.mkdir(exist_ok=True)
    for name in ("Makefile", "res", "dpi", "build", "src", "test", "bsc-contrib"):
        link = runtime / name
        if link.is_symlink():
            link.unlink()
        link.symlink_to(root / name, target_is_directory=name != "Makefile")
    for path in root.glob("*.hex"):
        shutil.copy2(path, runtime / path.name)
    shutil.copy2(point_dir / "instructions.hex", runtime / "instructions.hex")
    return runtime


def simulate_point(point_dir, size, timeout, cancel, mode="baseline", system="full"):
    spec = MODES[mode]
    # Mode-specific expected flit counts: 32*N stored, and a read count that the
    # mode's transform determines (reduced by accum, multiplied by repeat,
    # preserved by retile). A mismatch means a wrong run -- stale instructions, or
    # cross-talk between concurrent simulations -- not a slow one, so it fails.
    expected = {"save": spec["save"](size), "read": spec["read"](size)}
    topfile, topmodule = SIMULATORS[system]
    # Mock the tensor reads by default. These are throughput measurements --
    # data_flits / (last_data_cycle - first_data_cycle) -- so payload values are
    # irrelevant, and AddressStreamFile reopens the image and rescans from byte
    # zero for every beat (Bluesim has no $fseek), which costs O(byte address)
    # per beat and does not finish at the larger sizes. Real reads would also
    # need a `{file_path_id}.hex` matching the current beat width, and *.hex is
    # gitignored, so a clean checkout has none and every point failed with
    # "cannot open 0.hex". Set SIM_ARGS to override.
    sim_args = os.environ.get("SIM_ARGS", "+mock-tensor-reads")
    run_logged(["make", "b_sim", f"TOPFILE={topfile}", f"TOPMODULE={topmodule}",
                f"SIM_ARGS={sim_args}"],
               point_dir / "runtime", point_dir / "simulation.log", timeout,
               stop_at_end=True, cancel=cancel)
    try:
        with (point_dir / "simulation.log").open() as log:
            measurements = measure(log, expected)
            log.seek(0)
            correctness = validate_payloads(log, size, mode)
            result = {"tiles": size, **measurements, "payload_correctness": correctness}
            if mode in PARALLEL_RETILE_MODES:
                result["retile_geometry"] = retile_geometry(size)
                log.seek(0)
                result["retile_group_timing"] = measure_retile_groups(log, size)
            return result
    except ValueError as error:
        raise ValueError(f"{error}; see {point_dir / 'simulation.log'}") from error


def write_results(out, results):
    results["points"].sort(key=lambda p: p["tiles"])
    temporary = out / "results.json.tmp"
    temporary.write_text(json.dumps(results, indent=2) + "\n")
    temporary.replace(out / "results.json")
    with (out / "results.csv").open("w", newline="") as stream:
        writer = csv.writer(stream)
        writer.writerow(["tiles", "port", "data_flits", "first_cycle", "last_cycle", "flits_per_cycle"])
        for point in results["points"]:
            for name in ("save", "read"):
                p = point[name]
                writer.writerow([point["tiles"], name, p["count"], p["first_cycle"],
                                 p["last_cycle"], p["throughput"]])


def plot_results(out, results):
    os.environ.setdefault("MPLCONFIGDIR", str(out / ".matplotlib"))
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt
    from matplotlib.lines import Line2D

    points = sorted(results["points"], key=lambda p: p["tiles"])
    if not points:
        raise ValueError("No completed points to plot")
    upper = max(1.06, max(p[port]["throughput"] for p in points for port in ("save", "read")) * 1.09)
    legend = [Line2D([], [], marker="o", linestyle="", color=color,
                     markeredgecolor="#333333", label=label)
              for color, label in [("green", "≥ 0.99"), ("yellow", "0.90–<0.99"), ("red", "< 0.90")]]
    for port, title in (("save", "Write port · PMU data input"), ("read", "Read port · Printer output")):
        fig, ax = plt.subplots(figsize=(10, 5.5), layout="constrained")
        xs = [p["tiles"] for p in points]
        ys = [p[port]["throughput"] for p in points]
        ax.plot(xs, ys, color="#94a3b8", linewidth=1.3, zorder=2)
        ax.scatter(xs, ys, c=[point_color(y) for y in ys], edgecolors="#333333", s=65, zorder=3)
        for x, y in zip(xs, ys):
            ax.annotate(f"{y:.3f}", (x, y), xytext=(0, 10), textcoords="offset points", ha="center", fontsize=9)
        ax.set_xscale("log", base=2)
        ax.set_xticks(SIZES, labels=[str(n) for n in SIZES])
        ax.set_xlim(0.8, 1280)
        ax.set_ylim(0, upper)
        ax.set_xlabel("Chunk size · NUM_TILES_PER_GROUP (tiles)")
        ax.set_ylabel("Throughput (data flits / cycle)")
        mode = results.get("mode", "baseline")
        total = len(MODES[mode]["sizes"])
        target = " (target port)" if port in MODES[mode]["targets"] else " (not a target port)"
        ax.set_title(title + f" · mode: {mode}{target}"
                     + f" · rank: {results['buffer_rank']} · storage_limit: {results['storage_limit']}"
                     + f"\n{results.get('system', 'full')} system · {len(points)} / {total} sweep points"
                     + " · first-to-last data flit window",
                     loc="left", pad=14)
        ax.grid(True, alpha=0.2)
        ax.axhline(0.99, color="green", linewidth=0.6, alpha=0.35, linestyle="--")
        ax.axhline(0.90, color="#b59a00", linewidth=0.6, alpha=0.35, linestyle="--")
        ax.legend(handles=legend, loc="lower right", title="Data flits / cycle")
        fig.text(0.5, -0.025, "data_flits / (last_data_cycle − first_data_cycle) · control-only flits excluded",
                 ha="center", fontsize=9)
        for extension in ("png", "svg"):
            fig.savefig(out / f"{port}.{extension}", dpi=180, bbox_inches="tight")
        plt.close(fig)


def fingerprint(system="full"):
    digest = hashlib.sha256()
    paths = [ROOT / PROGRAM, ROOT / "Makefile", ROOT / "res/Include_Makefile.mk"]
    paths += sorted((ROOT / "src").rglob("*.bsv"))
    if system == "small":
        paths.append(ROOT / SIMULATORS[system][0])
    for path in paths:
        digest.update(str(path.relative_to(ROOT)).encode())
        digest.update(path.read_bytes())
    return digest.hexdigest()


def sweep(args, out):
    source = (ROOT / PROGRAM).read_text()
    spec = MODES[args.mode]
    probe = parameterize(source, MODES[args.mode]["sizes"][0], args.storage_limit, args.mode)
    rank_match = BUFFER_RANK.search(probe)
    if rank_match is None:
        raise ValueError("Cannot identify Bufferize rank in the benchmark program")
    flags = (ROOT / "src/DebugFlags.bsv").read_text()
    if not re.search(r"`define\s+DEBUG_INTERCONNECT\s+1\b", flags):
        raise ValueError("Enable DEBUG_INTERCONNECT=1 in src/DebugFlags.bsv for save measurements")
    signature = fingerprint(args.system)
    harness_signature = hashlib.sha256(Path(__file__).read_bytes()).hexdigest()
    topmodule = SIMULATORS[args.system][1]
    simulator = ROOT / f"build/bin/{topmodule}_b_sim.so"
    binary_signature = hashlib.sha256(simulator.read_bytes()).hexdigest()
    results = {"metric": "data_flits / (last_data_cycle - first_data_cycle)",
               "save_destination": {"x": 4, "y": 9, "port": 0},
               "source_sha256": signature, "simulator_sha256": binary_signature,
               "harness_sha256": harness_signature,
               "storage_limit": args.storage_limit, "buffer_rank": int(rank_match[1]),
               "mode": args.mode, "system": args.system,
               "expected_flits": {"save": "32*N", "read": spec["doc"]},
               "target_ports": list(spec["targets"]), "points": []}
    if (args.point or args.resume) and (out / "results.json").exists():
        results = json.loads((out / "results.json").read_text())
        if (results["source_sha256"] != signature or results["simulator_sha256"] != binary_signature
                or results["storage_limit"] != args.storage_limit
                or results.get("mode", "baseline") != args.mode
                or results.get("system", "full") != args.system
                or results.get("harness_sha256") != harness_signature):
            raise ValueError("Sources, simulator, harness, storage limit, or mode differ from saved sweep; "
                             "use a fresh --output directory")
        if args.point:
            results["points"] = [p for p in results["points"] if p["tiles"] != args.point]
    write_results(out, results)
    # A failed rerun must not leave old plots looking like the new measurements.
    for port in ("save", "read"):
        for extension in ("png", "svg"):
            (out / f"{port}.{extension}").unlink(missing_ok=True)
    if not (ROOT / f"build/bin/{topmodule}_b_sim").exists():
        raise ValueError(f"No simulator found at build/bin/{topmodule}_b_sim; build it first")
    generated = ROOT / "build/membench/PMUMaxPerformance.bsv"
    generated.parent.mkdir(parents=True, exist_ok=True)
    instructions = ROOT / "instructions.hex"
    original = instructions.read_bytes() if instructions.exists() else None
    cancel = Event()
    pool = ThreadPoolExecutor(max_workers=args.jobs)
    futures = []
    try:
        completed = {p["tiles"] for p in results["points"]}
        for size in [args.point] if args.point else spec["sizes"]:
            if args.resume and size in completed:
                continue
            print(f"[{args.mode}, storage_limit={args.storage_limit}, {size:4} tiles] "
                  "encoding and simulating…", flush=True)
            point_dir = out / f"tiles_{size:04}"
            point_dir.mkdir(parents=True, exist_ok=True)
            variant = parameterize(source, size, args.storage_limit, args.mode)
            generated.write_text(variant)
            (point_dir / "PMUMaxPerformance.bsv").write_text(variant)
            run_logged(["make", "lightning", f"TOPFILE={generated.relative_to(ROOT)}",
                        "TOPMODULE=mkPackedConfigsSmoke"], ROOT,
                       point_dir / "encode.log", args.build_timeout)
            (point_dir / "instructions.hex").write_bytes(instructions.read_bytes())
            prepare_runtime(ROOT, point_dir)
            futures.append(pool.submit(simulate_point, point_dir, size, args.timeout, cancel, args.mode, args.system))
        for future in as_completed(futures):
            point = future.result()
            results["points"].append(point)
            write_results(out, results)
            print(f"[{args.mode}, storage_limit={args.storage_limit}, {point['tiles']:4} tiles] "
                  f"save={point['save']['throughput']:.6f}, "
                  f"read={point['read']['throughput']:.6f}, "
                  f"data flits={point['save']['count']}", flush=True)
    finally:
        cancel.set()
        pool.shutdown(wait=True, cancel_futures=True)
        if original is None:
            instructions.unlink(missing_ok=True)
        else:
            instructions.write_bytes(original)
    return results


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group()
    modes.add_argument("--point", type=int, choices=SIZES, help="Run only this chunk size; merge into matching saved sweep")
    modes.add_argument("--plot-only", action="store_true", help="Recreate plots from results.json without building or simulating")
    parser.add_argument("--output", type=Path, default=ROOT / "membench_results")
    parser.add_argument("--system", choices=SIMULATORS, default="full",
                        help="small: two-router on-chip diagnostic; full: integration benchmark (default)")
    parser.add_argument("--storage-limit", type=int, choices=(2, 20), help="Run only this storage limit (default: the mode's limits)")
    parser.add_argument("--mode", choices=sorted(MODES), default="baseline",
                        help="; ".join(f"{name}: {spec['doc']}" for name, spec in sorted(MODES.items())))
    parser.add_argument("--resume", action="store_true", help="Keep matching completed points and run only missing points")
    parser.add_argument("--no-plots", action="store_true", help="Save measurements without requiring matplotlib")
    parser.add_argument("--jobs", type=int, default=4, help="Concurrent simulations, each with private inputs (default: 4)")
    parser.add_argument("--timeout", type=float, default=10800, help="Simulation timeout per point, seconds (default: 10800)")
    parser.add_argument("--build-timeout", type=float, default=1800, help="Timeout per build/encoding command, seconds")
    args = parser.parse_args()
    if args.no_plots and args.plot_only:
        parser.error("--no-plots cannot be combined with --plot-only")
    if args.timeout <= 0 or args.build_timeout <= 0 or args.jobs < 1:
        parser.error("Timeouts and jobs must be positive")
    spec = MODES[args.mode]
    if args.storage_limit is not None and args.storage_limit not in spec["limits"]:
        parser.error(f"mode {args.mode} supports storage limits {list(spec['limits'])}, not {args.storage_limit}")
    if args.point is not None and args.point not in spec["sizes"]:
        parser.error(f"mode {args.mode} sweeps {spec['sizes']}, which excludes {args.point}")
    base = args.output.resolve()
    if args.system == "small":
        base = base / "small"
    # Keep the baseline layout exactly as the committed results expect it, and
    # give every other mode its own subtree.
    if args.mode != "baseline":
        base = base / args.mode
    try:
        limits = [args.storage_limit] if args.storage_limit is not None else list(spec["limits"])
        for limit in limits:
            args.storage_limit = limit
            out = base / f"storage_limit_{limit}"
            out.mkdir(parents=True, exist_ok=True)
            results = json.loads((out / "results.json").read_text()) if args.plot_only else sweep(args, out)
            if not args.no_plots:
                plot_results(out, results)
    except (OSError, ValueError, RuntimeError, ImportError) as error:
        print(f"membench: {error}", file=sys.stderr)
        return 1
    except KeyboardInterrupt:
        print("membench: interrupted; stopped child processes and restored instructions.hex", file=sys.stderr)
        return 130
    print(f"Saved measurements{' and plots' if not args.no_plots else ''} to {base}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
