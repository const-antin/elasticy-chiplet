#!/usr/bin/env python3
"""
Emit `{file_path_id}.hex` for hwsim pre-pack LinearAddressReader / SelectGen.

With `--plan` (written by `pnr --dfsim-only` from the post-downtile graph), each
entry has `file_path_id`, `total_tiles`, and optional `reader_kind`:
  - `address_reader` (default): f32 big-endian hex from `LinearOffChipLoad_{id}.npy`
  - `select_gen`: u128 multihot hex from `SelectGen_{id}.npy`
  - `metadata_gen`: raw u32 hex (eight digits) from `MetadataGen_{id}.npy`,
    one line per element, matching unified AddressStream metadata reads.
    A legacy SelectGen fixture can explicitly request `metadata_bits: 128`.
    Values remain integers, not float-encoded.

`select_gen` and `metadata_gen` carry control-flow data (selectors, indices, seq
lens) with no safe placeholder value, so they ALWAYS load the real compile-time
`.npy` sidecar regardless of `--random`/`--from-npy` — and this script exits
nonzero if that sidecar is missing, rather than silently skipping the file.
`--random`/`--from-npy` only choose the mode for `address_reader` tensor data.

Usage:
  python3 scripts/emit_dfsim_reader_hex.py --out-dir DIR --pb graph.pb --plan dfsim_reader_hex_plan.json

  # Random f32 placeholders for AddressReaders (default when neither --from-npy nor --random given):
  python3 scripts/emit_dfsim_reader_hex.py ... --plan PLAN.json --random

  # Real compile-time sidecars for AddressReaders too (run_flow --dfsim-real-hex / HWSIM_DFSIM_REAL_HEX=1):
  python3 scripts/emit_dfsim_reader_hex.py ... --plan PLAN.json --from-npy
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import struct
import sys
from pathlib import Path

import numpy as np

# 128-bit multihot selectors (matches hwsim_ser select_gen_hex_len = 128 // 4).
SELECT_GEN_HEX_WIDTH = 32


def _repo_root() -> Path:
    return Path(__file__).resolve().parent.parent


def _ensure_step_tl_paths() -> None:
    root = _repo_root()
    st = root / "step_tl" / "src"
    for p in (st, st / "step_py", st / "sim", st / "proto"):
        s = str(p)
        if s not in sys.path:
            sys.path.insert(0, s)


def _total_tiles_from_out_shape(out_shape: list[int], max_rank: int = 8) -> int:
    total = 1
    for dim in out_shape[:max_rank]:
        if dim == 0:
            continue
        total *= max(int(dim), 1)
    return total


def _f32_hex_line(value: float) -> str:
    return struct.pack(">f", float(value)).hex()


def _control_bf16_hex_line(value: float) -> str:
    """Synthetic full physical tile: one finite placeholder replicated in 256 lanes.

    This is control execution, not a packed real tensor or accuracy reference.
    Metadata bypasses this conversion and remains exact integer payload.
    """
    bits = struct.unpack(">I", struct.pack(">f", value))[0]
    if bits & 0x7f800000 == 0x7f800000 and bits & 0x007fffff:
        lane = (bits >> 16) | 0x40
    else:
        lane = ((bits + 0x7fff + ((bits >> 16) & 1)) >> 16) & 0xffff
    return f"{lane:04x}" * 256


def _metadata_hex_line(value: int, *, bits: int = 32) -> str:
    """Preserve u32 payloads in unified metadata or explicit legacy transport."""
    if bits not in (32, 128):
        raise ValueError("metadata transport must be 32 or 128 bits")
    return f"{int(value) & 0xFFFFFFFF:0{bits // 4}x}"


def _values_for_n_tiles(
    flat: np.ndarray, n_tiles: int, oid: int, dtype=np.float32
) -> np.ndarray:
    flat = flat.ravel()
    if flat.size >= n_tiles:
        return flat[:n_tiles].astype(dtype)
    if n_tiles == 1:
        return np.array([flat[0]], dtype=dtype)
    raise ValueError(
        f"op id={oid}: need {n_tiles} stream tiles but npy has only {flat.size} elements"
    )


def _random_f32_tiles(n_tiles: int, seed: int, oid: int) -> np.ndarray:
    """Deterministic per-reader stream (dfsim-only; not tied to saved tensors)."""
    rng = np.random.default_rng(seed + oid * 1_000_003)
    return rng.standard_normal(n_tiles).astype(np.float32)


def _npy_path_for_reader(out_dir: Path, oid: int, reader_kind: str) -> Path:
    if reader_kind == "select_gen":
        return out_dir / f"SelectGen_{oid}.npy"
    if reader_kind == "metadata_gen":
        return out_dir / f"MetadataGen_{oid}.npy"
    return out_dir / f"LinearOffChipLoad_{oid}.npy"


def _multihot_row_to_hex(row: np.ndarray, hex_width: int = SELECT_GEN_HEX_WIDTH) -> str:
    # PMU bucket i and step-perf selection i both use bit i.
    value = sum(1 << i for i, v in enumerate(row.ravel()) if int(v) > 0)
    return f"{value:0{hex_width}x}"


def _multihot_npy_to_hex_lines(arr: np.ndarray, n_tiles: int, oid: int) -> list[str]:
    if arr.ndim == 1:
        rows = arr.reshape(1, -1)
    else:
        rows = arr.reshape(arr.shape[0], -1)
    if rows.shape[0] < n_tiles:
        raise ValueError(
            f"SelectGen id={oid}: plan needs {n_tiles} tiles but npy has {rows.shape[0]} rows"
        )
    return [_multihot_row_to_hex(rows[i]) for i in range(n_tiles)]


# No safe random placeholder exists for these — SelectGen/MetaDataGen values drive
# actual control flow (which expert, how many tokens, which offset), so a wrong-but-
# plausible-looking random value would silently corrupt the simulation rather than
# fail loudly. They always load the real compile-time .npy sidecar.
_ALWAYS_REAL_READER_KINDS = ("select_gen", "metadata_gen")


def _emit_spec(
    out_dir: Path,
    spec: dict,
    *,
    random_readers: bool,
    random_seed: int,
    physical_bf16: bool = False,
) -> Path | None:
    oid = int(spec["file_path_id"])
    n_tiles = int(spec["total_tiles"])
    reader_kind = spec.get("reader_kind", "address_reader")
    hex_path = out_dir / f"{oid}.hex"
    requires_real = reader_kind in _ALWAYS_REAL_READER_KINDS

    if random_readers and not requires_real:
        vals_f = _random_f32_tiles(n_tiles, random_seed, oid)
        lines = [(_control_bf16_hex_line(float(v))
                  if physical_bf16 else _f32_hex_line(float(v))) for v in vals_f]
        src = "random"
    else:
        npy_path = _npy_path_for_reader(out_dir, oid, reader_kind)
        if not npy_path.is_file():
            if requires_real:
                print(
                    f"[emit_dfsim_reader_hex] error id={oid}: {reader_kind} has no safe "
                    f"random placeholder and requires {npy_path.name}, which is missing "
                    "(run -c first)",
                    file=sys.stderr,
                )
                sys.exit(1)
            print(
                f"[emit_dfsim_reader_hex] skip id={oid}: missing {npy_path.name}",
                file=sys.stderr,
            )
            return None
        arr = np.load(npy_path)
        if reader_kind == "select_gen":
            lines = _multihot_npy_to_hex_lines(arr, n_tiles, oid)
            src = npy_path.name
        elif reader_kind == "metadata_gen":
            flat = arr.astype(np.uint64).ravel()
            vals_i = _values_for_n_tiles(flat, n_tiles, oid, dtype=np.uint64)
            lines = [_metadata_hex_line(int(v), bits=int(spec.get("metadata_bits", 32)))
                     for v in vals_i]
            src = npy_path.name
        else:
            flat = arr.astype(np.float32).ravel()
            vals_f = _values_for_n_tiles(flat, n_tiles, oid)
            lines = [(_control_bf16_hex_line(float(v))
                  if physical_bf16 else _f32_hex_line(float(v))) for v in vals_f]
            src = npy_path.name

    if len(lines) != n_tiles:
        raise RuntimeError(f"id={oid}: expected {n_tiles} lines, got {len(lines)}")
    hex_path.write_text("\n".join(lines) + "\n")
    print(f"[emit_dfsim_reader_hex] {src} → {hex_path.name} ({n_tiles} tiles)")
    return hex_path


def emit_from_plan(
    out_dir: Path,
    plan_path: Path,
    *,
    random_readers: bool = False,
    random_seed: int = 42,
    physical_bf16: bool = False,
) -> list[Path]:
    specs = json.loads(plan_path.read_text())
    if not isinstance(specs, list):
        raise ValueError("plan must be a JSON array")
    written: list[Path] = []
    for spec in specs:
        path = _emit_spec(
            out_dir,
            spec,
            random_readers=random_readers,
            random_seed=random_seed,
            physical_bf16=physical_bf16,
        )
        if path is not None:
            written.append(path)
    return written


def emit_from_pb(
    out_dir: Path,
    pb_path: Path,
    *,
    random_readers: bool = False,
    random_seed: int = 42,
) -> list[Path]:
    _ensure_step_tl_paths()
    from proto import graph_pb2  # noqa: PLC0415

    print(
        "[emit_dfsim_reader_hex] warning: using protobuf shapes only (may not match "
        "post-downtile); prefer pnr --dfsim-only which passes --plan",
        file=sys.stderr,
    )
    graph = graph_pb2.ProgramGraph()
    graph.ParseFromString(pb_path.read_bytes())
    written: list[Path] = []
    for op in graph.operators:
        op_type = op.WhichOneof("op_type")
        if op_type == "linear_off_chip_load":
            load = op.linear_off_chip_load
            oid = int(op.id)
            out_shape = [int(x) for x in load.out_shape_tiled]
            n_tiles = _total_tiles_from_out_shape(out_shape)
            spec = {
                "file_path_id": oid,
                "total_tiles": n_tiles,
                "reader_kind": "address_reader",
            }
        elif op_type == "select_gen":
            sg = op.select_gen
            oid = int(op.id)
            out_shape = [int(x) for x in sg.tensor_shape_tiled]
            n_tiles = _total_tiles_from_out_shape(out_shape)
            spec = {
                "file_path_id": oid,
                "total_tiles": n_tiles,
                "reader_kind": "select_gen",
            }
        elif op_type == "metadata_gen":
            mdg = op.metadata_gen
            oid = int(op.id)
            out_shape = [int(x) for x in mdg.tensor_shape_tiled]
            n_tiles = _total_tiles_from_out_shape(out_shape)
            spec = {
                "file_path_id": oid,
                "total_tiles": n_tiles,
                "reader_kind": "metadata_gen",
            }
        else:
            continue
        path = _emit_spec(
            out_dir,
            spec,
            random_readers=random_readers,
            random_seed=random_seed,
            physical_bf16=physical_bf16,
        )
        if path is not None:
            written.append(path)
    return written


def _bf16_bits(values: np.ndarray) -> np.ndarray:
    """IEEE round-to-nearest-even, preserving NaNs instead of rounding to infinity."""
    bits = np.asarray(values, dtype=np.float32).view(np.uint32)
    rounded = ((bits.astype(np.uint64) + 0x7fff + ((bits >> 16) & 1)) >> 16).astype(np.uint16)
    nan = ((bits & 0x7f800000) == 0x7f800000) & ((bits & 0x007fffff) != 0)
    return np.where(nan, (bits >> 16).astype(np.uint16) | np.uint16(0x40), rounded)


def _full_tile_hex(values: np.ndarray) -> str:
    tile = np.zeros((16, 16), dtype=np.float32)
    rows, cols = values.shape
    if rows > 16 or cols > 16:
        raise ValueError("physical numeric tile exceeds 16x16")
    tile[:rows, :cols] = values
    return ''.join(f'{int(x):04x}' for x in _bf16_bits(tile).ravel()[::-1])


def _numeric_tile_bank(arr: np.ndarray, logical_rows: int, logical_cols: int,
                       transposed: bool = False) -> list[str]:
    """All logical tiles, including ALL experts; never choose runtime expert IDs."""
    arr = np.asarray(arr, dtype=np.float32)
    if arr.ndim < 2:
        arr = arr.reshape(1, -1)
    if arr.shape[-2] % logical_rows or arr.shape[-1] % logical_cols:
        raise ValueError("tensor shape not divisible by logical tile")
    matrices = arr.reshape(-1, *arr.shape[-2:])
    bank = []
    for matrix in matrices:
        for r in range(0, matrix.shape[0], logical_rows):
            for c in range(0, matrix.shape[1], logical_cols):
                logical = matrix[r:r+logical_rows, c:c+logical_cols]
                for pr in range(0, logical_rows, 16):
                    for pc in range(0, logical_cols, 16):
                        tile = logical[pr:pr+16, pc:pc+16]
                        bank.append(_full_tile_hex(tile.T if transposed else tile))
    return bank


def emit_numeric_from_plan(out_dir: Path, plan_path: Path, pb_path: Path) -> list[Path]:
    """Use emitted physical addresses and full BF16 payloads; fail on ambiguity."""
    _ensure_step_tl_paths()
    from proto import graph_pb2
    graph = graph_pb2.ProgramGraph(); graph.ParseFromString(pb_path.read_bytes())
    sources = {int(op.id): op for op in graph.operators}
    written = []
    seen = {}
    for spec in json.loads(plan_path.read_text()):
        oid = int(spec['file_path_id']); kind = spec.get('reader_kind', 'address_reader')
        if oid in seen:
            if seen[oid] != spec:
                raise ValueError(f'numeric reader {oid}: distinct parallel address walks require separate reader images')
            continue
        seen[oid] = spec
        if kind in _ALWAYS_REAL_READER_KINDS:
            written.append(_emit_spec(out_dir, spec, random_readers=False, random_seed=42)); continue
        op = sources[oid]; typ = op.WhichOneof('op_type')
        if typ not in ('linear_off_chip_load','random_off_chip_load'):
            raise ValueError(f'numeric reader {oid}: unsupported protobuf source {typ}')
        source = getattr(op,typ)
        path = out_dir / source.npy_path
        if not source.npy_path or not path.is_file():
            raise ValueError(f'numeric reader {oid}: missing real tensor sidecar')
        bank = _numeric_tile_bank(np.load(path), int(source.tile_row), int(source.tile_col), bool(spec.get('transposed_read', False)))
        if kind == 'random_address_reader':
            # Emit every expert tile. Selection stays in the runtime scalar input.
            lines = bank
        else:
            shape = spec.get('out_shape_tiled'); strides = spec.get('stride_tiled')
            if not shape or not strides or len(shape) != len(strides) or any(v is None for v in [*shape,*strides]):
                raise ValueError(f'numeric reader {oid}: missing static physical address plan')
            shape = [max(1,int(v)) for v in shape]
            addresses = [int(spec.get('par_offset',0)) + sum(i*s for i,s in zip(index,strides)) for index in np.ndindex(*shape)]
            if len(addresses) != int(spec['total_tiles']):
                raise ValueError(f'numeric reader {oid}: physical tile count mismatch')
            if addresses and max(addresses) >= len(bank):
                raise ValueError(f'numeric reader {oid}: physical address exceeds complete tensor image')
            lines = [bank[i] for i in addresses]
        target = out_dir / f'{oid}.hex'; target.write_text('\n'.join(lines)+'\n'); written.append(target)
    return written


def emit_dfsim_reader_hex(
    out_dir: Path,
    pb_path: Path,
    plan_path: Path | None,
    *,
    random_readers: bool = False,
    random_seed: int = 42,
) -> list[Path]:
    out_dir = out_dir.resolve()
    pb_path = pb_path.resolve()
    if plan_path is not None:
        plan_path = plan_path.resolve()
        if not plan_path.is_file():
            print(f"error: missing plan {plan_path}", file=sys.stderr)
            sys.exit(1)
        if os.environ.get("HWSIM_DFSIM_NUMERIC", "0").lower() not in ("", "0", "false"):
            if random_readers:
                raise ValueError("numeric dfsim requires --from-npy real input sidecars")
            return emit_numeric_from_plan(out_dir, plan_path, pb_path)
        return emit_from_plan(
            out_dir,
            plan_path,
            random_readers=random_readers,
            random_seed=random_seed,
            physical_bf16=os.environ.get("HWSIM_DFSIM_CONTROL_BF16", "0") == "1",
        )
    if os.environ.get("HWSIM_DFSIM_CONTROL_BF16", "0") == "1":
        raise ValueError("physical BF16 control payloads require a post-downtile plan")
    return emit_from_pb(
        out_dir,
        pb_path,
        random_readers=random_readers,
        random_seed=random_seed,
    )


def main() -> None:
    source = Path(__file__).resolve()
    print("DFSIM_READER_EMITTER " + json.dumps({
        "path": str(source), "sha256": hashlib.sha256(source.read_bytes()).hexdigest(),
        "control_bf16": os.environ.get("HWSIM_DFSIM_CONTROL_BF16", "0") == "1",
        "numeric": os.environ.get("HWSIM_DFSIM_NUMERIC", "0"),
    }, sort_keys=True), flush=True)
    parser = argparse.ArgumentParser(
        description="Emit {id}.hex for dfsim LinearAddressReader / SelectGen"
    )
    parser.add_argument("--out-dir", type=Path, required=True)
    parser.add_argument("--pb", type=Path, required=True)
    parser.add_argument(
        "--plan",
        type=Path,
        default=None,
        help="dfsim_reader_hex_plan.json from pnr (post-downtile tile counts)",
    )
    parser.add_argument(
        "--random",
        action="store_true",
        help="Ignore tensor .npy; emit N(0,1) f32 samples for AddressReaders only",
    )
    parser.add_argument(
        "--from-npy",
        action="store_true",
        help="Load compile-time .npy sidecars (LinearOffChipLoad + SelectGen multihot)",
    )
    parser.add_argument(
        "--random-seed",
        type=int,
        default=42,
        help="Base RNG seed when --random (per reader id is mixed in)",
    )
    args = parser.parse_args()
    if args.random and args.from_npy:
        print("error: --random and --from-npy are mutually exclusive", file=sys.stderr)
        sys.exit(1)
    if not args.pb.is_file():
        print(f"error: missing {args.pb}", file=sys.stderr)
        sys.exit(1)
    # Default to --random when neither flag given (backward compatible).
    random_readers = args.random or not args.from_npy
    emit_dfsim_reader_hex(
        args.out_dir.resolve(),
        args.pb.resolve(),
        args.plan,
        random_readers=random_readers,
        random_seed=args.random_seed,
    )


if __name__ == "__main__":
    main()
