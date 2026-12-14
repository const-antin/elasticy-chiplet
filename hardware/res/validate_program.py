#!/usr/bin/env python3
"""
Pre-compilation validator for BSV compiled programs.

Checks:
  1a) Placement type: config is placed on correct tile type for its group tag
  1b) Placement conflict: no two configs at the same (x,y) without distinct order_index
  2)  Parallel config sanity (n/m ranges, accum mutual exclusion)
  3)  Dataflow: every configured (non-Invalid) unit's input port must have a
      producer (an external target feeding it, or an upstream unit in the same
      group writing it). Catches dead units (e.g. a Printer tapping a port that
      nothing fills) that never receive an end token and hang the program.

Self-gates: silently exits 0 if the file does not contain writeInstruction.
"""

import re
import sys
import json
import os
import shlex
from collections import defaultdict

def hardware_defines(build_definitions):
    """Read the same -D values passed to BSC."""
    tokens = iter(shlex.split(build_definitions))
    defines = {}
    for token in tokens:
        if token == "-D":
            definition = next(tokens, "")
        elif token.startswith("-D"):
            definition = token[2:]
        else:
            continue
        name, _, value = definition.partition("=")
        defines[name] = value or "1"
    return defines


def hardware_geometry(build_definitions):
    """Read fabric dimensions while preserving legacy return values."""
    defines = hardware_defines(build_definitions)
    if "CHIPLET_SYSTEM" not in defines:
        return 4, 1, 1, False
    n = int(defines.get("CHIPLET_GRID_N", "1"))
    x = int(defines.get("CHIPLET_GRID_X", "2"))
    y = int(defines.get("CHIPLET_GRID_Y", "2"))
    if min(n, x, y) <= 0 or x * (2*n+1+int("HYBRID_HIERARCHICAL" in defines)) > 128 or y * (2*n+2) > 128:
        raise ValueError("invalid chiplet grid or global coordinate overflow")
    return n, x, y, True

# Multi-chip arrangement (mirrors Parameters.bsv). The fabric is a CHIPS_X x CHIPS_Y
# grid of GRID_N tiles laid into one absolute coordinate space; each chip is offset by
# (cx * per-chip-width, cy * per-chip-height).
GRID_N, CHIPS_X, CHIPS_Y, CHIPLET_MODE = hardware_geometry(os.environ.get("BSC_DEFS", ""))
HIERARCHICAL = CHIPLET_MODE and "HYBRID_HIERARCHICAL" in hardware_defines(os.environ.get("BSC_DEFS", ""))

# A design file states the fabric outright instead of deriving it from GRID_N, which
# cannot express a chip whose nodes are not all copies of one tile. When one is
# selected, it -- not the formulas below -- is what the hardware was built from.
DESIGN_PATH = os.environ.get("ELASTICY_DESIGN") or None


def design_tile_coords(path):
    """Tile type -> coordinates, straight from a design's tile map."""
    with open(path) as handle:
        grid = json.load(handle)["grid"]
    coords = {}
    for y, row in enumerate(grid):
        for x, tile in enumerate(row):
            if tile != "Rsv":
                coords.setdefault(tile, set()).add((x, y))
    return coords

# ---------------------------------------------------------------------------
# Fabric model  (mirrors ModernHeteroSystemImports.bsv for GRID_N)
# ---------------------------------------------------------------------------

def per_chip_width(n):
    return 2 * n + 1 + int(HIERARCHICAL)


def per_chip_height(n):
    return 2 * n + 2


def expand_multichip(base_coords, n):
    """Replicate per-chip local coords across the CHIPS_X x CHIPS_Y chip grid."""
    w = per_chip_width(n)
    h = per_chip_height(n)
    out = set()
    for (x, y) in base_coords:
        for cx in range(CHIPS_X):
            for cy in range(CHIPS_Y):
                out.add((x + cx * w, y + cy * h))
    return out

def gen_io_coords(n):
    coords = set()
    for i in range(n):
        coords.add((2 * i + 1, 0))            # top row
    for i in range(n):
        coords.add((0, 2 * i + 1))            # left column
    for i in range(n):
        coords.add((2 * i + 1, 2 * n + 1))    # bottom row
    return coords


def gen_mmu_coords(n):
    coords = set()
    for row in range(n):
        for col in range(n):
            coords.add((2 * col + 1, 2 * row + 1))
    return coords


def gen_pmu_coords(n):
    coords = set()
    num_pmu = n * (2 * n + 1)
    for i in range(num_pmu):
        r = i % n
        q = i // n
        if q % 2 == 0:
            x = 2 * r + 2
        else:
            x = 2 * r + 1
        y = q + 1
        coords.add((x, y))
    return coords


def gen_cu_coords(n):
    coords = set()
    for row in range(n):
        for col in range(n):
            coords.add((2 * col + 2, 2 * row + 2))
    return coords


TAG_TO_TILE = {
    "IO_3META":            "IO",
    "IO_3META_PMU":        "IO",
    "PMU_3META_COMPUTE":   "PMU",
    "MATMUL_2BUF_1BUF":   "MMU",
    "COMPUTE_DIRECT":      "CU",
    "COMM":                "COMM",
    "META_CHAIN_3":        "MU",
}

