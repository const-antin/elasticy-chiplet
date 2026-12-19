#!/usr/bin/env python3
"""Compute per-link HybridVC context demand tables for Approach 2 (zero priority inversion).

Mirrors `hybridFlatRoute`, `hybridRoute`, and `hybridUpperRoute` in
`hardware/src/Interconnect/HybridVCTypes.bsv` so the compiler / config loader
can program `HybridSetupNode.set_ctx_demand(incoming, ctx, count)` and
`HybridUpperSetupNode.set_ctx_demand(incoming, ctx, count)` identically for
both local chiplet meshes and the hierarchical upper COMM mesh.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from typing import Iterable


@dataclass(frozen=True)
class LinkDemandKey:
    router_x: int
    router_y: int
    upper: bool
    incoming: str  # 'HNorth' | 'HSouth' | 'HWest' | 'HEast' | 'HGateway'
    context_id: int


def _flat_route(hx: int, hy: int, tx: int, ty: int, reverse: bool, route_yx: bool = False) -> str:
    y_first = reverse ^ route_yx
    if y_first:
        if ty < hy:
            return 'HNorth'
        if ty > hy:
            return 'HSouth'
        if tx < hx:
            return 'HWest'
        if tx > hx:
            return 'HEast'
        return 'HLocal'
    if tx < hx:
        return 'HWest'
    if tx > hx:
        return 'HEast'
    if ty < hy:
        return 'HNorth'
    if ty > hy:
        return 'HSouth'
    return 'HLocal'


def _step(hx: int, hy: int, direction: str, step_x: int = 1, step_y: int = 1) -> tuple[int, int]:
    if direction == 'HWest':
        return hx - step_x, hy
    if direction == 'HEast':
        return hx + step_x, hy
    if direction == 'HNorth':
        return hx, hy - step_y
    if direction == 'HSouth':
        return hx, hy + step_y
    return hx, hy


def trace_route_links(
    src: tuple[int, int],
    dst: tuple[int, int],
    context_id: int,
    *,
    route_yx: bool = False,
    hierarchical: bool = True,
    local_width: int = 9,
    local_height: int = 10,
) -> list[LinkDemandKey]:
    """Return every (router, upper, incoming_dir, ctx) traversed by src -> dst."""
    if src == dst:
        return []
    sx, sy = src
    dx, dy = dst

    def origin(x: int, y: int) -> tuple[int, int]:
        return (x // local_width) * local_width, (y // local_height) * local_height

    def is_upper(x: int, y: int) -> bool:
        return hierarchical and (x % local_width == 0) and (y % local_height == 0)

    def local_route(hx: int, hy: int, tx: int, ty: int, reverse: bool) -> str:
        if not hierarchical:
            return _flat_route(hx, hy, tx, ty, reverse, route_yx)
        orig = origin(hx, hy)
        rem = origin(tx, ty)
        if orig != rem or is_upper(tx, ty):
            return 'HGateway' if (hx, hy) == orig else _flat_route(hx, hy, orig[0], orig[1], reverse, route_yx)
        return _flat_route(hx, hy, tx, ty, reverse, route_yx)

    def upper_route(hx: int, hy: int, tx: int, ty: int, reverse: bool) -> str:
        if (hx, hy) == (tx, ty):
            return 'HLocal'
        orig = origin(hx, hy)
        rem = origin(tx, ty)
        if orig == rem:
            return 'HGateway'
        return _flat_route(orig[0], orig[1], rem[0], rem[1], reverse, route_yx)

    hops: list[LinkDemandKey] = []
    cx, cy = sx, sy
    cur_upper = is_upper(sx, sy)
    for _ in range(1024):
        if (cx, cy) == (dx, dy) and cur_upper == is_upper(dx, dy):
            break
        if cur_upper:
            d = upper_route(cx, cy, dx, dy, False)
            if d == 'HGateway':
                nx, ny, next_upper = cx, cy, False
            else:
                nx, ny = _step(cx, cy, d, local_width, local_height)
                next_upper = True
        else:
            d = local_route(cx, cy, dx, dy, False)
            if d == 'HGateway':
                nx, ny, next_upper = cx, cy, True
            else:
                nx, ny = _step(cx, cy, d, 1, 1)
                next_upper = False
        # Incoming direction at the next hop matches `hybridRoute(here, source, True)`
        # or `hybridUpperRoute(here, source, True)` in HybridVCSetup.bsv.
        inc = upper_route(nx, ny, sx, sy, True) if next_upper else local_route(nx, ny, sx, sy, True)
        hops.append(LinkDemandKey(nx, ny, next_upper, inc, context_id))
        cx, cy, cur_upper = nx, ny, next_upper
    else:
        raise RuntimeError(f'Route {src} -> {dst} exceeded hop limit')
    return hops


def compute_per_link_ctx_demands(
    routes: Iterable[tuple[tuple[int, int], tuple[int, int], int] | tuple[tuple[int, int], tuple[int, int], int, bool]],
    *,
    hierarchical: bool = True,
    local_width: int = 9,
    local_height: int = 10,
) -> dict[LinkDemandKey, int]:
    """Aggregate per-link route counts per context across all scheduled routes."""
    counts: Counter[LinkDemandKey] = Counter()
    for entry in routes:
        if len(entry) == 4:
            src, dst, ctx, route_yx = entry
        else:
            src, dst, ctx = entry
            route_yx = False
        if not (0 <= ctx < 32):
            raise ValueError(f'context_id {ctx} out of range 0..31')
        for hop in trace_route_links(
            src, dst, ctx, route_yx=route_yx, hierarchical=hierarchical,
            local_width=local_width, local_height=local_height,
        ):
            counts[hop] += 1
    return dict(counts)


if __name__ == '__main__':
    # Self-test: cu1->cu2 (ctx=1) & cu3->cu4 (ctx=2) sharing link (1,0) HWest, plus disjoint (2,0)->(3,0).
    demands = compute_per_link_ctx_demands(
        [((0, 0), (1, 0), 1), ((0, 0), (2, 0), 2), ((2, 0), (3, 0), 2)],
        hierarchical=False,
    )
    assert demands[LinkDemandKey(1, 0, False, 'HWest', 1)] == 1
    assert demands[LinkDemandKey(1, 0, False, 'HWest', 2)] == 1
    assert LinkDemandKey(3, 0, False, 'HWest', 1) not in demands
    assert demands[LinkDemandKey(3, 0, False, 'HWest', 2)] == 1
    # Hierarchical cross-chiplet test: (1,1) -> (10,1) crosses local gateway -> upper (9,0) -> local (10,1).
    h_demands = compute_per_link_ctx_demands([((1, 1), (10, 1), 1)], hierarchical=True)
    assert any(k.upper and k.router_x == 9 and k.router_y == 0 and k.incoming == 'HWest' for k in h_demands)
    print('PASS hybrid_ctx_demand self-test')
