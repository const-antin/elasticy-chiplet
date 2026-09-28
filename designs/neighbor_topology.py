"""Coordinates for PMU spill networks; main-fabric coordinates never change.

The generated hardware currently has one independent network per DAM node.
The global map describes the intended geometry, not cross-node connectivity.
"""
from dataclasses import dataclass


@dataclass(frozen=True)
class NeighborTopology:
    width: int
    height: int
    standalone: tuple[tuple[int, int], ...]
    embedded: tuple[tuple[int, int], ...]

    @property
    def endpoints(self):
        return self.standalone + self.embedded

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
        return tuple(sum(1 << bit for bit, (dx,dy) in enumerate(
            ((0,1),(0,-1),(-1,0),(1,0))) if (x+dx,y+dy) in occupied)
            for x,y in self.endpoints)

    @property
    def slots(self):
        index = {xy: i for i, xy in enumerate(self.endpoints)}
        return tuple(index.get((x, y), -1)
                     for y in range(self.height) for x in range(self.width))


def topology(design, node=None):
    """Global geometry or node-local geometry, with stable unit index order.

    Each MMU and the PMUs around it form a 3x2 cell that mirrors the tiles:

        A  B  P0      A, B, C: the MMU's embedded PMUs, kept together
        C  P1  .      P0: east of the MMU;  P1: south of it

    A PMU with no MMU to its west (P1, or the bottom row's extra PMU) takes
    the cell's middle column. Across cells, P0 meets the next MMU's A and P1
    the next MMU's B: the same neighbours the router grid gives them.
    """
    from design import DesignError
    nodes = [node] if node is not None else design.nodes()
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
    endpoints = standalone+tuple(embedded)
    if len(set(endpoints)) != len(endpoints):
        raise DesignError(f'{design.name}: duplicate neighbor endpoint coordinates')
    if 3*width > 64 or height > 64:
        raise DesignError(f'{design.name}: expanded neighbor mesh exceeds 64x64 coordinates')
    return NeighborTopology(3*width,height,standalone,tuple(embedded))
