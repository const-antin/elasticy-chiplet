#!/usr/bin/env python3
"""
Emit `{file_path_id}.hex` for hwsim pre-pack LinearAddressReader.

With `--plan` (written by `pnr --dfsim-only` from the post-downtile graph), each
file has `total_tiles` lines of big-endian float32 hex (8 chars / line), matching
Rust `load_hex_u128_lines` + `derive_meta`.

Without `--plan`, derives tile counts from protobuf `out_shape_tiled` only; that
can disagree with downtiling — prefer `--plan` for dfsim.

Usage:
  python3 scripts/emit_dfsim_reader_hex.py --out-dir DIR --pb graph.pb --plan dfsim_reader_hex_plan.json

  # Decoupled from LinearOffChipLoad_*.npy length (e.g. post-downtile tile count ≫ tensor size):
  python3 scripts/emit_dfsim_reader_hex.py ... --plan PLAN.json --random [--random-seed 42]
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
from pathlib import Path

import numpy as np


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
        oid = int(spec["file_path_id"])
        n_tiles = int(spec["total_tiles"])
        npy_path = out_dir / f"LinearOffChipLoad_{oid}.npy"
        if random_readers:
            vals_f = _random_f32_tiles(n_tiles, random_seed, oid)
            src = "random"
        else:
            if not npy_path.is_file():
                print(
                    f"[emit_dfsim_reader_hex] skip id={oid}: missing {npy_path.name}",
                    file=sys.stderr,
                )
                continue
            arr = np.load(npy_path)
            if arr.dtype == np.uint64:
                flat = arr.astype(np.uint64).ravel().astype(np.float64)
                vals_f = _values_for_n_tiles(flat, n_tiles, oid).astype(np.float32)
            else:
                flat = arr.astype(np.float32).ravel()
                vals_f = _values_for_n_tiles(flat, n_tiles, oid)

        hex_path = out_dir / f"{oid}.hex"
        lines = [_f32_hex_line(float(v)) for v in vals_f]
        if len(lines) != n_tiles:
            raise RuntimeError(f"id={oid}: expected {n_tiles} lines, got {len(lines)}")
        hex_path.write_text("\n".join(lines) + "\n")
        written.append(hex_path)
        print(
            f"[emit_dfsim_reader_hex] {src} → {hex_path.name} ({n_tiles} tiles)"
            if random_readers
            else f"[emit_dfsim_reader_hex] {npy_path.name} → {hex_path.name} ({n_tiles} tiles)"
        )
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
        if op.WhichOneof("op_type") != "linear_off_chip_load":
            continue
        load = op.linear_off_chip_load
        oid = int(op.id)
        out_shape = [int(x) for x in load.out_shape_tiled]
        n_tiles = _total_tiles_from_out_shape(out_shape)
        npy_path = out_dir / f"LinearOffChipLoad_{oid}.npy"
        if random_readers:
            vals_f = _random_f32_tiles(n_tiles, random_seed, oid)
            src = "random"
        else:
            if not npy_path.is_file():
                print(
                    f"[emit_dfsim_reader_hex] skip op id={oid}: missing {npy_path.name}",
                    file=sys.stderr,
                )
                continue
            arr = np.load(npy_path)
            if arr.dtype == np.uint64:
                flat = arr.astype(np.uint64).ravel().astype(np.float64)
                vals_f = _values_for_n_tiles(flat, n_tiles, oid).astype(np.float32)
            else:
                flat = arr.astype(np.float32).ravel()
                vals_f = _values_for_n_tiles(flat, n_tiles, oid)
        hex_path = out_dir / f"{oid}.hex"
        lines = [_f32_hex_line(float(v)) for v in vals_f]
        if len(lines) != n_tiles:
            raise RuntimeError(f"id={oid}: expected {n_tiles} lines, got {len(lines)}")
        hex_path.write_text("\n".join(lines) + "\n")
        written.append(hex_path)
        print(
            f"[emit_dfsim_reader_hex] {src} → {hex_path.name} ({n_tiles} tiles)"
            if random_readers
            else f"[emit_dfsim_reader_hex] {npy_path.name} → {hex_path.name} ({n_tiles} tiles)"
        )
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
        description="Emit {id}.hex for LinearOffChipLoad (dfsim / LinearAddressReader)"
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
        help="Ignore tensor .npy; emit N(0,1) f32 samples (one per post-downtile stream tile)",
    )
    parser.add_argument(
        "--random-seed",
        type=int,
        default=42,
        help="Base RNG seed when --random (per reader id is mixed in)",
    )
    args = parser.parse_args()
    if not args.pb.is_file():
        print(f"error: missing {args.pb}", file=sys.stderr)
        sys.exit(1)
    emit_dfsim_reader_hex(
        args.out_dir.resolve(),
        args.pb.resolve(),
        args.plan,
        random_readers=args.random,
        random_seed=args.random_seed,
    )


if __name__ == "__main__":
    main()
