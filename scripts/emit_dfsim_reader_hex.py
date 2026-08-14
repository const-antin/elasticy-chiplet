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


def _u32_hex_line(value: int) -> str:
    return format(int(value) & 0xFFFFFFFF, "08x")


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


def _find_npy_path(out_dir: Path, oid: int) -> Path | None:
    """The saved sidecar is named `{StepOpsClassName}_{instance_id}.npy` (see
    sim/__init__.py's `f"{str(op)}.npy"`) -- the class name varies by which
    STeP op produced this reader (LinearOffChipLoad, MetadataGen, SelectGen,
    ...), so glob for it by id suffix rather than assuming one fixed prefix.
    """
    matches = sorted(out_dir.glob(f"*_{oid}.npy"))
    if not matches:
        return None
    if len(matches) > 1:
        print(
            f"[emit_dfsim_reader_hex] warning: multiple npy sidecars match id={oid} "
            f"({[m.name for m in matches]}), using {matches[0].name}",
            file=sys.stderr,
        )
    return matches[0]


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
        # MetadataGen streams are control/loop-trip-count values consumed as
        # raw integers on the Rust side (e.g. FilterLastTile's `t.tile.data
        # as u64`, and its own unit test feeds raw ints the same way) --
        # NOT IEEE-754 float32 bit patterns like ordinary AddressReader
        # payload data. Encoding these as float32 hex silently corrupts
        # every non-trivial value (e.g. `2` becomes the bit pattern for
        # `2.0`, read back as ~1 billion) and makes loop-trip-count-driven
        # nodes (FilterLastTile, Reassemble, ...) spin for a very long
        # (but finite) time instead of the real, tiny count.
        is_int_control = spec.get("reader_kind") == "metadata_gen"
        if random_readers:
            if is_int_control:
                rng = np.random.default_rng(random_seed + oid * 1_000_003)
                vals: np.ndarray = rng.integers(1, 8, size=n_tiles)
            else:
                vals = _random_f32_tiles(n_tiles, random_seed, oid)
            src = "random"
            npy_name = "(random)"
        else:
            npy_path = _find_npy_path(out_dir, oid)
            if npy_path is None:
                print(
                    f"[emit_dfsim_reader_hex] skip id={oid}: no *_{oid}.npy sidecar found",
                    file=sys.stderr,
                )
                continue
            npy_name = npy_path.name
            arr = np.load(npy_path)
            if is_int_control:
                flat = arr.astype(np.uint64).ravel()
                vals = _values_for_n_tiles(flat.astype(np.float64), n_tiles, oid).astype(np.uint64)
            elif arr.dtype == np.uint64:
                flat = arr.astype(np.uint64).ravel().astype(np.float64)
                vals = _values_for_n_tiles(flat, n_tiles, oid).astype(np.float32)
            else:
                flat = arr.astype(np.float32).ravel()
                vals = _values_for_n_tiles(flat, n_tiles, oid)

        hex_path = out_dir / f"{oid}.hex"
        if is_int_control:
            lines = [_u32_hex_line(int(v)) for v in vals]
        else:
            lines = [_f32_hex_line(float(v)) for v in vals]
        if len(lines) != n_tiles:
            raise RuntimeError(f"id={oid}: expected {n_tiles} lines, got {len(lines)}")
        hex_path.write_text("\n".join(lines) + "\n")
        written.append(hex_path)
        print(
            f"[emit_dfsim_reader_hex] {src} → {hex_path.name} ({n_tiles} tiles)"
            if random_readers
            else f"[emit_dfsim_reader_hex] {npy_name} → {hex_path.name} ({n_tiles} tiles)"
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
