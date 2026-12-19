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
from pathlib import Path
import argparse
import re
from typing import Iterable


DIR_TO_CODE: dict[str, int] = {
    'HNorth': 0,
    'HSouth': 1,
    'HWest': 2,
    'HEast': 3,
    'HGateway': 4,
}
CODE_TO_DIR: dict[int, str] = {v: k for k, v in DIR_TO_CODE.items()}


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


_CONFIG_BLOCK_RE = re.compile(
    r'Reconfigurable\w+_Config\s+config_\d+\s*=\s*Reconfigurable\w+_Config\s*\{(.*?)\n\s*\};',
    re.DOTALL,
)
_PLACEMENT_RE = re.compile(
    r'placement:\s*tagged\s+Valid\s+Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}'
)
_TARGETS_LINE_RE = re.compile(r'targets:\s*([^\n]+)')
_LOC_RE = re.compile(
    r'location:\s*Location\{\s*x:\s*fromInteger\((\d+)\),\s*y:\s*fromInteger\((\d+)\)\s*\}'
)
_ROUTE_YX_RE = re.compile(r'route_yx:\s*(True|False)')
_CTX_ID_RE = re.compile(r'context_id:\s*(\d+)')


def _iter_target_loc_bodies(text: str) -> Iterable[str]:
    """Yield brace-balanced bodies of every `TargetLoc{...}` in `text`."""
    marker = 'TargetLoc{'
    pos = 0
    while True:
        idx = text.find(marker, pos)
        if idx < 0:
            break
        start = idx + len(marker)
        depth = 1
        i = start
        while i < len(text) and depth > 0:
            ch = text[i]
            if ch == '{':
                depth += 1
            elif ch == '}':
                depth -= 1
            i += 1
        if depth == 0:
            yield text[start : i - 1]
        pos = i


def parse_packed_configs_routes(
    packed_bsv_text: str,
) -> list[tuple[tuple[int, int], tuple[int, int], int, bool]]:
    """Extract (src, dst, context_id, route_yx) routes from PackedConfigs.bsv."""
    routes: list[tuple[tuple[int, int], tuple[int, int], int, bool]] = []
    for match in _CONFIG_BLOCK_RE.finditer(packed_bsv_text):
        body = match.group(1)
        p_match = _PLACEMENT_RE.search(body)
        if not p_match:
            continue
        src = (int(p_match.group(1)), int(p_match.group(2)))
        t_line = _TARGETS_LINE_RE.search(body)
        if not t_line:
            continue
        for t_body in _iter_target_loc_bodies(t_line.group(1)):
            loc_match = _LOC_RE.search(t_body)
            if not loc_match:
                continue
            dst = (int(loc_match.group(1)), int(loc_match.group(2)))
            yx_match = _ROUTE_YX_RE.search(t_body)
            route_yx = bool(yx_match and yx_match.group(1) == 'True')
            ctx_match = _CTX_ID_RE.search(t_body)
            ctx_id = int(ctx_match.group(1)) if ctx_match else 0
            routes.append((src, dst, ctx_id, route_yx))
    return routes


def encode_demand_word(key: LinkDemandKey, count: int) -> int:
    """Pack a per-link context demand entry into a 32-bit hex word.

    Layout (matches ModernHeteroSystem.bsv):
      [31:24] router_x (UInt#(8))
      [23:16] router_y (UInt#(8))
      [15]    upper (1 = upper/COMM router, 0 = local router)
      [14:12] incoming dir (0=HNorth, 1=HSouth, 2=HWest, 3=HEast, 4=HGateway)
      [11:7]  context_id (UInt#(5), 0..31)
      [6:1]   count (UInt#(6), saturating 0..63)
      [0]     reserved (0)
    """
    if not (0 <= key.router_x < 256 and 0 <= key.router_y < 256):
        raise ValueError(f'router coordinate out of 8-bit range: ({key.router_x}, {key.router_y})')
    if key.incoming not in DIR_TO_CODE:
        raise ValueError(f'unknown incoming direction {key.incoming!r}')
    if not (0 <= key.context_id < 32):
        raise ValueError(f'context_id {key.context_id} out of range 0..31')
    cnt = min(max(int(count), 0), 63)
    return (
        ((key.router_x & 0xFF) << 24)
        | ((key.router_y & 0xFF) << 16)
        | ((1 if key.upper else 0) << 15)
        | ((DIR_TO_CODE[key.incoming] & 0x7) << 12)
        | ((key.context_id & 0x1F) << 7)
        | ((cnt & 0x3F) << 1)
    )


