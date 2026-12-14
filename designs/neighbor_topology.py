"""Coordinates for PMU spill networks; main-fabric coordinates never change.

Each DAM node builds its slice of the chip-wide neighbor grid. In a one-chip
(non-chiplet) design the slices meet at node seams: spill lanes join the edge
routers of adjacent slices, so PMU coordinates are chip-wide. Chiplets are
separate packages and keep independent grids.
"""
from dataclasses import dataclass

# PMUDir order in PMUTypes.bsv: DIR_N (+y), DIR_S (-y), DIR_W (-x), DIR_E (+x).
DIRECTIONS = ((0,1),(0,-1),(-1,0),(1,0))


@dataclass(frozen=True)
class NeighborTopology:
    width: int
    height: int
    standalone: tuple[tuple[int, int], ...]
    embedded: tuple[tuple[int, int], ...]
    io: tuple[tuple[int, int], ...] = ()

    @property
    def endpoints(self):
        return self.standalone + self.embedded + self.io

    @property
    def routes(self):
        """First-hop direction for each (source, target), source-major.

        Reverse BFS per destination gives shortest paths over occupied memory
        endpoints. Router-only holes cannot relay the five BFS control channels.
        """
        from collections import deque
        occupied = set(self.endpoints)
        directions = ((0,1),(0,-1),(-1,0),(1,0))
        routes = {}
        for target in self.endpoints:
            distance = {target: 0}
            queue = deque([target])
            while queue:
                x,y = queue.popleft()
                for dx,dy in directions:
                    other = (x+dx,y+dy)
                    if other in occupied and other not in distance:
                        distance[other] = distance[(x,y)]+1
                        queue.append(other)
            for source in self.endpoints:
                if source == target or source not in distance:
                    routes[source,target] = -1
                    continue
                x,y = source
                routes[source,target] = next(d for d,(dx,dy) in enumerate(directions)
                    if distance.get((x+dx,y+dy),len(occupied)) == distance[source]-1)
        return tuple(routes[a,b] for a in self.endpoints for b in self.endpoints)

    @property
    def flags(self):
        occupied = set(self.endpoints)
        return tuple(sum(1 << bit for bit, (dx,dy) in enumerate(DIRECTIONS)
                         if (x+dx,y+dy) in occupied)
            for x,y in self.endpoints)

    @property
    def slots(self):
        index = {xy: i for i, xy in enumerate(self.endpoints)}
        return tuple(index.get((x, y), -1)
                     for y in range(self.height) for x in range(self.width))


