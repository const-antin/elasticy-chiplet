#!/usr/bin/env python3
"""
Emit `{file_path_id}.hex` for hwsim pre-pack LinearAddressReader / SelectGen.

With `--plan` (written by `pnr --dfsim-only` from the post-downtile graph), each
entry has `file_path_id`, `total_tiles`, and optional `reader_kind`:
  - `address_reader` (default): f32 big-endian hex from `LinearOffChipLoad_{id}.npy`
  - `select_gen`: u128 multihot hex from `SelectGen_{id}.npy`

Usage:
  python3 scripts/emit_dfsim_reader_hex.py --out-dir DIR --pb graph.pb --plan dfsim_reader_hex_plan.json

  # Random f32 placeholders (default when neither --from-npy nor --random given):
  python3 scripts/emit_dfsim_reader_hex.py ... --plan PLAN.json --random

  # Real compile-time sidecars (run_flow --dfsim-real-hex / HWSIM_DFSIM_REAL_HEX=1):
  python3 scripts/emit_dfsim_reader_hex.py ... --plan PLAN.json --from-npy
"""

from __future__ import annotations

import argparse
import json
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


def _values_for_n_tiles(flat: np.ndarray, n_tiles: int, oid: int) -> np.ndarray:
    flat = flat.ravel()
    if flat.size >= n_tiles:
        return flat[:n_tiles].astype(np.float32)
    if n_tiles == 1:
        return np.array([float(flat[0])], dtype=np.float32)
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
    return out_dir / f"LinearOffChipLoad_{oid}.npy"


def _multihot_row_to_hex(row: np.ndarray, hex_width: int = SELECT_GEN_HEX_WIDTH) -> str:
    bits = "".join("1" if int(v) > 0 else "0" for v in row.ravel())
    value = int(bits, 2) if bits else 0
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


def _emit_spec(
    out_dir: Path,
    spec: dict,
    *,
    random_readers: bool,
    random_seed: int,
) -> Path | None:
    oid = int(spec["file_path_id"])
    n_tiles = int(spec["total_tiles"])
    reader_kind = spec.get("reader_kind", "address_reader")
    hex_path = out_dir / f"{oid}.hex"

    if random_readers:
        if reader_kind == "select_gen":
            print(
                f"[emit_dfsim_reader_hex] skip id={oid}: SelectGen needs --from-npy "
                "(random multihot not supported)",
                file=sys.stderr,
            )
            return None
        vals_f = _random_f32_tiles(n_tiles, random_seed, oid)
        lines = [_f32_hex_line(float(v)) for v in vals_f]
        src = "random"
    else:
        npy_path = _npy_path_for_reader(out_dir, oid, reader_kind)
        if not npy_path.is_file():
            print(
                f"[emit_dfsim_reader_hex] skip id={oid}: missing {npy_path.name}",
                file=sys.stderr,
            )
            return None
        arr = np.load(npy_path)
        if reader_kind == "select_gen":
            lines = _multihot_npy_to_hex_lines(arr, n_tiles, oid)
            src = npy_path.name
        elif arr.dtype == np.uint64:
            flat = arr.astype(np.uint64).ravel().astype(np.float64)
            vals_f = _values_for_n_tiles(flat, n_tiles, oid).astype(np.float32)
            lines = [_f32_hex_line(float(v)) for v in vals_f]
            src = npy_path.name
        else:
            flat = arr.astype(np.float32).ravel()
            vals_f = _values_for_n_tiles(flat, n_tiles, oid)
            lines = [_f32_hex_line(float(v)) for v in vals_f]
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
        elif op_type == "select_gen" and not random_readers:
            sg = op.select_gen
            oid = int(op.id)
            out_shape = [int(x) for x in sg.tensor_shape_tiled]
            n_tiles = _total_tiles_from_out_shape(out_shape)
            spec = {
                "file_path_id": oid,
                "total_tiles": n_tiles,
                "reader_kind": "select_gen",
            }
        else:
            continue
        path = _emit_spec(
            out_dir,
            spec,
            random_readers=random_readers,
            random_seed=random_seed,
        )
        if path is not None:
            written.append(path)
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
        return emit_from_plan(
            out_dir,
            plan_path,
            random_readers=random_readers,
            random_seed=random_seed,
        )
    return emit_from_pb(
        out_dir,
        pb_path,
        random_readers=random_readers,
        random_seed=random_seed,
    )


def main() -> None:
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