CT_MAP = {
    "ComputeType_IO":  "IO",
    "ComputeType_PMU": "PMU",
    "ComputeType_MMU": "MMU",
    "ComputeType_CU":  "CU",
    "ComputeType_COMM": "COMM",
    "ComputeType_MU":  "MU",
}

# ---------------------------------------------------------------------------
# Parser
# ---------------------------------------------------------------------------

_CONFIG_RE = re.compile(
    r"Reconfigurable(\w+)_Config\s+(config_\w+)\s*="
    r"\s*Reconfigurable\1_Config\s*\{([^;]*)\};",
    re.DOTALL,
)

_SID_RE = re.compile(
    r"id:\s*StreamID\{\s*id:\s*(\d+)\s*,\s*compute_type:\s*(ComputeType_\w+)"
)

_PLACE_RE = re.compile(
    r"placement:\s*tagged\s+Valid\s+Location\{\s*"
    r"x:\s*fromInteger\((\d+)\)\s*,\s*y:\s*fromInteger\((\d+)\)"
)

_ORDER_RE = re.compile(r"order_index:\s*(\d+)")

_GPID_RE = re.compile(
    r"GlobalPortID\s*\{\s*sid:\s*StreamID\s*\{\s*id:\s*(\d+)\s*,"
    r"\s*compute_type:\s*(ComputeType_\w+)\s*\}\s*,\s*pid:\s*(\d+)\s*\}"
)

_TARGET_LOC_RE = re.compile(
    r"TargetLoc\s*\{\s*gpid:\s*" + _GPID_RE.pattern +
    r"\s*,\s*location:\s*Location\s*\{\s*x:\s*fromInteger\((\d+)\)"
    r"\s*,\s*y:\s*fromInteger\((\d+)\)\s*\}\s*\}"
)

_PARALLEL_BLOCK_RE = re.compile(
    r"parallel:\s*tagged\s+Valid\s+ParallelConfig\s*\{([^}]*)\}"
)
# ParallelConfig's fields (Configs.bsv: n, m, rows_per_mgroup, cols_per_chunk,
# mode) are matched independently rather than as one fixed sequence, since
# every real literal has rows_per_mgroup/cols_per_chunk between m and mode --
# a rigid "n: X, m: Y, mode: Z" sequence (the old _PARALLEL_RE) never matches
# real configs, silently disabling every check below it.
_PARALLEL_FIELD_RE = {
    "n": re.compile(r"(?<!\w)n:\s*(\d+)"),
    "m": re.compile(r"(?<!\w)m:\s*(\d+)"),
    "rows_per_mgroup": re.compile(r"rows_per_mgroup:\s*(\d+)"),
    "cols_per_chunk": re.compile(r"cols_per_chunk:\s*(\d+)"),
    "mode": re.compile(r"mode:\s*(\w+)"),
}
_STORAGE_LIMIT_RE = re.compile(r"storage_limit:\s*(\d+)")

# Mirrors Parameters.bsv's MAX_PARALLEL_HEADS typedef.
MAX_PARALLEL_HEADS = 256
_ACCUM_RANK_RE = re.compile(r"accum_rank:\s*tagged\s+Valid\s+(\d+)")
_BUFFERIZE_RANK_RE = re.compile(r"BufferizeConfig\s*\{[^}]*rank:\s*(\d+)")
_REPEAT_CFG_RE = re.compile(
    r"repeat_cfg:\s*RepeatConfig\s*\{\s*"
    r"count:\s*(\d+)\s*,\s*rank:\s*(\d+)\s*,\s*promotes:\s*(\w+)\s*\}"
)


def _extract_balanced_braces(text, open_brace_idx):
    """text[open_brace_idx] must be '{'. Returns (inner_text, index_just_past_the_matching_close_brace)."""
    depth = 0
    i = open_brace_idx
    n = len(text)
    while i < n:
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return text[open_brace_idx + 1 : i], i + 1
        i += 1
    return text[open_brace_idx + 1 :], n  # unterminated; best effort