def decode_demand_word(word: int) -> tuple[LinkDemandKey, int]:
    """Decode a 32-bit hex word back into (LinkDemandKey, count)."""
    rx = (word >> 24) & 0xFF
    ry = (word >> 16) & 0xFF
    upper = bool((word >> 15) & 0x1)
    dcode = (word >> 12) & 0x7
    ctx = (word >> 7) & 0x1F
    cnt = (word >> 1) & 0x3F
    return LinkDemandKey(rx, ry, upper, CODE_TO_DIR[dcode], ctx), cnt


def format_ctx_demand_hex(demands: dict[LinkDemandKey, int]) -> str:
    """Format per-link context demands as deterministic 8-hex-digit lines."""
    items = [
        (key, cnt)
        for key, cnt in demands.items()
        if cnt > 0
    ]
    items.sort(
        key=lambda kv: (
            int(kv[0].upper),
            kv[0].router_y,
            kv[0].router_x,
            DIR_TO_CODE[kv[0].incoming],
            kv[0].context_id,
        )
    )
    return ''.join(f'{encode_demand_word(k, cnt):08x}\n' for k, cnt in items)


def emit_ctx_demand_hex_from_packed_configs(
    packed_bsv_path: Path,
    output_path: Path,
    *,
    hierarchical: bool = True,
    local_width: int = 9,
    local_height: int = 10,
) -> int:
    """Parse PackedConfigs.bsv, compute per-link demands, and write output_path.

    Returns the number of non-zero demand entries written.
    """
    routes = parse_packed_configs_routes(Path(packed_bsv_path).read_text())
    demands = compute_per_link_ctx_demands(
        routes,
        hierarchical=hierarchical,
        local_width=local_width,
        local_height=local_height,
    )
    text = format_ctx_demand_hex(demands)
    Path(output_path).write_text(text)
    return sum(1 for line in text.splitlines() if line.strip())


def _run_self_test() -> None:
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
    # Round-trip hex encode/decode test.
    hex_text = format_ctx_demand_hex(h_demands)
    decoded = dict(decode_demand_word(int(line, 16)) for line in hex_text.splitlines() if line.strip())
    assert decoded == h_demands
    # PackedConfigs.bsv parser test (including route_yx and context_id, plus legacy omission).
    sample_bsv = """
ReconfigurableCU_Config config_0 = ReconfigurableCU_Config {
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(2), y: fromInteger(0) }, route_yx: True, context_id: 3 }, Cons(tagged Invalid, Nil)), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(0), y: fromInteger(0) },
    order_index: 1
 };
ReconfigurableCU_Config config_1 = ReconfigurableCU_Config {
    targets: vecFromListPad(Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:1, compute_type:ComputeType_PMU }, pid: 0 }, location: Location{ x: fromInteger(3), y: fromInteger(0) } }, Nil), tagged Invalid),
    ready: True,
    placement: tagged Valid Location{ x: fromInteger(2), y: fromInteger(0) },
    order_index: 0
 };
"""
    parsed = parse_packed_configs_routes(sample_bsv)
    assert parsed == [((0, 0), (2, 0), 3, True), ((2, 0), (3, 0), 0, False)]
    print('PASS hybrid_ctx_demand self-test')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description='Emit HybridVC per-link context demand sidecar hex.')
    parser.add_argument('--packed-configs', type=Path, help='Path to PackedConfigs.bsv')
    parser.add_argument('--output', type=Path, help='Output hybrid_ctx_demand.hex path')
    parser.add_argument('--flat', action='store_true', help='Use flat (non-hierarchical) routing')
    parser.add_argument('--local-width', type=int, default=9)
    parser.add_argument('--local-height', type=int, default=10)
    args = parser.parse_args()
    if args.packed_configs is None:
        _run_self_test()
    else:
        out = args.output or (args.packed_configs.parent / 'hybrid_ctx_demand.hex')
        n = emit_ctx_demand_hex_from_packed_configs(
            args.packed_configs,
            out,
            hierarchical=not args.flat,
            local_width=args.local_width,
            local_height=args.local_height,
        )
        print(f'Wrote {n} per-link context demand entries to {out}')
