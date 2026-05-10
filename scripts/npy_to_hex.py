#!/usr/bin/env python3
"""
Convert .npy tensor files (float32) to elasticy's .hex tile format.

Elasticy IO units read 256-bit tiles (4x4 BF16) as 64 hex chars per line,
MS nibble first (see elasticy/src/SCU/IOHelper.bsv scanHex256).

This script applies hwsim-style retiling (logical tile → hw tile) and writes
the resulting .hex files that elasticy can consume alongside PackedConfigs.

Usage:
  python3 scripts/npy_to_hex.py --npy-dir example/out/tiny_linear/step/ --out-dir example/out/tiny_linear/hex/
  python3 scripts/npy_to_hex.py --npy-dir ... --hw-tile-size 4 --out-dir ...
"""

from __future__ import annotations

import argparse
import struct
import sys
from pathlib import Path

import numpy as np


def float32_to_bf16_bits(val: np.ndarray) -> np.ndarray:
    """Convert float32 array to BF16 bit patterns (uint16) by truncating."""
    f32_bits = val.astype(np.float32).view(np.uint32)
    return (f32_bits >> 16).astype(np.uint16)


def tile_tensor(data: np.ndarray, tile_size: int) -> np.ndarray:
    """
    Reshape a 2D tensor [R, C] into tiles of [tile_size, tile_size].
    Returns shape [R//tile_size, C//tile_size, tile_size, tile_size].
    Pads with zeros if dimensions are not divisible.
    """
    rows, cols = data.shape[-2], data.shape[-1]
    pad_r = (tile_size - rows % tile_size) % tile_size
    pad_c = (tile_size - cols % tile_size) % tile_size
    if pad_r or pad_c:
        data = np.pad(data, [(0, pad_r), (0, pad_c)], mode="constant")
    rows, cols = data.shape[-2], data.shape[-1]
    return data.reshape(rows // tile_size, tile_size, cols // tile_size, tile_size).transpose(0, 2, 1, 3)


def pack_tile_to_hex(tile: np.ndarray) -> str:
    """
    Pack a [tile_size, tile_size] BF16 tile into a 256-bit hex string.
    Element [0,0] occupies bits[15:0] (LSB), row-major flattening.
    Output is 64 hex chars, MS nibble first (big-endian of the 256-bit word).
    """
    flat = tile.flatten().astype(np.uint16)
    total_bits = len(flat) * 16
    n_bytes = total_bits // 8
    acc = 0
    for i, val in enumerate(flat):
        acc |= int(val) << (i * 16)
    return format(acc, f"0{n_bytes * 2}x")


def write_metadata_hex(path: Path, shape: tuple, hex_width: int = 8, dim_max: int = 8) -> None:
    """Write NNN_metadata.hex: rank, then reversed dims, zero-padded."""
    lines = []
    rank = len(shape)
    lines.append(format(rank, f"0{hex_width}x"))
    reversed_shape = list(reversed(shape))
    for d in reversed_shape:
        lines.append(format(d, f"0{hex_width}x"))
    for _ in range(dim_max - len(reversed_shape)):
        lines.append(format(0, f"0{hex_width}x"))
    path.write_text("\n".join(lines) + "\n")


def convert_npy_to_hex(npy_path: Path, out_dir: Path, hw_tile_size: int) -> Path:
    """Convert a single .npy file to .hex format."""
    data = np.load(npy_path).astype(np.float32)

    if data.ndim == 1:
        data = data.reshape(1, -1)
    elif data.ndim > 2:
        data = data.reshape(-1, data.shape[-1])

    bf16 = float32_to_bf16_bits(data)
    tiles = tile_tensor(bf16, hw_tile_size)
    n_block_rows, n_block_cols = tiles.shape[0], tiles.shape[1]

    stem = npy_path.stem
    hex_path = out_dir / f"{stem}.hex"
    lines = []
    for br in range(n_block_rows):
        for bc in range(n_block_cols):
            tile = tiles[br, bc]
            lines.append(pack_tile_to_hex(tile))

    hex_path.write_text("\n".join(lines) + "\n")

    meta_path = out_dir / f"{stem}_metadata.hex"
    tiled_shape = (n_block_rows, n_block_cols)
    write_metadata_hex(meta_path, tiled_shape)

    return hex_path


def main() -> None:
    parser = argparse.ArgumentParser(description="Convert .npy tensors to elasticy .hex")
    parser.add_argument("--npy-dir", type=Path, required=True, help="Directory with .npy files")
    parser.add_argument("--out-dir", type=Path, required=True, help="Output directory for .hex")
    parser.add_argument("--hw-tile-size", type=int, default=4, help="Hardware tile size (default: 4)")
    args = parser.parse_args()

    if not args.npy_dir.is_dir():
        print(f"error: {args.npy_dir} is not a directory", file=sys.stderr)
        sys.exit(1)

    args.out_dir.mkdir(parents=True, exist_ok=True)
    npy_files = sorted(args.npy_dir.glob("*.npy"))
    if not npy_files:
        print(f"warning: no .npy files in {args.npy_dir}", file=sys.stderr)
        return

    for npy_path in npy_files:
        hex_path = convert_npy_to_hex(npy_path, args.out_dir, args.hw_tile_size)
        print(f"[hex] {npy_path.name} → {hex_path.name}")


if __name__ == "__main__":
    main()
