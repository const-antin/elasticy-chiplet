#!/usr/bin/env python3
"""Fabric design files: explicit tile map plus a rectangular node partition.

A design is the single source of truth for one simulated fabric. It records the
whole chip as a tile map (the same ``grid`` schema hwsim's fabric JSON uses, so
hwsim can load a design directly) and how that chip is cut into DAM nodes.

Non-chiplet designs describe ONE chip that happens to be simulated by several
DAM contexts: the cuts are arbitrary seams through on-chip wiring. Chiplet
designs describe genuinely separate chips, where each cut is a package boundary.
The distinction drives off-chip credit pooling, boundary bandwidth, and whether
the PMU neighbor mesh crosses a seam -- not the geometry, which is read from the
tile map either way.
"""
from __future__ import annotations

import hashlib
import json
from dataclasses import dataclass
from pathlib import Path

# Tile codes shared with hwsim/fabrics/*.json. 'Rsv' is switch-only: the router
# exists and forwards traffic, but no compute/memory unit is attached.
TILE_CODES = ('IO', 'MMU', 'PMU', 'CU', 'MU', 'Rsv')
UNIT_CODES = ('IO', 'MMU', 'PMU', 'CU', 'MU')
MODES = ('non-chiplet', 'chiplet')
# Absolute router coordinates are carried in fixed-width hardware fields.
MAX_COORD = 64


class DesignError(ValueError):
    """A design file that cannot describe a buildable fabric."""


@dataclass(frozen=True)
class Unit:
    """One instantiated unit, in both local (node) and absolute (chip) coordinates."""
    kind: str
    local_x: int
    local_y: int
    abs_x: int
    abs_y: int


@dataclass(frozen=True)
class Node:
    """One DAM context: a rectangular block of the chip's tile map."""
    cx: int
    cy: int
    x0: int
    y0: int
    width: int
    height: int
    tiles: tuple[tuple[str, ...], ...]

    def units(self, kind: str) -> list[Unit]:
        """Units of one kind in row-major order.

        Index order is internal to a node: units self-filter configuration by
        absolute Location, so nothing outside the node depends on it.
        """
        found = []
        for ly, row in enumerate(self.tiles):
            for lx, tile in enumerate(row):
                if tile == kind:
                    found.append(Unit(kind, lx, ly, self.x0 + lx, self.y0 + ly))
        return found

    def counts(self) -> dict[str, int]:
        return {kind: len(self.units(kind)) for kind in UNIT_CODES}

    @property
    def lanes(self) -> int:
        """DAM boundary lanes: data and credit, on all four sides."""
        return 4 * (self.width + self.height)

    def class_key(self) -> str:
        """Nodes with identical local tile maps compile to the same model.

        Absolute position is deliberately excluded: it is applied at runtime by
        ``set_location``, exactly as the single-model chiplet build already does.
        """
        body = json.dumps(self.tiles, separators=(',', ':'))
        return hashlib.sha256(body.encode()).hexdigest()[:12]


