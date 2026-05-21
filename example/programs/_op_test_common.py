"""Shared helpers for per-op example programs (not built by build_example_protos)."""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Optional, Tuple

import numpy as np
import torch
from networkx import MultiDiGraph

from step_py.ops import LinearOffChipLoad, OffChipStore

# Default tile size (one physical tile); grid extent is configured separately.
ROWS = 32
COLS = 32
TILE_ROW = 32
TILE_COL = 32
DEFAULT_SEED = 42
PAR_DISPATCH = 1
COMPUTE_BW = 1024


def default_stride(out_shape_tiled: Tuple[int, ...]) -> Tuple[int, ...]:
    """Stride convention used across step_tl linear loads (see test_buff_streamify, gen_kernels)."""
    if len(out_shape_tiled) == 1:
        return (1,)
    if len(out_shape_tiled) == 2:
        return (out_shape_tiled[-1], 1)
    return tuple(out_shape_tiled[-len(out_shape_tiled) + 1 :] + (1,))


@dataclass(frozen=True)
class TileStreamLayout:
    """
    Describes a tiled stream: logical shape (1,) + out_shape_tiled with Tile(tile_row, tile_col).

    Examples:
      - (1, 1) tiles, 32×32 tile  → stream [1, 1, 1], underlying 32×32
      - (4, 1) tiles, 32×32 tile  → stream [1, 4, 1], underlying 128×32
    """

    out_shape_tiled: Tuple[int, ...] = (1, 1)
    tile_row: int = TILE_ROW
    tile_col: int = TILE_COL
    stride: Optional[Tuple[int, ...]] = None

    def __post_init__(self) -> None:
        if self.stride is None:
            object.__setattr__(self, "stride", default_stride(self.out_shape_tiled))

    @property
    def stream_shape(self) -> Tuple[int, ...]:
        """Full stream shape including the leading dispatch dimension."""
        return (1,) + self.out_shape_tiled

    def underlying_shape_2d(self) -> Tuple[int, int]:
        """Untiled [rows, cols] for a 2-D tile grid (last two entries of out_shape_tiled)."""
        if len(self.out_shape_tiled) < 2:
            raise ValueError(
                f"underlying_shape_2d requires at least 2 tiled dims, got {self.out_shape_tiled}"
            )
        m_tiles, n_tiles = self.out_shape_tiled[-2], self.out_shape_tiled[-1]
        return (m_tiles * self.tile_row, n_tiles * self.tile_col)


# Common layouts (override tile_row / tile_col via dataclasses.replace if needed).
LAYOUT_1X1 = TileStreamLayout(out_shape_tiled=(1, 1))
LAYOUT_4X1 = TileStreamLayout(out_shape_tiled=(4, 1))
LAYOUT_1X4 = TileStreamLayout(out_shape_tiled=(1, 4))
LAYOUT_4X4 = TileStreamLayout(out_shape_tiled=(4, 4))


def seed_everything(seed: int = DEFAULT_SEED) -> None:
    torch.manual_seed(seed)
    np.random.seed(seed)


def address_reader(
    tensor: torch.Tensor,
    *,
    layout: Optional[TileStreamLayout] = None,
    out_shape_tiled: Optional[Tuple[int, ...]] = None,
    stride: Optional[Tuple[int, ...]] = None,
    tile_row: Optional[int] = None,
    tile_col: Optional[int] = None,
) -> LinearOffChipLoad:
    """
    LinearOffChipLoad lowers to AddressReader in hwsim.

    Pass a ``TileStreamLayout`` for non-(1,1) grids, e.g. ``layout=LAYOUT_4X1`` for stream [1, 4, 1].
    Or pass ``out_shape_tiled`` / ``stride`` / tile sizes explicitly (layout wins when both given).
    """
    if layout is not None:
        out_shape_tiled = layout.out_shape_tiled
        stride = layout.stride if stride is None else stride
        tile_row = layout.tile_row if tile_row is None else tile_row
        tile_col = layout.tile_col if tile_col is None else tile_col
    if out_shape_tiled is None:
        out_shape_tiled = (1, 1)
    if stride is None:
        stride = default_stride(out_shape_tiled)
    if tile_row is None:
        tile_row = TILE_ROW
    if tile_col is None:
        tile_col = TILE_COL

    return LinearOffChipLoad(
        underlying=tensor,
        stride=stride,
        out_shape_tiled=out_shape_tiled,
        tile_row=tile_row,
        tile_col=tile_col,
        par_dispatch=PAR_DISPATCH,
        parallel_factor=1,
    )


def address_writer(
    graph: MultiDiGraph,
    stream,
    *,
    store_file_name: str = "output",
) -> OffChipStore:
    """OffChipStore lowers to AddressWriter in hwsim."""
    return OffChipStore(
        graph=graph,
        input=stream,
        par_dispatch=PAR_DISPATCH,
        store_file_name=store_file_name,
        parallel_factor=1,
    )


def rand_matrix(
    seed: int = DEFAULT_SEED,
    *,
    rows: int = ROWS,
    cols: int = COLS,
) -> torch.Tensor:
    seed_everything(seed)
    return torch.randn(rows, cols, dtype=torch.float32)


def rand_matrix_for_layout(
    seed: int = DEFAULT_SEED,
    layout: TileStreamLayout = LAYOUT_1X1,
) -> torch.Tensor:
    """Allocate underlying data matching ``layout.underlying_shape_2d()``."""
    rows, cols = layout.underlying_shape_2d()
    return rand_matrix(seed, rows=rows, cols=cols)


def address_reader_grid(
    seed: int = DEFAULT_SEED,
    layout: TileStreamLayout = LAYOUT_1X1,
    tensor: Optional[torch.Tensor] = None,
) -> LinearOffChipLoad:
    """AddressReader with the given tiled grid (default 1×1; use LAYOUT_4X1 for [1, 4, 1], etc.)."""
    data = tensor if tensor is not None else rand_matrix_for_layout(seed, layout)
    return address_reader(data, layout=layout)


def write_shape_json(path: Path, shape: Tuple[int, ...]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(list(shape)), encoding="utf-8")


def save_dyn_input_bundle(
    directory: Path,
    name: str,
    tensor: torch.Tensor,
) -> None:
    """
    Write ``{name}.json`` (untiled shape) and ``{name}.npy`` for DynLinearOffChipLoad.

    Call from ``build_graph`` while cwd is the program's ``step/`` output dir (see run_flow).
    """
    directory.mkdir(parents=True, exist_ok=True)
    write_shape_json(directory / f"{name}.json", tuple(tensor.shape))
    np.save(directory / f"{name}.npy", tensor.detach().contiguous().numpy())