def topology(design, node=None, chiplet=None):
    """Global geometry, chiplet geometry, or node-local geometry, with stable unit index order.

    Each MMU and the PMUs around it form a 3x2 cell that mirrors the tiles:

        A  B  P0      A, B, C: the MMU's embedded PMUs, kept together
        C  P1  .      P0: east of the MMU;  P1: south of it

    A PMU with no MMU to its west (P1, or the bottom row's extra PMU) takes
    the cell's middle column. Across cells, P0 meets the next MMU's A and P1
    the next MMU's B: the same neighbours the router grid gives them.
    """
    from design import DesignError
    if node is None and chiplet is None and design.mode == 'chiplet' and len(design.nodes()) == 1:
        node = design.nodes()[0]
    if chiplet is not None:
        nodes = design.chiplet_nodes(chiplet)
    elif node is not None:
        nodes = [node]
    else:
        nodes = design.nodes()
    pmus = sorted((u for n in nodes for u in n.units('PMU')),
                  key=lambda u: (u.abs_y, u.abs_x))
    mmus = sorted((u for n in nodes for u in n.units('MMU')),
                  key=lambda u: (u.abs_y, u.abs_x))
    coords = [design.pmu_grid_coord(u.abs_x, u.abs_y) for u in pmus]
    if not coords:
        if mmus:
            raise DesignError('MMU neighbor topology requires compatible east PMUs')
        return NeighborTopology(1, 1, (), ())
    x0, y0 = min(x for x,y in coords), min(y for x,y in coords)
    width = max(x for x,y in coords)-x0+1
    height = max(y for x,y in coords)-y0+1

    def mmu_at(x, y):
        return 0 <= y < design.height and 0 <= x < design.width and design.grid[y][x] == 'MMU'

    by_router = {(u.abs_x,u.abs_y):xy for u,xy in zip(pmus,coords)}
    standalone = tuple((3*(x-x0) + (2 if mmu_at(u.abs_x-1, u.abs_y) else 1), y-y0)
                       for u,(x,y) in zip(pmus, coords))
    embedded = []
    for mmu in mmus:
        east = (mmu.abs_x+1,mmu.abs_y)
        if east not in by_router:
            raise DesignError(f'{design.name}: MMU ({mmu.abs_x},{mmu.abs_y}) '
                              'requires an immediately east PMU in the same DAM node')
        x,y = by_router[east]
        cx, cy = 3*(x-x0), y-y0
        if cy+1 >= height:
            raise DesignError(f'{design.name}: MMU ({mmu.abs_x},{mmu.abs_y}) '
                              'requires a PMU row below it in the same DAM node')
        embedded.extend(((cx,cy), (cx+1,cy), (cx,cy+1)))
    io = []
    if design.uses_io_pmu():
        # Every node is a whole chiplet. North/south IO occupy bottom-row
        # holes; west IO occupy column 2 of odd rows. No routers are added.
        ios = sorted((u for n in nodes for u in n.units('IO')),
                     key=lambda u: (u.abs_y, u.abs_x))
        if node is None:
            # Global topology is only meaningful for non-chiplet designs.
            raise DesignError('chiplet memory topology requires a node')
        for u in ios:
            if u.local_y == 0:
                io.append((3*((u.local_x-1)//2), height-1))
            elif u.local_x == 0:
                io.append((2, u.local_y))
            elif u.local_y == node.height-1:
                io.append((3*((u.local_x-1)//2)+2, height-1))
            else:
                raise DesignError('chiplet IO PMUs require perimeter IO placement')
    elif design.mode == 'non-chiplet':
        # Attach IO_3META_PMU units to unoccupied holes in their own node's
        # neighbor-grid slice so IO-hosted PMUs (e.g. Tag_Shuffle) can spill
        # into adjacent PMUs. Keep per-node placement identical between
        # topology(design, node=n) and topology(design): each node binds
        # io_units[0..min(len(n_ios), len(holes))-1] in sorted (abs_y, abs_x)
        # order to its own slice's holes; any excess IO on a tight corner slice
        # (e.g. 3x2 grid_n=1 node (0,0) with 2 IOs and 1 hole) stays unattached
        # (flags=0 in ModernHeteroSystem.bsv) rather than dropping all IOs on
        # the node or stealing another node's hole / scrambling IO order.
        occ = set(standalone) | set(embedded)
        for n in nodes:
            n_pmus = sorted(n.units('PMU'), key=lambda u: (u.abs_y, u.abs_x))
            if not n_pmus:
                continue
            n_coords = [design.pmu_grid_coord(u.abs_x, u.abs_y) for u in n_pmus]
            nx0, ny0 = min(x for x, y in n_coords), min(y for x, y in n_coords)
            nw = 3 * (max(x for x, y in n_coords) - nx0 + 1)
            nh = max(y for x, y in n_coords) - ny0 + 1
            ox, oy = 3 * (nx0 - x0), ny0 - y0
            holes = [
                (ox + lx, oy + ly)
                for ly in range(nh)
                for lx in range(nw)
                if (ox + lx, oy + ly) not in occ
            ]
            n_ios = sorted(n.units('IO'), key=lambda u: (u.abs_y, u.abs_x))
            for u, h in zip(n_ios, holes):
                io.append(h)
                occ.add(h)
    endpoints = standalone+tuple(embedded)+tuple(io)
    if len(set(endpoints)) != len(endpoints):
        raise DesignError(f'{design.name}: duplicate neighbor endpoint coordinates')
    if 3*width > 64 or height > 64:
        raise DesignError(f'{design.name}: expanded neighbor mesh exceeds 64x64 coordinates')
    return NeighborTopology(3*width,height,standalone,tuple(embedded),tuple(io))


def origin(design, node):
    """Chiplet-wide neighbor-grid coordinate of the node's local (0,0)."""
    coords = [design.pmu_grid_coord(u.abs_x, u.abs_y) for u in node.units('PMU')]
    if not coords:
        return (0, 0)
    chip_coords = [design.pmu_grid_coord(u.abs_x, u.abs_y)
                   for n in design.chiplet_nodes(design.chiplet_of(node))
                   for u in n.units('PMU')]
    cx0, cy0 = min(x for x, y in chip_coords), min(y for x, y in chip_coords)
    return 3 * (min(x for x, y in coords) - cx0), min(y for x, y in coords) - cy0


def closed_form_rows(grid):
    """PMUTypes' closed-form route over this grid: its ``rows`` constant.

    Cells ``A B P0 / C P1 .`` repeat below each other; a final ``. P2 .`` row
    may follow. Returns None when the grid is not that shape, because the
    hardware's route through occupied endpoints is only valid for it.
    """
    rows = 2*len({y for x,y in grid.embedded[::3]})
    def occupied(x, y):
        return (y%2 == 0 and y < rows) or (y%2 == 1 and x%3 != 2) or (y == rows and x%3 == 1)
    expected = {(x,y) for y in range(grid.height) for x in range(grid.width) if occupied(x,y)}
    return rows if expected == set(grid.standalone + grid.embedded) else None


def adjacent(design, node, direction):
    """The node across the seam in a PMUDir direction, or None."""
    dx, dy = DIRECTIONS[direction]
    return next((n for n in design.nodes() if (n.cx, n.cy) == (node.cx+dx, node.cy+dy)), None)


def cross_flags(design, node):
    """Per local endpoint, PMUDir bits whose neighbor lies in an adjacent node.

    The node's own flags stop at its edge. A bit here means the facing slot of
    the adjacent node (within the same chiplet) is a memory endpoint; hardware
    enables it only when the driver reports that node present, so the value is
    shared by every node of the class. Classes whose instances disagree cannot
    share one model.
    """
    grid = topology(design, node)
    if not design.uses_external_offchip_pool(node):
        return (0,)*len(grid.endpoints)
    votes = {}
    io_start = len(grid.standalone) + len(grid.embedded)
    pmu_pts = grid.standalone + grid.embedded
    base_w = max((x for x, _ in pmu_pts), default=0) + 1 if pmu_pts else grid.width
    base_h = max((y for _, y in pmu_pts), default=0) + 1 if pmu_pts else grid.height
    for other in design.node_classes()[node.class_key()]:
        chip_topo = topology(design, chiplet=design.chiplet_of(other))
        # IO PMU endpoints attach as intra-node leaves to their local neighbor PMUs
        # (matching PMUTypes.bsv routingDirection); they do not cross node seams so
        # interior node classes remain position-independent.
        chip = set(chip_topo.standalone) | set(chip_topo.embedded)
        ox, oy = origin(design, other)
        for e, (x,y) in enumerate(grid.endpoints):
            if e >= io_start:
                continue
            for bit, (dx,dy) in enumerate(DIRECTIONS):
                if 0 <= x+dx < base_w and 0 <= y+dy < base_h:
                    continue
                adj = adjacent(design, other, bit)
                if adj is not None and design.same_chiplet(other, adj):
                    votes.setdefault((e,bit), set()).add((ox+x+dx, oy+y+dy) in chip)
    if any(len(v) > 1 for v in votes.values()):
        from design import DesignError
        raise DesignError(f'{design.name}: node class {node.class_key()} faces different '
                          'neighbor endpoints at different positions')
    return tuple(sum(1 << bit for bit in range(4) if True in votes.get((e,bit), ()))
                 for e in range(len(grid.endpoints)))