class Design:
    def __init__(self, data: dict, source: Path | None = None):
        self.source = source
        self.data = data
        self.name = data.get('name') or (source.stem if source else '<unnamed>')
        self.description = data.get('description', '')
        self.mode = data.get('mode', 'non-chiplet')
        self.grid = [tuple(row) for row in data.get('grid', [])]
        partition = data.get('partition') or {}
        self.col_widths = list(partition.get('col_widths', []))
        self.row_heights = list(partition.get('row_heights', []))
        self.generator = data.get('generator')
        self.validate()

    # ---------------------------------------------------------------- loading
    @classmethod
    def load(cls, path: str | Path) -> 'Design':
        path = Path(path)
        try:
            data = json.loads(path.read_text())
        except json.JSONDecodeError as exc:
            raise DesignError(f'{path}: not valid JSON: {exc}') from exc
        return cls(data, source=path)

    def to_json(self) -> str:
        """Round-trippable text, with the grid one row per line for reviewable diffs."""
        rows = ',\n    '.join(
            '[' + ', '.join(f'{tile!r}'.replace("'", '"').rjust(5) for tile in row) + ']'
            for row in self.grid)
        body = {k: v for k, v in (
            ('name', self.name), ('description', self.description), ('mode', self.mode),
            ('generator', self.generator)) if v}
        head = json.dumps(body, indent=2)[1:-1].rstrip().rstrip(',')
        partition = json.dumps({'col_widths': self.col_widths, 'row_heights': self.row_heights})
        return '{' + head + ',\n  "grid": [\n    ' + rows + '\n  ],\n  "partition": ' + partition + '\n}\n'

    # ------------------------------------------------------------- validation
    def validate(self) -> None:
        if self.mode not in MODES:
            raise DesignError(f'{self.name}: mode must be one of {MODES}, got {self.mode!r}')
        if not self.grid or not self.grid[0]:
            raise DesignError(f'{self.name}: grid must have at least one row and column')
        width = len(self.grid[0])
        for y, row in enumerate(self.grid):
            if len(row) != width:
                raise DesignError(f'{self.name}: grid row {y} has width {len(row)}, expected {width}')
            for x, tile in enumerate(row):
                if tile not in TILE_CODES:
                    raise DesignError(f'{self.name}: unknown tile {tile!r} at ({x},{y}); '
                                      f'expected one of {TILE_CODES}')
        if not self.col_widths or not self.row_heights:
            raise DesignError(f'{self.name}: partition needs non-empty col_widths and row_heights')
        for label, sizes, total in (('col_widths', self.col_widths, width),
                                    ('row_heights', self.row_heights, len(self.grid))):
            if any(not isinstance(v, int) or v <= 0 for v in sizes):
                raise DesignError(f'{self.name}: {label} must be positive integers, got {sizes}')
            if sum(sizes) != total:
                raise DesignError(f'{self.name}: {label} sums to {sum(sizes)}, but the grid '
                                  f'is {total} in that dimension')
        if width > MAX_COORD or len(self.grid) > MAX_COORD:
            raise DesignError(f'{self.name}: {width}x{len(self.grid)} exceeds the '
                              f'{MAX_COORD}x{MAX_COORD} hardware coordinate space')
        self._validate_pmu_grid()
        # Embedded MMU PMUs must have an unambiguous local backbone anchor.
        from neighbor_topology import topology
        for node in self.nodes():
            topology(self, node)

    def _validate_pmu_grid(self) -> None:
        """The PMU neighbor mesh is a rectangle, and each node owns a sub-rectangle.

        The neighbor interconnect is a separate XY-routed mesh indexed by PMU grid
        coordinates, not by router coordinates. It only works if every PMU-bearing
        row holds the same number of PMUs, and it can only be cut along node seams
        if each node's PMUs form a contiguous block of that mesh.
        """
        rows = self.pmu_rows()
        if not rows:
            return
        widths = {len(row) for row in rows.values()}
        if len(widths) != 1:
            raise DesignError(f'{self.name}: PMU rows hold differing PMU counts {sorted(widths)}; '
                              'the neighbor mesh must be rectangular')
        for node in self.nodes():
            coords = [self.pmu_grid_coord(u.abs_x, u.abs_y) for u in node.units('PMU')]
            if not coords:
                continue
            xs, ys = {c[0] for c in coords}, {c[1] for c in coords}
            if len(coords) != len(xs) * len(ys) or \
                    max(xs) - min(xs) + 1 != len(xs) or max(ys) - min(ys) + 1 != len(ys):
                raise DesignError(f'{self.name}: node ({node.cx},{node.cy}) owns a non-rectangular '
                                  'block of the PMU neighbor mesh; the partition cannot be wired')

    # --------------------------------------------------------------- geometry
    @property
    def width(self) -> int:
        return len(self.grid[0])

    @property
    def height(self) -> int:
        return len(self.grid)

    @property
    def grid_x(self) -> int:
        return len(self.col_widths)

    @property
    def grid_y(self) -> int:
        return len(self.row_heights)

    def origins(self) -> tuple[list[int], list[int]]:
        def prefix(sizes):
            out, total = [], 0
            for size in sizes:
                out.append(total)
                total += size
            return out
        return prefix(self.col_widths), prefix(self.row_heights)

    def nodes(self) -> list[Node]:
        """Nodes in driver order: row-major, ``cy * grid_x + cx``."""
        xs, ys = self.origins()
        out = []
        for cy, y0 in enumerate(ys):
            for cx, x0 in enumerate(xs):
                w, h = self.col_widths[cx], self.row_heights[cy]
                tiles = tuple(tuple(self.grid[y][x0:x0 + w]) for y in range(y0, y0 + h))
                out.append(Node(cx, cy, x0, y0, w, h, tiles))
        return out

    def node_classes(self) -> dict[str, list[Node]]:
        """Distinct compiled models, keyed by local tile map, in first-seen order."""
        classes: dict[str, list[Node]] = {}
        for node in self.nodes():
            classes.setdefault(node.class_key(), []).append(node)
        return classes

    def counts(self) -> dict[str, int]:
        totals = {code: 0 for code in TILE_CODES}
        for row in self.grid:
            for tile in row:
                totals[tile] += 1
        return {k: v for k, v in totals.items() if v}

    # ------------------------------------------------------------- PMU mesh
    def pmu_rows(self) -> dict[int, list[int]]:
        """Router rows holding PMUs -> the x coordinates of those PMUs, ascending."""
        rows: dict[int, list[int]] = {}
        for y, row in enumerate(self.grid):
            xs = [x for x, tile in enumerate(row) if tile == 'PMU']
            if xs:
                rows[y] = xs
        return rows

    def pmu_grid_coord(self, abs_x: int, abs_y: int) -> tuple[int, int]:
        """Router coordinate -> (column, row) in the PMU neighbor mesh.

        Neighbor rows are ranked by router row and columns by router column, which
        reproduces the GRID_N-derived numbering for the standard motif (its PMU
        columns alternate between odd and even router x on successive rows).
        """
        rows = self.pmu_rows()
        if abs_y not in rows or abs_x not in rows[abs_y]:
            raise DesignError(f'{self.name}: no PMU at ({abs_x},{abs_y})')
        return rows[abs_y].index(abs_x), sorted(rows).index(abs_y)

    def pmu_mesh_size(self) -> tuple[int, int]:
        rows = self.pmu_rows()
        return (len(next(iter(rows.values()))) if rows else 0, len(rows))

    # ----------------------------------------------------------------- links
    def links(self) -> list[tuple[int, int, int, int]]:
        """Directed (src node, src lane, dst node, dst lane) for every mesh lane.

        Lane order matches NodeWorker.bsv: left, right, top, bottom for data,
        then the same four for credit. Horizontal neighbours share a height and
        vertical neighbours share a width, so paired sides always have equal
        lane counts even though nodes differ in size.
        """
        nodes = {(n.cx, n.cy): n for n in self.nodes()}
        out = []
        for (cx, cy), node in nodes.items():
            index = cy * self.grid_x + cx
            h, w = node.height, node.width
            for base in (0, node.lanes // 2):
                right = nodes.get((cx + 1, cy))
                if right is not None:
                    other = index + 1
                    obase = base if base == 0 else right.lanes // 2
                    for p in range(h):
                        out.append((index, base + h + p, other, obase + p))
                        out.append((other, obase + p, index, base + h + p))
                below = nodes.get((cx, cy + 1))
                if below is not None:
                    other = index + self.grid_x
                    obase = base if base == 0 else below.lanes // 2
                    for p in range(w):
                        out.append((index, base + 2 * h + w + p, other, obase + 2 * below.height + p))
                        out.append((other, obase + 2 * below.height + p, index, base + 2 * h + w + p))
        return out

    # ------------------------------------------------------------ provenance
    def fingerprint(self) -> str:
        """Stable hash of everything that changes compiled hardware."""
        body = json.dumps({'mode': self.mode, 'grid': [list(r) for r in self.grid],
                           'col_widths': self.col_widths, 'row_heights': self.row_heights},
                          separators=(',', ':'), sort_keys=True)
        return hashlib.sha256(body.encode()).hexdigest()

    def render(self, node_boundaries: bool = True) -> str:
        """Checkerboard view, with node cuts marked. For review and test goldens."""
        xs, ys = self.origins()
        cuts_x = set(xs[1:]) if node_boundaries else set()
        cuts_y = set(ys[1:]) if node_boundaries else set()
        short = {'Rsv': '..', 'MMU': 'MM', 'PMU': 'PM', 'IO': 'IO', 'CU': 'CU', 'MU': 'MU'}
        header = '    ' + ''.join(('| ' if x in cuts_x else '') + f'{x:>3}' for x in range(self.width))
        lines = [header]
        for y, row in enumerate(self.grid):
            if y in cuts_y:
                lines.append('    ' + '-' * (len(header) - 4))
            lines.append(f'{y:>3} ' + ''.join(
                ('| ' if x in cuts_x else '') + f'{short[tile]:>3}' for x, tile in enumerate(row)))
        return '\n'.join(lines)