def parse_bufferize_configs(body):
    """Extract BufferizeConfig details from a config body string."""
    results = []
    # BufferizeConfig nests RepeatConfig{...}/ParallelConfig{...}, so a
    # non-greedy "{(.+?)}" regex stops at the FIRST closing brace (one of
    # those inner structs), truncating the body -- and without re.DOTALL a
    # multi-line literal (virtually all real ones) doesn't match at all,
    # silently disabling every check below (n/m ranges, accum exclusion,
    # storage_limit sizing). Scan matching braces instead so this is correct
    # regardless of nesting or line breaks.
    for head_m in re.finditer(r"Tag_Bufferize\s+BufferizeConfig\s*\{", body):
        open_idx = head_m.end() - 1
        buf_body, end_idx = _extract_balanced_braces(body, open_idx)
        full_text = body[head_m.start() : end_idx]
        cfg = {}

        rank_m = re.search(r"(?<!\w)rank:\s*(\d+)", buf_body)
        cfg["rank"] = int(rank_m.group(1)) if rank_m else None

        par_block_m = _PARALLEL_BLOCK_RE.search(full_text)
        if par_block_m:
            par_body = par_block_m.group(1)
            n_m = _PARALLEL_FIELD_RE["n"].search(par_body)
            m_m = _PARALLEL_FIELD_RE["m"].search(par_body)
            rpm_m = _PARALLEL_FIELD_RE["rows_per_mgroup"].search(par_body)
            cpc_m = _PARALLEL_FIELD_RE["cols_per_chunk"].search(par_body)
            mode_m = _PARALLEL_FIELD_RE["mode"].search(par_body)
            cfg["parallel_n"] = int(n_m.group(1)) if n_m else None
            cfg["parallel_m"] = int(m_m.group(1)) if m_m else None
            cfg["parallel_rows_per_mgroup"] = int(rpm_m.group(1)) if rpm_m else None
            cfg["parallel_cols_per_chunk"] = int(cpc_m.group(1)) if cpc_m else None
            cfg["parallel_mode"] = mode_m.group(1) if mode_m else None
        else:
            cfg["parallel_n"] = None
            cfg["parallel_m"] = None
            cfg["parallel_rows_per_mgroup"] = None
            cfg["parallel_cols_per_chunk"] = None
            cfg["parallel_mode"] = None

        sl_m = _STORAGE_LIMIT_RE.search(buf_body)
        cfg["storage_limit"] = int(sl_m.group(1)) if sl_m else None

        accum_m = _ACCUM_RANK_RE.search(buf_body)
        cfg["accum_rank"] = int(accum_m.group(1)) if accum_m else None

        rep_m = _REPEAT_CFG_RE.search(full_text)
        cfg["repeat_count"] = int(rep_m.group(1)) if rep_m else 0
        cfg["repeat_rank"] = int(rep_m.group(2)) if rep_m else 0

        results.append(cfg)
    return results


def parse_targets(body):
    m = re.search(r"^\s*targets:\s*(.+)$", body, re.MULTILINE)
    if not m:
        return []
    targets_text = m.group(1)
    results = []
    for gp in _GPID_RE.finditer(targets_text):
        prefix = targets_text[: gp.start()]
        port_idx = prefix.count("Cons(") - 1
        results.append(
            {
                "port_idx": port_idx,
                "target_sid": int(gp.group(1)),
                "target_type": CT_MAP.get(gp.group(2), gp.group(2)),
                "pid": int(gp.group(3)),
            }
        )
    return results


def strip_comments(text):
    """Blank out // line comments and /* */ block comments by replacing them
    with spaces (newlines preserved), so character offsets and line numbers are
    unchanged. Prevents commented-out config fields from being parsed."""
    out = []
    i, n = 0, len(text)
    while i < n:
        c = text[i]
        nxt = text[i + 1] if i + 1 < n else ""
        if c == "/" and nxt == "/":
            while i < n and text[i] != "\n":
                out.append(" ")
                i += 1
        elif c == "/" and nxt == "*":
            out.append("  ")
            i += 2
            while i < n and not (text[i] == "*" and i + 1 < n and text[i + 1] == "/"):
                out.append("\n" if text[i] == "\n" else " ")
                i += 1
            if i < n:
                out.append("  ")
                i += 2
        else:
            out.append(c)
            i += 1
    return "".join(out)


def parse_configs(text):
    configs = []
    for m in _CONFIG_RE.finditer(text):
        tag_name = m.group(1)
        config_name = m.group(2)
        body = m.group(3)
        line_no = text[: m.start()].count("\n") + 1

        cfg = {
            "name": config_name,
            "tag": tag_name,
            "tile_type": TAG_TO_TILE.get(tag_name, "UNKNOWN"),
            "line": line_no,
            "body": body,
        }

        sid_m = _SID_RE.search(body)
        if sid_m:
            cfg["stream_id"] = int(sid_m.group(1))
            cfg["compute_type"] = CT_MAP.get(sid_m.group(2), sid_m.group(2))
        else:
            cfg["stream_id"] = -1
            cfg["compute_type"] = "UNKNOWN"

        place_m = _PLACE_RE.search(body)
        cfg["placement"] = (
            (int(place_m.group(1)), int(place_m.group(2))) if place_m else None
        )

        order_m = _ORDER_RE.search(body)
        cfg["order_index"] = int(order_m.group(1)) if order_m else 0

        cfg["targets"] = parse_targets(body)
        cfg["bufferize_configs"] = parse_bufferize_configs(body)
        configs.append(cfg)
    return configs


# ---------------------------------------------------------------------------
# Checks
# ---------------------------------------------------------------------------

