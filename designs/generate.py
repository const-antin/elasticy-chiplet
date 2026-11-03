#!/usr/bin/env python3
"""Emit a fabric design from the standard elasticy motif.

Two families, both cut into a ``chips_x`` x ``chips_y`` grid of DAM nodes:

``non-chiplet``  One chip. The composite is exactly the monolithic fabric for
                 ``GRID_N = grid_n * chips`` -- interior nodes are the bare
                 ``2n x 2n`` motif, and the IO row/column exists only where the
                 *chip* has an edge, not once per node.

``chiplet``      Genuinely separate chips: the local ``(2n+1) x (2n+2)`` tile is
                 replicated, so every chiplet keeps its own IO ring. This is the
                 historical DAM layout, kept for real chiplet studies.
"""
from __future__ import annotations

import argparse
from pathlib import Path

from design import Design

EDGES = ('top', 'left', 'bottom')


def monolithic_grid(nx: int, ny: int, io_edges=EDGES) -> list[list[str]]:
    """The chip as one tile map: ``2nx x 2ny`` of motif plus its IO edges.

    Interior parity is what defines the motif -- odd/odd MMU, even/even CU, the
    two mixed parities PMU -- so a node's contents follow from where its origin
    lands, not from how the chip was cut.
    """
    width, height = 2 * nx + 1, 2 * ny + 2
    grid = [['Rsv'] * width for _ in range(height)]
    for i in range(nx):
        for j in range(ny):
            grid[2 * j + 1][2 * i + 1] = 'MMU'
            grid[2 * j + 2][2 * i + 2] = 'CU'
        for j in range(2 * ny + 1):
            grid[j + 1][2 * i + (2 if j % 2 == 0 else 1)] = 'PMU'
    for i in range(nx):
        if 'top' in io_edges:
            grid[0][2 * i + 1] = 'IO'
        if 'bottom' in io_edges:
            grid[height - 1][2 * i + 1] = 'IO'
    for j in range(ny):
        if 'left' in io_edges:
            grid[2 * j + 1][0] = 'IO'
    if 'right' in io_edges:
        raise SystemExit('the hardware motif has no right-edge IO column')
    return grid


def monolithic_partition(n: int, chips_x: int, chips_y: int) -> dict:
    """Cut the chip so every node is ``2n x 2n`` plus the chip edges it carries.

    Widths depend only on the node column and heights only on the node row, so
    adjacent nodes always present equal-length edges to each other and the DAM
    mesh links still pair lane for lane despite the ragged tiling.
    """
    cols = [2 * n + (1 if cx == 0 else 0) for cx in range(chips_x)]
    rows = [2 * n + (1 if cy == 0 else 0) + (1 if cy == chips_y - 1 else 0)
            for cy in range(chips_y)]
    return {'col_widths': cols, 'row_heights': rows}


def chiplet_grid(n: int, chips_x: int, chips_y: int, hierarchical: bool = False) -> list[list[str]]:
    """Replicate the local (2n+1)x(2n+2) tile, IO ring and all."""
    local = monolithic_grid(n, n)
    if hierarchical:
        for row in local: row.append('Rsv')
        local[0][-1]='COMM'  # Dedicated collective PSG, logical (0,0).
    w, h = len(local[0]), len(local)
    return [[local[r % h][c % w] for c in range(chips_x * w)] for r in range(chips_y * h)]


def build(mode: str, grid_n: int, chips_x: int, chips_y: int, io_edges=EDGES,
          name: str | None = None, hierarchical: bool = False) -> Design:
    if grid_n < 1 or chips_x < 1 or chips_y < 1:
        raise SystemExit('grid_n and chip counts must be positive')
    if hierarchical and mode != 'chiplet':
        raise ValueError('hierarchical routing requires a chiplet design')
    if mode == 'non-chiplet':
        grid = monolithic_grid(grid_n * chips_x, grid_n * chips_y, io_edges)
        partition = monolithic_partition(grid_n, chips_x, chips_y)
        default_name = f'monolithic-n{grid_n * chips_x}-{chips_x}x{chips_y}'
        note = (f'One chip, simulated by {chips_x}x{chips_y} DAM nodes. Composite is the '
                f'monolithic GRID_N={grid_n * chips_x} fabric; local motif n={grid_n}.')
    else:
        grid = chiplet_grid(grid_n, chips_x, chips_y, hierarchical)
        w, h = 2 * grid_n + 1 + int(hierarchical), 2 * grid_n + 2
        partition = {'col_widths': [w] * chips_x, 'row_heights': [h] * chips_y}
        default_name = f'chiplet-{chips_x}x{chips_y}-n{grid_n}' + ('-hierarchical' if hierarchical else '')
        note = (f'{chips_x}x{chips_y} separate chiplets, each a local GRID_N={grid_n} '
                f'({w}x{h}) tile with its own IO ring.')
    design = Design({'name': name or default_name, 'description': note, 'mode': mode,
                     'grid': grid, 'partition': partition,
                     'generator': {'tool': 'designs/generate.py', 'grid_n': grid_n,
                                   'chips': [chips_x, chips_y], 'io_edges': list(io_edges), **({'hierarchical': True} if hierarchical else {})}})
    return design


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--mode', choices=('non-chiplet', 'chiplet'), default='non-chiplet')
    parser.add_argument('--grid-n', type=int, default=1, help='local motif size per node')
    parser.add_argument('--chips', default='4x4', help='DAM node grid, e.g. 4x4')
    parser.add_argument('--io-edges', default=','.join(EDGES),
                        help='chip edges carrying IO units (default top,left,bottom)')
    parser.add_argument('--name')
    parser.add_argument('--hierarchical', action='store_true', help='Add an upper router and dedicated collective PSG per chiplet')
    parser.add_argument('-o', '--output', type=Path, help='write here instead of stdout')
    parser.add_argument('--render', action='store_true', help='also print the tile map')
    args = parser.parse_args()
    try:
        chips_x, chips_y = (int(v) for v in args.chips.lower().split('x'))
    except ValueError:
        parser.error('--chips must look like 4x4')
    edges = tuple(e.strip() for e in args.io_edges.split(',') if e.strip())
    design = build(args.mode, args.grid_n, chips_x, chips_y, edges, args.name, args.hierarchical)
    if args.output:
        args.output.write_text(design.to_json())
        print(f'wrote {args.output}')
    else:
        print(design.to_json(), end='')
    if args.render:
        print(design.render())


if __name__ == '__main__':
    main()
