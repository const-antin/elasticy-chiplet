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

# Tile codes shared with the compiler. 'Rsv' is switch-only: the router
# exists and forwards traffic, but no compute/memory unit is attached.
TILE_CODES = ('IO', 'MMU', 'PMU', 'CU', 'MU', 'COMM', 'Rsv')
UNIT_CODES = ('IO', 'MMU', 'PMU', 'CU', 'MU', 'COMM')
MODES = ('non-chiplet', 'chiplet')
OFFCHIP_BACKENDS = ('credits', 'ramulator')
RAMULATOR_PRESETS = ('hbm1', 'hbm2', 'hbm3', 'hbm4', 'ddr3', 'ddr4', 'ddr5',
                     'gddr6', 'gddr7', 'lpddr5', 'lpddr6')
# Absolute router coordinates are carried in fixed-width hardware fields.
MAX_COORD = 128
# PMU spill lanes: the NoC mesh edge, then the five BFS control channels
# (req_space, rsp_space, dealloc, upd, req_data), each over every node edge port.
SPILL_PLANES = 6
MAX_LANES = 1024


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
class Chiplet:
    """One physical chiplet: a rectangular block of tiles containing >=1 DAM nodes."""
    id: int
    cx: int
    cy: int
    x0: int
    y0: int
    width: int
    height: int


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
        chiplets = data.get('chiplets')
        self._explicit_chiplets = chiplets is not None
        if chiplets is not None:
            self.chiplet_col_widths = list(chiplets.get('col_widths', []))
            self.chiplet_row_heights = list(chiplets.get('row_heights', []))
        elif self.mode == 'chiplet':
            self.chiplet_col_widths = list(self.col_widths)
            self.chiplet_row_heights = list(self.row_heights)
        else:
            self.chiplet_col_widths = [len(self.grid[0])] if self.grid and self.grid[0] else []
            self.chiplet_row_heights = [len(self.grid)] if self.grid else []
        self.inter_chiplet = dict(data['inter_chiplet']) if data.get('inter_chiplet') is not None else None
        self.offchip_memory = dict(data['offchip_memory']) if data.get('offchip_memory') is not None else None
        self._explicit_clock_ghz = 'clock_ghz' in data and data['clock_ghz'] is not None
        self.clock_ghz = float(data['clock_ghz']) if self._explicit_clock_ghz else 1.0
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
            ('clock_ghz', self.clock_ghz if self._explicit_clock_ghz else None),
            ('generator', self.generator)) if v is not None and v != ''}
        head = json.dumps(body, indent=2)[1:-1].rstrip().rstrip(',')
        partition = json.dumps({'col_widths': self.col_widths, 'row_heights': self.row_heights})
        extra = ''
        if self.is_partitioned_chiplet() or (self._explicit_chiplets and self.mode == 'chiplet'):
            chiplets = json.dumps({'col_widths': self.chiplet_col_widths, 'row_heights': self.chiplet_row_heights})
            extra += ',\n  "chiplets": ' + chiplets
        if self.inter_chiplet is not None:
            extra += ',\n  "inter_chiplet": ' + json.dumps(self.inter_chiplet)
        if self.offchip_memory is not None:
            extra += ',\n  "offchip_memory": ' + json.dumps(self.offchip_memory)
        return '{' + head + ',\n  "grid": [\n    ' + rows + '\n  ],\n  "partition": ' + partition + extra + '\n}\n'

    # ------------------------------------------------------------- validation
    def validate(self) -> None:
        if self.mode not in MODES:
            raise DesignError(f'{self.name}: mode must be one of {MODES}, got {self.mode!r}')
        if not (isinstance(self.clock_ghz, (int, float)) and self.clock_ghz > 0 and self.clock_ghz < 1000):
            raise DesignError(f'{self.name}: clock_ghz must be a positive number < 1000, got {self.clock_ghz!r}')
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
        self._validate_chiplets(width, len(self.grid))
        self._validate_inter_chiplet()
        self._validate_offchip_memory()
        self._validate_pmu_grid()
        # Embedded MMU PMUs must have an unambiguous local backbone anchor.
        from neighbor_topology import topology
        for node in self.nodes():
            topology(self, node)

    def _validate_chiplets(self, width: int, height: int) -> None:
        if not self.chiplet_col_widths or not self.chiplet_row_heights:
            raise DesignError(f'{self.name}: chiplets needs non-empty col_widths and row_heights')
        for label, sizes, total in (('chiplets.col_widths', self.chiplet_col_widths, width),
                                    ('chiplets.row_heights', self.chiplet_row_heights, height)):
            if any(not isinstance(v, int) or v <= 0 for v in sizes):
                raise DesignError(f'{self.name}: {label} must be positive integers, got {sizes}')
            if sum(sizes) != total:
                raise DesignError(f'{self.name}: {label} sums to {sum(sizes)}, but the grid '
                                  f'is {total} in that dimension')
        if self.mode == 'non-chiplet' and (len(self.chiplet_col_widths) != 1 or len(self.chiplet_row_heights) != 1):
            raise DesignError(f'{self.name}: non-chiplet designs describe one chip and cannot '
                              'declare multiple chiplets')
        def cuts(sizes):
            out, total = set(), 0
            for s in sizes[:-1]:
                total += s
                out.add(total)
            return out
        if not cuts(self.chiplet_col_widths).issubset(cuts(self.col_widths)):
            raise DesignError(f'{self.name}: chiplet column boundaries must align with partition col_widths')
        if not cuts(self.chiplet_row_heights).issubset(cuts(self.row_heights)):
            raise DesignError(f'{self.name}: chiplet row boundaries must align with partition row_heights')
        if self.mode == 'chiplet':
            if not self.is_hierarchical():
                raise DesignError(
                    f'{self.name}: chiplet designs require hierarchical routing with a COMM node; '
                    'use non-chiplet (monolithic) mode for fabrics without COMM')
            for chip in self.chiplets():
                has_comm = any(
                    self.grid[y][x] == 'COMM'
                    for y in range(chip.y0, chip.y0 + chip.height)
                    for x in range(chip.x0, chip.x0 + chip.width)
                )
                if not has_comm:
                    raise DesignError(
                        f'{self.name}: chiplet ({chip.cx},{chip.cy}) is missing a COMM node; '
                        'every chiplet must use hierarchical routing with a COMM node')
        elif self.is_hierarchical():
            raise DesignError(
                f'{self.name}: non-chiplet (monolithic) designs must not use hierarchical COMM nodes')

    def _validate_inter_chiplet(self) -> None:
        if self.inter_chiplet is None:
            return
        if self.mode != 'chiplet':
            raise DesignError(f'{self.name}: inter_chiplet settings only apply to chiplet designs')
        if not isinstance(self.inter_chiplet, dict):
            raise DesignError(f'{self.name}: inter_chiplet must be an object')
        allowed = {'credits', 'period', 'latency_cycles', 'bypass'}
        unknown = set(self.inter_chiplet) - allowed
        if unknown:
            raise DesignError(f'{self.name}: unknown inter_chiplet keys {sorted(unknown)}; expected {sorted(allowed)}')
        if 'credits' in self.inter_chiplet:
            v = self.inter_chiplet['credits']
            if type(v) is not int or v < 0:
                raise DesignError(f'{self.name}: inter_chiplet.credits must be a non-negative integer, got {v!r}')
        if 'period' in self.inter_chiplet:
            v = self.inter_chiplet['period']
            if type(v) is not int or v < 1:
                raise DesignError(f'{self.name}: inter_chiplet.period must be a positive integer, got {v!r}')
        if 'latency_cycles' in self.inter_chiplet:
            v = self.inter_chiplet['latency_cycles']
            if type(v) is not int or not (1 <= v <= 128):
                raise DesignError(f'{self.name}: inter_chiplet.latency_cycles must be 1..128, got {v!r}')
        if 'bypass' in self.inter_chiplet and type(self.inter_chiplet['bypass']) is not bool:
            raise DesignError(f'{self.name}: inter_chiplet.bypass must be a boolean')

    def _validate_offchip_memory(self) -> None:
        if self.offchip_memory is None:
            return
        if not isinstance(self.offchip_memory, dict):
            raise DesignError(f'{self.name}: offchip_memory must be an object')
        backend = self.offchip_memory.get('backend', 'credits')
        if backend not in OFFCHIP_BACKENDS:
            raise DesignError(f'{self.name}: offchip_memory.backend must be one of '
                              f'{OFFCHIP_BACKENDS}, got {backend!r}')
        if backend == 'credits':
            allowed = {'backend', 'read_refill', 'write_refill', 'refill_period'}
            unknown = set(self.offchip_memory) - allowed
            if unknown:
                raise DesignError(f'{self.name}: unknown credit offchip_memory keys {sorted(unknown)}')
            for key in ('read_refill', 'write_refill'):
                if key in self.offchip_memory:
                    v = self.offchip_memory[key]
                    if type(v) is not int or v < 0:
                        raise DesignError(f'{self.name}: offchip_memory.{key} must be a non-negative integer, got {v!r}')
            if 'refill_period' in self.offchip_memory:
                v = self.offchip_memory['refill_period']
                if type(v) is not int or v < 1:
                    raise DesignError(f'{self.name}: offchip_memory.refill_period must be >= 1, got {v!r}')
            return
        allowed = {'backend', 'preset', 'channels', 'org', 'rate', 'refresh',
                   'address_order', 'fabric_period_fs', 'local_memory_read_tiles', 'config'}
        unknown = set(self.offchip_memory) - allowed
        if unknown:
            raise DesignError(f'{self.name}: unknown ramulator offchip_memory keys {sorted(unknown)}')
        if 'preset' in self.offchip_memory and self.offchip_memory['preset'] not in RAMULATOR_PRESETS:
            raise DesignError(f'{self.name}: offchip_memory.preset must be one of {RAMULATOR_PRESETS}')
        if 'channels' in self.offchip_memory:
            c = self.offchip_memory['channels']
            if type(c) is not int or c < 1 or c > 64 or (c & (c - 1)):
                raise DesignError(f'{self.name}: offchip_memory.channels must be a power of two in 1..64, got {c!r}')
        if 'refresh' in self.offchip_memory and self.offchip_memory['refresh'] not in ('auto', 'per-bank', 'all-bank'):
            raise DesignError(f'{self.name}: offchip_memory.refresh must be auto, per-bank, or all-bank')
        if 'address_order' in self.offchip_memory and self.offchip_memory['address_order'] not in ('bank-column-sid', 'bank-sid-column'):
            raise DesignError(f'{self.name}: offchip_memory.address_order must be bank-column-sid or bank-sid-column')
        if 'fabric_period_fs' in self.offchip_memory:
            v = self.offchip_memory['fabric_period_fs']
            if type(v) is not int or v < 1:
                raise DesignError(f'{self.name}: offchip_memory.fabric_period_fs must be a positive integer')
        if 'local_memory_read_tiles' in self.offchip_memory:
            v = self.offchip_memory['local_memory_read_tiles']
            if type(v) is not int or not (1 <= v <= 64):
                raise DesignError(f'{self.name}: offchip_memory.local_memory_read_tiles must be 1..64')
        for key in ('org', 'rate', 'config'):
            if key in self.offchip_memory and not isinstance(self.offchip_memory[key], str):
                raise DesignError(f'{self.name}: offchip_memory.{key} must be a string')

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

    @property
    def chiplet_grid_x(self) -> int:
        return len(self.chiplet_col_widths)

    @property
    def chiplet_grid_y(self) -> int:
        return len(self.chiplet_row_heights)

    def chiplet_origins(self) -> tuple[list[int], list[int]]:
        def prefix(sizes):
            out, total = [], 0
            for size in sizes:
                out.append(total)
                total += size
            return out
        return prefix(self.chiplet_col_widths), prefix(self.chiplet_row_heights)

    def chiplets(self) -> list[Chiplet]:
        """Physical chiplets in row-major order, ``cy * chiplet_grid_x + cx``."""
        xs, ys = self.chiplet_origins()
        out = []
        for cy, y0 in enumerate(ys):
            for cx, x0 in enumerate(xs):
                w, h = self.chiplet_col_widths[cx], self.chiplet_row_heights[cy]
                out.append(Chiplet(cy * self.chiplet_grid_x + cx, cx, cy, x0, y0, w, h))
        return out

    def chiplet_of(self, node: Node) -> Chiplet:
        """The physical chiplet that contains *node*."""
        for chip in self.chiplets():
            if (chip.x0 <= node.x0 < chip.x0 + chip.width and
                    chip.y0 <= node.y0 < chip.y0 + chip.height):
                return chip
        raise DesignError(f'{self.name}: node ({node.cx},{node.cy}) falls outside every chiplet')

    def chiplet_nodes(self, chiplet: Chiplet) -> list[Node]:
        """All DAM nodes belonging to *chiplet*, in driver order."""
        return [n for n in self.nodes()
                if (chiplet.x0 <= n.x0 < chiplet.x0 + chiplet.width and
                    chiplet.y0 <= n.y0 < chiplet.y0 + chiplet.height)]

    def same_chiplet(self, a: Node, b: Node) -> bool:
        return self.chiplet_of(a).id == self.chiplet_of(b).id

    def is_partitioned_chiplet(self) -> bool:
        """True when a chiplet design splits at least one chiplet across >1 DAM nodes."""
        return self.mode == 'chiplet' and (
            self.chiplet_grid_x != self.grid_x or self.chiplet_grid_y != self.grid_y)

    def is_hierarchical(self) -> bool:
        """True when each chiplet carries a dedicated COMM upper-router tile."""
        return bool((self.generator or {}).get('hierarchical')) or any('COMM' in row for row in self.grid)

    def is_gateway_node(self, node: Node) -> bool:
        """True for the top-left DAM context of a partitioned hierarchical chiplet."""
        if not (self.is_partitioned_chiplet() and self.is_hierarchical()):
            return False
        chip = self.chiplet_of(node)
        return (node.x0, node.y0) == (chip.x0, chip.y0)

    def upper_node_index(self, chip_id: int) -> int:
        """Index of a chiplet's dedicated DamUpperNode (COMM) after all fabric nodes."""
        return len(self.nodes()) + chip_id

    def gateway_lane_base(self, node: Node, transport_mode: str = 'hybrid', cache_memory: bool = False) -> int:
        """First physical lane of a gateway fabric node's 5-lane upper-router port."""
        planes = 5 if transport_mode == 'hybrid' else 2
        w, h = self.spill_size(node)
        cache = self.cache_lanes_per_node() if (cache_memory and len(self.nodes()) > 1) else 0
        return planes * 2 * (node.width + node.height) + 14 * (w + h) + cache

    def upper_links(self, transport_mode: str = 'hybrid', cache_memory: bool = False) -> list[tuple[int, int, int, int]]:
        """Physical DAM links for partitioned hierarchical chiplets' DamUpperNodes.

        Connects each chiplet's gateway fabric node (5 lanes) to its DamUpperNode
        (lanes 20..24), and joins adjacent chiplets' DamUpperNodes across package
        boundaries (west=0, east=1, north=2, south=3 across 5 hybrid planes).
        """
        if not (self.is_partitioned_chiplet() and self.is_hierarchical()):
            return []
        chips = {(c.cx, c.cy): c for c in self.chiplets()}
        out = []
        for chip in self.chiplets():
            upper = self.upper_node_index(chip.id)
            gw = next(n for n in self.chiplet_nodes(chip) if self.is_gateway_node(n))
            gw_idx = gw.cy * self.grid_x + gw.cx
            gw_base = self.gateway_lane_base(gw, transport_mode, cache_memory)
            for p in range(5):
                out.append((gw_idx, gw_base + p, upper, 20 + p))
                out.append((upper, 20 + p, gw_idx, gw_base + p))
            east = chips.get((chip.cx + 1, chip.cy))
            if east is not None:
                ue = self.upper_node_index(east.id)
                for p in range(5):
                    out.append((upper, 4 * p + 1, ue, 4 * p + 0))
                    out.append((ue, 4 * p + 0, upper, 4 * p + 1))
            south = chips.get((chip.cx, chip.cy + 1))
            if south is not None:
                us = self.upper_node_index(south.id)
                for p in range(5):
                    out.append((upper, 4 * p + 3, us, 4 * p + 2))
                    out.append((us, 4 * p + 2, upper, 4 * p + 3))
        return out

    def uses_external_offchip_pool(self, node: Node | None = None) -> bool:
        """True when off-chip credits are arbitrated across >1 DAM nodes per chip."""
        if self.mode == 'non-chiplet':
            return len(self.nodes()) > 1
        if node is not None:
            return len(self.chiplet_nodes(self.chiplet_of(node))) > 1
        return self.is_partitioned_chiplet()

    def uses_io_pmu(self) -> bool:
        """IO-PMU neighbor slots apply to unpartitioned whole-chiplet nodes."""
        return self.mode == 'chiplet' and not self.is_partitioned_chiplet()

    def fabric_period_fs(self) -> int:
        """Fabric clock period in femtoseconds (1 GHz = 1_000_000 fs)."""
        if self.offchip_memory and 'fabric_period_fs' in self.offchip_memory:
            return int(self.offchip_memory['fabric_period_fs'])
        return max(1, round(1_000_000.0 / self.clock_ghz))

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

    # ------------------------------------------------------------ cache nodes
    # The cache backend needs one chip-wide L2, and a fabric node cannot hold
    # it: each sees only its own tiles, so an in-node mkL2Subsystem would be a
    # bank rather than the chip's L2, and the machine would then depend on how
    # many processes the simulation used. The L2 gets a node of its own.
    #
    # Everything here is opt-in. With cache=False these return nothing and the
    # PMU path is untouched, which is what lets the two backends share one
    # design file.

    def cache_lanes_per_node(self) -> int:
        """One lane out for a request, one back for a response."""
        return 2

    def l2_node_index(self) -> int:
        """The L2 sits after every fabric node, so fabric indices are unchanged."""
        return len(self.nodes())

    def cache_lane_base(self, node: Node, transport_mode: str = 'legacy') -> int:
        """First physical lane of a fabric node's cache seam pair.

        Cache lanes follow every other plane -- the transport's data/credit
        (legacy) or five hybrid planes, then the six spill planes -- so they
        cannot collide with mesh or spill lanes however the partition is
        shaped. DamCacheLaneBase in DamNodeProtocol.bsv must agree.
        """
        planes = 5 if transport_mode == 'hybrid' else 2
        w, h = self.spill_size(node)
        return planes * 2 * (node.width + node.height) + SPILL_PLANES * 2 * (w + h)

    def l2_cache_lane_base(self) -> int:
        """First seam lane on the L2 node.

        The L2 node declares a nominal 1x1 geometry with no spill slice, so the
        bridge reserves 8 (legacy) or 20 (hybrid) mesh lanes it never uses and
        the seams sit above both. CACHE_L2_LANE_BASE in L2Node.bsv must agree,
        or the generated links address lanes the node is not listening on.
        """
        return 24

    def l2_node_lanes(self) -> int:
        return self.l2_cache_lane_base() + self.cache_lanes_per_node() * len(self.nodes())

    def cache_links(self, transport_mode: str = 'legacy') -> list[tuple[int, int, int, int]]:
        """Directed physical links joining each fabric node's cache lanes to the L2 node.

        Appended to the physical mesh links after the transport expansion
        (backend.design_links), so the lane numbers here are already physical;
        the driver's routing is a flat list of (src node, src lane, dst node,
        dst lane) and is not mesh-specific.
        """
        l2 = self.l2_node_index()
        base = self.l2_cache_lane_base()
        out = []
        for index, node in enumerate(self.nodes()):
            req = self.cache_lane_base(node, transport_mode)
            out.append((index, req, l2, base + 2 * index))
            out.append((l2, base + 2 * index + 1, index, req + 1))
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

    # ------------------------------------------------------------ spill mesh
    def spill_size(self, node: Node) -> tuple[int, int]:
        """The node's slice of its chiplet's PMU neighbor grid, whose edges get spill lanes.

        Only chips split across multiple DAM nodes (or non-chiplet designs)
        spill across intra-chip seams. Unpartitioned whole-chiplet nodes keep a
        node-local neighbor grid and report (0, 0).
        """
        if not self.uses_external_offchip_pool(node):
            return (0, 0)
        from neighbor_topology import topology
        grid = topology(self, node)
        return grid.width, grid.height

    def spill_origin(self, node: Node) -> tuple[int, int]:
        """Chiplet-wide neighbor-grid coordinate of the node's local (0,0)."""
        if not self.uses_external_offchip_pool(node):
            return (0, 0)
        from neighbor_topology import origin
        return origin(self, node)

    def spill_peers(self, node: Node) -> int:
        """Adjacent nodes in the same chiplet across spill seams: bit 0 left, 1 right, 2 top, 3 bottom."""
        if not self.uses_external_offchip_pool(node):
            return 0
        by_pos = {(n.cx, n.cy): n for n in self.nodes()}
        return sum(1 << bit for bit, (dx, dy) in enumerate(((-1, 0), (1, 0), (0, -1), (0, 1)))
                   if (node.cx + dx, node.cy + dy) in by_pos
                   and self.same_chiplet(node, by_pos[(node.cx + dx, node.cy + dy)]))

    def node_lanes(self, node: Node) -> int:
        """Every DAM lane of a legacy-transport node: data, credit, then spill."""
        w, h = self.spill_size(node)
        return node.lanes + SPILL_PLANES * 2 * (w + h)

    # ----------------------------------------------------------------- links
    def links(self) -> list[tuple[int, int, int, int]]:
        """Directed (src node, src lane, dst node, dst lane) for every mesh lane.

        Lane order matches NodeWorker.bsv: left, right, top, bottom for data,
        then the same four for credit. Horizontal neighbours share a height and
        vertical neighbours share a width, so paired sides always have equal
        lane counts even though nodes differ in size. Spill planes follow, each
        in the same side order over the node's neighbor-grid slice.
        """
        nodes = {(n.cx, n.cy): n for n in self.nodes()}
        out = []
        intra_only = self.is_partitioned_chiplet() and self.is_hierarchical()
        for (cx, cy), node in nodes.items():
            index = cy * self.grid_x + cx
            h, w = node.height, node.width
            for base in (0, node.lanes // 2):
                right = nodes.get((cx + 1, cy))
                if right is not None and (not intra_only or self.same_chiplet(node, right)):
                    other = index + 1
                    obase = base if base == 0 else right.lanes // 2
                    for p in range(h):
                        out.append((index, base + h + p, other, obase + p))
                        out.append((other, obase + p, index, base + h + p))
                below = nodes.get((cx, cy + 1))
                if below is not None and (not intra_only or self.same_chiplet(node, below)):
                    other = index + self.grid_x
                    obase = base if base == 0 else below.lanes // 2
                    for p in range(w):
                        out.append((index, base + 2 * h + w + p, other, obase + 2 * below.height + p))
                        out.append((other, obase + 2 * below.height + p, index, base + 2 * h + w + p))
            out.extend(self._spill_links(nodes, node))
        return out

    def _spill_links(self, nodes: dict, node: Node) -> list[tuple[int, int, int, int]]:
        w, h = self.spill_size(node)
        if not w:
            return []
        index = node.cy * self.grid_x + node.cx
        out = []
        for other, facing in ((nodes.get((node.cx + 1, node.cy)), 'right'),
                              (nodes.get((node.cx, node.cy + 1)), 'bottom')):
            if other is None or not self.same_chiplet(node, other):
                continue
            ow, oh = self.spill_size(other)
            if (facing == 'right' and oh != h) or (facing == 'bottom' and ow != w):
                raise DesignError(f'{self.name}: nodes ({node.cx},{node.cy}) and ({other.cx},{other.cy}) '
                                  'present different neighbor-grid edges across their seam')
            target = other.cy * self.grid_x + other.cx
            for plane in range(SPILL_PLANES):
                base = node.lanes + plane * 2 * (w + h)
                obase = other.lanes + plane * 2 * (ow + oh)
                if facing == 'right':
                    pairs = [(base + h + p, obase + p) for p in range(h)]
                else:
                    pairs = [(base + 2 * h + w + p, obase + 2 * oh + p) for p in range(w)]
                for mine, theirs in pairs:
                    out.append((index, mine, target, theirs))
                    out.append((target, theirs, index, mine))
        return out

    # ------------------------------------------------------------ provenance
    def fingerprint(self) -> str:
        """Stable hash of everything that changes compiled hardware."""
        payload = {'mode': self.mode, 'grid': [list(r) for r in self.grid],
                   'col_widths': self.col_widths, 'row_heights': self.row_heights}
        if self.is_partitioned_chiplet():
            payload['chiplets'] = {'col_widths': self.chiplet_col_widths,
                                   'row_heights': self.chiplet_row_heights}
        if self.is_hierarchical():
            payload['hierarchical'] = True
        body = json.dumps(payload, separators=(',', ':'), sort_keys=True)
        return hashlib.sha256(body.encode()).hexdigest()

    def render(self, node_boundaries: bool = True) -> str:
        """Checkerboard view, with node cuts marked. For review and test goldens."""
        xs, ys = self.origins()
        cuts_x = set(xs[1:]) if node_boundaries else set()
        cuts_y = set(ys[1:]) if node_boundaries else set()
        short = {'Rsv': '..', 'MMU': 'MM', 'PMU': 'PM', 'IO': 'IO', 'CU': 'CU', 'MU': 'MU', 'COMM': 'CM'}
        header = '    ' + ''.join(('| ' if x in cuts_x else '') + f'{x:>3}' for x in range(self.width))
        lines = [header]
        for y, row in enumerate(self.grid):
            if y in cuts_y:
                lines.append('    ' + '-' * (len(header) - 4))
            lines.append(f'{y:>3} ' + ''.join(
                ('| ' if x in cuts_x else '') + f'{short[tile]:>3}' for x, tile in enumerate(row)))
        return '\n'.join(lines)