def check_placements(configs, n):
    errors = []
    if DESIGN_PATH:
        found = design_tile_coords(DESIGN_PATH)
        valid = {kind: found.get(kind, set()) for kind in ("IO", "PMU", "MMU", "CU", "COMM")}
    else:
        valid = {
            "IO":  expand_multichip(gen_io_coords(n), n),
            "PMU": expand_multichip(gen_pmu_coords(n), n),
            "MMU": expand_multichip(gen_mmu_coords(n), n),
            "CU":  expand_multichip(gen_cu_coords(n), n),
            "COMM": expand_multichip({(2*n+1,0)}, n) if HIERARCHICAL else set(),
        }
    coord_types = {}
    for tile_type, coords in valid.items():
        for c in coords:
            coord_types.setdefault(c, []).append(tile_type)

    for cfg in configs:
        xy = cfg["placement"]
        if xy is None:
            continue
        expected = cfg["tile_type"]
        if expected == "MU":
            errors.append(
                f"ERROR [placement] line {cfg['line']}: {cfg['name']} "
                f"({cfg['compute_type']} stream {cfg['stream_id']}) is a META_CHAIN "
                f"group but no MU tiles exist in the fabric"
            )
            continue
        if xy not in valid.get(expected, set()):
            actual = coord_types.get(xy, ["nothing"])
            errors.append(
                f"ERROR [placement] line {cfg['line']}: {cfg['name']} "
                f"({cfg['compute_type']} stream {cfg['stream_id']}) placed at "
                f"({xy[0]}, {xy[1]}) but that is a {'/'.join(actual)} tile, "
                f"not a {expected} tile"
            )

    groups = defaultdict(list)
    for cfg in configs:
        if cfg["placement"] is not None:
            groups[cfg["placement"]].append(cfg)
    for xy, cfgs in groups.items():
        if len(cfgs) <= 1:
            continue
        orders = [c["order_index"] for c in cfgs]
        names = [c["name"] for c in cfgs]
        # Scheduler convention: order_index 0 is the first/unordered phase
        # (always eligible); later phases use 1, 2, ... gated by
        # resource_order_level. Sharing a tile therefore requires DISTINCT
        # order indices, with 0 allowed for exactly one config.
        if len(orders) != len(set(orders)):
            errors.append(
                f"ERROR [placement] line {cfgs[0]['line']}: multiple configs at "
                f"({xy[0]}, {xy[1]}): {', '.join(names)} have duplicate "
                f"order_index values {orders}"
            )
    return errors


def check_parallel_configs(configs):
    errors = []
    for cfg in configs:
        for buf in cfg.get("bufferize_configs", []):
            n = buf.get("parallel_n")
            m = buf.get("parallel_m")
            if n is None:
                continue

            label = f"line {cfg['line']}: {cfg['name']}"

            # Must track Parameters.bsv's MAX_PARALLEL_HEADS: the PMU holds
            # this many VPStorageLoc cursors live per parallel Bufferize
            # (BSV_PMU.bsv `rg_parallel_heads`), so it is a structural limit.
            if n < 1 or n > MAX_PARALLEL_HEADS:
                errors.append(
                    f"ERROR [parallel] {label}: parallel_n={n} must be 1..{MAX_PARALLEL_HEADS}"
                )
            if m < 1 or m > MAX_PARALLEL_HEADS:
                errors.append(
                    f"ERROR [parallel] {label}: parallel_m={m} must be 1..{MAX_PARALLEL_HEADS}"
                )
            # Accumulation publishes one matrix trigger and advances m-groups
            # internally; it does not need one token parking slot per group.
            # Both modes still need all matrix heads in vr_all_row_heads.
            mode = buf.get("parallel_mode")
            rows_per_mgroup = buf.get("parallel_rows_per_mgroup")
            heads_per_mg = rows_per_mgroup if mode == "Linear_To_Blocked" else n
            if heads_per_mg is not None:
                if not 1 <= heads_per_mg <= MAX_PARALLEL_HEADS:
                    errors.append(
                        f"ERROR [parallel] {label}: heads per m-group={heads_per_mg} "
                        f"must be 1..{MAX_PARALLEL_HEADS}"
                    )
                if heads_per_mg * m > MAX_PARALLEL_HEADS:
                    errors.append(
                        f"ERROR [parallel] {label}: matrix needs {heads_per_mg * m} "
                        f"heads, exceeding the {MAX_PARALLEL_HEADS}-entry layout table"
                    )

            # storage_limit must hold an entire m-group's rows open at once
            # (BSV_PMU.bsv's heads_per_mg: Blocked_To_Linear holds n rows per
            # m-group; Linear_To_Blocked holds rows_per_mgroup). This is a
            # hard structural floor -- undersizing it means the read can
            # never even complete one m-group's first chunk_col pass without
            # running out of storage mid-read (GH #10 follow-up: with
            # storage_limit below this floor, later matrices in a stream
            # wedge partway through storing, even after the admission-control
            # credit-accounting fix in ReconfigurableMemoryUnit.bsv).
            mode = buf.get("parallel_mode")
            rows_per_mgroup = buf.get("parallel_rows_per_mgroup")
            storage_limit = buf.get("storage_limit")
            if mode is not None and rows_per_mgroup is not None and storage_limit is not None:
                heads_per_mg = rows_per_mgroup if mode == "Linear_To_Blocked" else n
                if storage_limit < heads_per_mg:
                    errors.append(
                        f"ERROR [parallel] {label}: storage_limit={storage_limit} is "
                        f"too small for {mode} parallel config (n={n}, "
                        f"rows_per_mgroup={rows_per_mgroup}); needs at least "
                        f"{heads_per_mg} (the number of storage rows held open per "
                        f"m-group), or the parallel read can never complete a "
                        f"chunk_col pass without exhausting storage"
                    )
    return errors


def check_cross_edge_budget(configs, n):
    """Credit-less cross-chip streaming budget (see CrossChipCompilerRequirements.md).

    Only the DATA edges are bridged between chips and each chip edge has a single
    egress/ingress tile pair, so at most ONE concurrent cross-edge stream is allowed per
    edge per phase (order_index). A stream "crosses" when a config targets another config
    whose placement lands on a different chip. We also flag non-adjacent (multi-hop)
    crossings, which the fabric cannot do in a single hop -- they must be relayed through
    an egress/ingress pair on every intermediate chip.
    """
    # Credit-preserving ChipletSystem uses routed, backpressured boundary
    # links, not the legacy one-stream ingress/egress resource model below.
    if CHIPLET_MODE:
        return []
    errors = []
    w, h = per_chip_width(n), per_chip_height(n)

    def chip_of(xy):
        return (xy[0] // w, xy[1] // h)

    place = {}
    for cfg in configs:
        if cfg["placement"] is not None:
            place[(cfg["stream_id"], cfg["compute_type"])] = cfg["placement"]

    counts = defaultdict(list)
    for cfg in configs:
        src = cfg["placement"]
        if src is None:
            continue
        src_chip = chip_of(src)
        for t in cfg["targets"]:
            tkey = (t["target_sid"], t["target_type"])
            if tkey == (cfg["stream_id"], cfg["compute_type"]):
                continue  # self-loop
            tpos = place.get(tkey)
            if tpos is None:
                continue
            tgt_chip = chip_of(tpos)
            if tgt_chip == src_chip:
                continue
            dcx = tgt_chip[0] - src_chip[0]
            dcy = tgt_chip[1] - src_chip[1]
            if abs(dcx) + abs(dcy) != 1:
                errors.append(
                    f"ERROR [cross-edge] line {cfg['line']}: {cfg['name']} targets "
                    f"{t['target_type']}:{t['target_sid']} on non-adjacent chip "
                    f"{tgt_chip} from {src_chip}; single-hop crossing impossible -- "
                    f"relay through an egress/ingress pair on each intermediate chip."
                )
                continue
            edge = ("E" if dcx == 1 else "W" if dcx == -1 else "S" if dcy == 1 else "N")
            counts[(src_chip, edge, cfg["order_index"])].append(cfg["name"])

    for (chip, edge, phase), names in counts.items():
        if len(names) > 1:
            errors.append(
                f"ERROR [cross-edge] chip {chip} edge {edge} phase {phase}: "
                f"{len(names)} concurrent cross-chip streams ({', '.join(names)}), "
                f"but each edge supports at most 1 per phase (single egress/ingress "
                f"pair). Use a different edge, a different phase, or a placement change."
            )
    return errors


# ---------------------------------------------------------------------------
# Intra-group dataflow model
#
# A group is a fixed pipeline of slots: each slot reads its config's input
# port(s) from the previous stage's port FIFOs and writes its output port(s)
# to the next stage. Ports a slot does not touch pass through unchanged; a port
# a slot consumes is absorbed (single-consumer FIFO) and no longer available
# downstream. Stage 0's ports are seeded by every external target that points
# at this group's stream (incl. its own self-loop targets).
#
# A configured (non-Invalid) slot whose input port has no producer -- neither
# an external feed nor an upstream slot's output on that port -- can never
# receive data or an end token, so it never reports done and wedges the whole
# program. (Exactly the dead-printer bug: a Printer tapping the PMU's
# data_input port, which the PMU consumes, so the printer's port is empty.)
# ---------------------------------------------------------------------------

# Slot order per group tag (matches the internal_fifos[k] -> [k+1] pipeline in
# the Reconfigurable_*.bsv group modules).
PIPELINE = {
    "IO_3META":          ["io1", "mu1", "mu2", "mu3"],
    "IO_3META_PMU":      ["io1", "mu1", "mu2", "mu3", "pmu1"],
    "PMU_3META_COMPUTE": ["pmu1", "mu1", "mu2", "mu3", "cu1"],
    "MATMUL_2BUF_1BUF": ["pmu1", "pmu2", "mmu1", "cu1", "pmu3"],
    "META_CHAIN_3":      ["mu1", "mu2", "mu3"],
    "COMPUTE_DIRECT":    ["cu1", "cu2", "mu1"],
}

_SLOT_NAMES = ["io1", "pmu1", "mmu1", "mu1", "mu2", "mu3", "cu1", "cu2"]

# For each unit tag: (input port fields, output port fields). Each field is
# ("scalar"|"maybe"|"vec", field_name). Mirrors decode*Indices in Configs.bsv.
UNIT_PORTS = {
    # Memory
    "Bufferize":   ([("scalar", "data_input_idx"), ("token", "token_input_idx")],
                    [("scalar", "data_output_idx"), ("token", "token_output_idx")]),
    # Meta
    "AccumRetile": ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "Broadcast":   ([("scalar", "input_idx")], [("vec", "output_idx")]),
    "Flatten":     ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "ExpandRef":   ([("scalar", "input_data"), ("scalar", "input_ref")], [("scalar", "output_idx")]),
    "Partition":   ([("scalar", "sel_idx"), ("scalar", "input_idx")], [("vec", "output_idx")]),
    "Promote":     ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "PromoteOuter": ([("vec", "input_idx")], [("scalar", "output_idx")]),
    "Reassemble":  ([("scalar", "sel_fifo_idx"), ("vec", "input_idx")], [("scalar", "output_idx")]),
    "RepeatStatic": ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "RepeatRef":   ([("scalar", "input_data"), ("scalar", "input_ref")], [("scalar", "output_idx")]),
    "Reshape":     ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "Rotate":      ([("scalar", "input_idx")], [("vec", "output_idx")]),
    "TiledReshape": ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "RetileStreamify": ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "Counter":     ([("maybe", "input_idx")], [("scalar", "output_idx")]),
    "Printer":     ([("scalar", "input_idx")], []),
    "ParallelHelper": ([("scalar", "input_idx")], [("vec", "output_idx")]),
    "ParallelSync": ([("vec", "input_idx")], [("vec", "output_idx")]),
    "Parallelize": ([("scalar", "input_idx")], [("vec", "output_idx")]),
    "Deparallelize": ([("vec", "input_idx")], [("scalar", "output_idx")]),
    "Threshold":   ([("scalar", "input_idx")], [("scalar", "data_output_idx"), ("scalar", "pred_output_idx")]),
    "EagerMerge":  ([("vec", "data_inputs"), ("vec", "selector_inputs")],
                    [("scalar", "output_idx"), ("scalar", "selector_output_idx")]),
    # IO
    "AR_Linear":   ([], [("scalar", "output_idx")]),
    "AR_Dynamic":  ([("scalar", "pulse_in_idx")], [("scalar", "output_idx")]),
    "AR_Random":   ([("scalar", "addr_in_idx")], [("scalar", "output_idx")]),
    "AW_Linear":   ([("scalar", "input_idx")], []),
    "AW_Random":   ([("scalar", "input_addr_idx"), ("scalar", "input_data_idx")], []),
    "SelectGen":   ([], [("scalar", "output_idx")]),
    "MetaDataGen": ([], [("scalar", "output_idx")]),
    # Compute
    "UnaryMap":    ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    "BinaryMap":   ([("vec", "input_idx")], [("scalar", "output_idx")]),
    "AccumLogicalTile": ([("scalar", "input_idx"), ("scalar", "partial_input_idx")],
                     [("scalar", "output_idx"), ("scalar", "partial_output_idx")]),
    "Accum":       ([("scalar", "input_idx")], [("scalar", "output_idx")]),
    # Matmul
    "GemmNode":    ([("scalar", "a_input_idx"), ("scalar", "b_input_idx"), ("scalar", "c_input_idx")],
                    [("scalar", "a_output_idx"), ("scalar", "b_output_idx"), ("scalar", "c_output_idx")]),
}

# Units whose inputs are NOT required to have an in-fabric producer: GemmNode
# boundary PEs (is_top/is_left) take their a/b/c operands from systolic edges
# or zero-initialized partials, so requiring a feed would be a false positive.
_EXEMPT_INPUT_TAGS = {"GemmNode"}
# Per-field input exemptions: the AccumLogicalTile partial-sum port is a feedback
# lane that may be looped back externally or zero-initialized.
_EXEMPT_INPUT_FIELDS = {
    "AccumLogicalTile": {"partial_input_idx"},
}


# Fallback map: some configs write a slot as `tagged Valid (XxxConfig {...})`
# without the union's `tagged Tag_Xxx` prefix (notably matmul mmu1 BinaryMap).
# Recognize the operator by its config struct name in that case.
_CONFIG_STRUCT_TO_TAG = {
    "BufferizeConfig": "Bufferize",
    "AccumRetileConfig": "AccumRetile",
    "BroadcastConfig": "Broadcast",
    "ExpandRefConfig": "ExpandRef",
    "FlattenConfig": "Flatten",
    "PartitionConfig": "Partition",
    "PromoteConfig": "Promote",
    "PromoteOuterConfig": "PromoteOuter",
    "ReassembleConfig": "Reassemble",
    "RepeatStaticConfig": "RepeatStatic",
    "RepeatRefConfig": "RepeatRef",
    "ReshapeConfig": "Reshape",
    "RotateConfig": "Rotate",
    "TiledReshapeConfig": "TiledReshape",
    "TiledRetileStreamifyConfig": "RetileStreamify",
    "CounterConfig": "Counter",
    "PrinterConfig": "Printer",
    "ParallelHelperConfig": "ParallelHelper",
    "ParallelSyncConfig": "ParallelSync",
    "ParallelizeConfig": "Parallelize",
    "DeparallelizeConfig": "Deparallelize",
    "ThresholdConfig": "Threshold",
    "EagerMerge2": "EagerMerge",
    "UnaryMapConfig": "UnaryMap",
    "BinaryMapConfig": "BinaryMap",
    "AccumulateLogicalTileConfig": "AccumLogicalTile",
    "AccumulateConfig": "Accum",
    "GemmNodeConfig": "GemmNode",
    "AR_LinearCfg": "AR_Linear",
    "AR_DynCfg": "AR_Dynamic",
    "AR_RandCfg": "AR_Random",
    "AW_LinearCfg": "AW_Linear",
    "AW_RandCfg": "AW_Random",
    "SelectGenCfg": "SelectGen",
    "MetaDataGenCfg": "MetaDataGen",
}


def _scalar_field(seg, name):
    m = re.search(r"(?<!\w)" + re.escape(name) + r"\s*:\s*(?:fromInteger\()?\s*(\d+)", seg)
    return int(m.group(1)) if m else None


def _maybe_field(seg, name):
    m = re.search(
        r"(?<!\w)" + re.escape(name) + r"\s*:\s*tagged\s+Valid\s+(?:fromInteger\()?\s*(\d+)",
        seg,
    )
    return int(m.group(1)) if m else None


def _vec_field(seg, name, full_text=""):
    """Extract port indices from a vector field: vecFromListPad([Cc]ons(..[Nn]il),
    pad), a bare [Cc]ons(..) literal, or a named variable holding one (resolved
    from full_text). Handles `tagged Valid N` (Maybe vectors) and bare `N`."""
    m = re.search(r"(?<!\w)" + re.escape(name) + r"\s*:\s*", seg)
    if not m:
        return []
    rest = seg[m.end():]
    # If the value is a bare identifier (a named Vector variable), resolve it to
    # its `ident = ...;` definition elsewhere in the file.
    id_m = re.match(r"\s*([A-Za-z_]\w*)\s*[,)}\]]", rest)
    if id_m:
        dm = re.search(
            r"(?<!\w)" + re.escape(id_m.group(1)) + r"\s*=\s*([^;]*);", full_text
        )
        if dm:
            rest = dm.group(1)
    cm = re.search(r"[Cc]ons\(.*?[Nn]il", rest, re.DOTALL)
    if not cm:
        return []
    chunk = cm.group(0)
    ports = [int(x) for x in re.findall(r"tagged\s+Valid\s+(?:fromInteger\()?\s*(\d+)", chunk)]
    if not ports:
        ports = [int(x) for x in re.findall(r"\b(\d+)\b", chunk)]
    return ports


def _collect_ports(seg, specs, full_text=""):
    ports = []
    for kind, name in specs:
        if kind == "scalar":
            v = _scalar_field(seg, name)
            if v is not None:
                ports.append((name, v))
        elif kind == "token":
            # Numeric token lanes occur in older generated programs.
            v = _maybe_field(seg, name)
            if v is None:
                v = _scalar_field(seg, name)
            if v is not None:
                ports.append((name, v))
        elif kind == "maybe":
            v = _maybe_field(seg, name)
            if v is not None:
                ports.append((name, v))
        elif kind == "vec":
            for v in _vec_field(seg, name, full_text):
                ports.append((name, v))
    return ports


def parse_slots(body, pipeline):
    """Return [(slot_name, unit_tag_or_None, slot_text)] in pipeline order.
    unit_tag is None for Invalid slots."""
    positions = []
    for sn in _SLOT_NAMES:
        m = re.search(r"(?<!\w)" + sn + r"\s*:\s*tagged\s+(Valid|Invalid)", body)
        if m:
            positions.append((m.start(), sn, m.group(1), m.end()))
    positions.sort()

    info = {}
    for i, (start, sn, validity, mend) in enumerate(positions):
        seg_end = positions[i + 1][0] if i + 1 < len(positions) else len(body)
        info[sn] = (validity, body[mend:seg_end])

    result = []
    for sn in pipeline:
        if sn not in info:
            continue
        validity, seg = info[sn]
        if validity == "Invalid":
            result.append((sn, None, ""))
        else:
            tag_m = re.search(r"tagged\s+Tag_(\w+)", seg)
            if tag_m:
                tag = tag_m.group(1)
            else:
                tag = None
                for sname, t in _CONFIG_STRUCT_TO_TAG.items():
                    if re.search(r"(?<!\w)" + sname + r"\s*\{", seg):
                        tag = t
                        break
            result.append((sn, tag, seg))
    return result


def check_unit_inputs(configs, full_text):
    """Producer/consumer pairing for every configured operator, in two levels:

      Level 1 (between groups): each external target feeds the destination
        group's input port (= the target's pid). These seed the group's
        head-of-pipeline ports.

      Level 2 (within a group): the slots form an ordered pipeline. Walking it
        in order, each operator's input port must be available -- produced by
        an upstream slot, fed from outside, or by the operator's own output (an
        in-place/feedback self-loop). A consumed port is absorbed; produced
        ports become available to later slots (so op2 reading port 0 after op1
        consumed-and-rewrote port 0 is fine, but op2 reading a port op1 merely
        consumed is not).

    A consumer with no matching producer is a dead unit: it never receives data
    or an end token and hangs the program (the dead-printer bug).
    """
    errors = []

    # ----- Level 1: between groups -------------------------------------------
    # Local stream IDs require the physical destination from TargetLoc.
    # Bare GlobalPortID literals remain supported for legacy globally-unique
    # IDs, but cannot make a same-ID consumer at another location look fed.
    external_in = defaultdict(set)
    located = list(_TARGET_LOC_RE.finditer(full_text))
    for m in located:
        sid = int(m.group(1))
        ctype = CT_MAP.get(m.group(2), m.group(2))
        xy = (int(m.group(4)), int(m.group(5)))
        external_in[(sid, ctype, xy)].add(int(m.group(3)))
    for m in _GPID_RE.finditer(full_text):
        if any(loc.start() <= m.start() < loc.end() for loc in located):
            continue
        sid = int(m.group(1))
        ctype = CT_MAP.get(m.group(2), m.group(2))
        external_in[(sid, ctype, None)].add(int(m.group(3)))

    # ----- Level 2: within each group (ordered operator pipeline) ------------
    for cfg in configs:
        pipeline = PIPELINE.get(cfg["tag"])
        if pipeline is None:
            continue

        slots = parse_slots(cfg["body"], pipeline)

        # If the group contains an operator type this validator doesn't know
        # (e.g. a removed/renamed op like CacheBufferize in stale programs), we
        # cannot model its produced/consumed ports, so skip the whole group
        # rather than emit false positives for downstream slots.
        if any(tag is not None and tag not in UNIT_PORTS for _, tag, _ in slots):
            continue

        key = (cfg["stream_id"], cfg["compute_type"])
        fed = set(external_in.get((*key, cfg["placement"]), set()))
        fed.update(external_in.get((*key, None), set()))

        for slot_name, tag, seg in slots:
            if tag is None:
                continue  # Invalid slot: ports pass through untouched
            spec = UNIT_PORTS.get(tag)
            in_specs, out_specs = spec
            in_ports = _collect_ports(seg, in_specs, full_text)    # [(field, port)]
            out_ports = _collect_ports(seg, out_specs, full_text)  # [(field, port)]

            # A PMU whose repeat count >= 1 self-loops its token INTERNALLY
            # (rg_self_loop_repeat > 0 in ReconfigurableMemoryUnit.bsv): the
            # token in/out ports carry no inter-operator data and are not wired
            # through the fabric, so drop both. (count == 0 uses external
            # interconnect loopback, so the token ports are real and kept.)
            if tag == "Bufferize":
                count = _scalar_field(seg, "count")
                if count is not None and count >= 1:
                    in_ports = [(f, p) for f, p in in_ports if f != "token_input_idx"]
                    out_ports = [(f, p) for f, p in out_ports if f != "token_output_idx"]

            own_out = {p for _, p in out_ports}

            if tag not in _EXEMPT_INPUT_TAGS:
                exempt_fields = _EXEMPT_INPUT_FIELDS.get(tag, set())
                for field_name, port in in_ports:
                    if field_name in exempt_fields:
                        continue
                    if port not in fed and port not in own_out:
                        errors.append(
                            f"ERROR [dataflow] line {cfg['line']}: {cfg['name']} "
                            f"{slot_name} (Tag_{tag}) reads input port {port} "
                            f"({field_name}), but nothing produces data on that "
                            f"port -- no external target feeds it and no upstream "
                            f"unit in the group writes it. This unit can never "
                            f"receive an end token and will hang the program."
                        )

            # Consumed ports are absorbed; produced ports become available to
            # later stages.
            fed = (fed - {p for _, p in in_ports}) | own_out

    return errors


# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

def main():
    if len(sys.argv) < 2:
        print("Usage: validate_program.py <bsv_file>", file=sys.stderr)
        sys.exit(1)

    filepath = sys.argv[1]
    if not os.path.exists(filepath):
        print(f"File not found: {filepath}", file=sys.stderr)
        sys.exit(1)

    with open(filepath, "r") as f:
        text = f.read()

    if "writeInstruction" not in text:
        sys.exit(0)

    # Blank comments so commented-out config fields are not parsed (offsets and
    # line numbers are preserved by strip_comments).
    text = strip_comments(text)

    configs = parse_configs(text)
    if not configs:
        print(
            f"WARNING: {filepath} has writeInstruction but no configs parsed",
            file=sys.stderr,
        )
        sys.exit(0)

    errors = (
        check_placements(configs, GRID_N)
        + check_parallel_configs(configs)
        + check_cross_edge_budget(configs, GRID_N)
        + check_unit_inputs(configs, text)
    )

    if errors:
        print(f"\n=== Program validation FAILED for {filepath} ===\n")
        for e in errors:
            print(f"  {e}")
        print(f"\n  {len(errors)} error(s) found. Fix these before compiling.\n")
        sys.exit(1)
    else:
        print(
            f"=== Program validation PASSED for {filepath} "
            f"({len(configs)} configs checked) ==="
        )
        sys.exit(0)


if __name__ == "__main__":
    main()
