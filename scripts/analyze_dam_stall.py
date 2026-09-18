#!/usr/bin/env python3
"""Locate where a DAM run stopped making progress.

Reads the per-node chip logs' [CC:] interconnect traces and reports, for the
tail of the run: which units were still moving, which unit->unit streams have
sends with no matching delivery, and which node seams the stuck streams cross.
A wedge shows up as a stream whose last event is a send that never lands.
"""
import re
import sys
from collections import defaultdict
from pathlib import Path

LINE = re.compile(
    r"\[CC: *(\d+)\] (?:VC Interconnect -> (?P<into>\w+)|(?P<outof>\w+) -> VC Interconnect)"
    r" \[Port +(\d+)\] \((\d+), *(\d+)\) to \((\d+), *(\d+)\)")


def load(run_dir: Path):
    events = []
    for log in sorted(run_dir.glob('chip_*.log')):
        node = int(log.stem.split('_')[1])
        for line in log.open(errors='replace'):
            m = LINE.match(line)
            if m:
                cc, port = int(m.group(1)), int(m.group(4))
                src = (int(m.group(5)), int(m.group(6)))
                dst = (int(m.group(7)), int(m.group(8)))
                events.append((cc, node, 'in' if m.group('into') else 'out', port, src, dst))
    events.sort()
    return events


def owner(design, xy):
    for n in design.nodes():
        if n.x0 <= xy[0] < n.x0 + n.width and n.y0 <= xy[1] < n.y0 + n.height:
            return (n.cx, n.cy)
    return None


def main():
    run_dir = Path(sys.argv[1])
    events = load(run_dir)
    if not events:
        print('no [CC:] interconnect traces found (is DEBUG_INTERCONNECT on?)')
        return
    last = events[-1][0]
    print(f'{len(events)} traced transfers; last at cycle {last}')

    # Per stream (src->dst): count sends vs deliveries, and the last event cycle.
    sent, recv, final = defaultdict(int), defaultdict(int), {}
    for cc, node, kind, port, src, dst in events:
        key = (src, dst)
        (sent if kind == 'out' else recv)[key] += 1
        final[key] = (cc, kind)
    stuck = {k: (sent[k] - recv[k], final[k]) for k in set(sent) | set(recv)
             if sent[k] > recv[k]}
    print(f'\nstreams with undelivered sends: {len(stuck)}')

    design = None
    try:
        sys.path.insert(0, '/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy/designs')
        from design import Design
        import json
        cfg = json.loads((run_dir / 'runtime-config.json').read_text())
        name = cfg.get('design')
        for cand in Path('/Users/nathansobotka/Desktop/Stanford/Kunle/elasticy/designs').rglob('*.json'):
            d = Design.load(cand)
            if d.name == name:
                design = d
                break
    except Exception as exc:                       # diagnostics must not crash
        print(f'  (design lookup unavailable: {exc})')

    ranked = sorted(stuck.items(), key=lambda kv: -kv[1][1][0])[:15]
    for (src, dst), (gap, (cc, kind)) in ranked:
        seam = ''
        if design:
            a, b = owner(design, src), owner(design, dst)
            seam = f'  node{a} -> node{b}{"  CROSSES SEAM" if a != b else ""}'
        print(f'  {src} -> {dst}: {gap} undelivered, last {kind} at cc={cc}{seam}')

    # Which units were last to do anything at all.
    print('\nlast activity per node:')
    per_node = defaultdict(int)
    for cc, node, *_ in events:
        per_node[node] = max(per_node[node], cc)
    for node in sorted(per_node):
        print(f'  chip_{node}: cc={per_node[node]}')


if __name__ == '__main__':
    main()


def wait_graph(run_dir: Path):
    """A stuck stream A->B means B is not draining, i.e. B is blocked.

    If the blocked-on relation contains a cycle, the wedge is a dependency
    cycle among units. If instead every chain ends at a unit that is idle and
    blocked on nothing, the flits or their credits are being lost in transit.
    """
    events = load(run_dir)
    sent, recv = defaultdict(int), defaultdict(int)
    for cc, node, kind, port, src, dst in events:
        (sent if kind == 'out' else recv)[(src, dst)] += 1
    stuck = [k for k in set(sent) | set(recv) if sent[k] > recv[k]]
    blocked = {dst for _, dst in stuck}
    edges = defaultdict(set)
    for src, dst in stuck:
        edges[dst].add(src)          # dst is blocked; it holds up src
    # Any cycle in "dst blocked -> its own sends blocked" is a deadlock ring.
    cycles, seen = [], set()
    def walk(node, path, onpath):
        for nxt in edges.get(node, ()):
            if nxt in onpath:
                ring = path[path.index(nxt):] + [nxt]
                key = tuple(sorted(set(ring)))
                if key not in seen:
                    seen.add(key)
                    cycles.append(ring)
            elif nxt not in path and len(path) < 12:
                walk(nxt, path + [nxt], onpath | {nxt})
    for start in list(edges):
        walk(start, [start], {start})
    print(f'\nunits blocked (not draining): {len(blocked)}')
    print(f'dependency cycles found: {len(cycles)}')
    for ring in cycles[:5]:
        print('  ' + ' -> '.join(str(u) for u in ring))
    if not cycles:
        sinks = [u for u in blocked if u not in edges or not edges[u]]
        print(f'  no cycle; {len(sinks)} blocked unit(s) wait on nothing: {sinks[:8]}')


if __name__ == '__main__' and len(sys.argv) > 2 and sys.argv[2] == '--cycles':
    wait_graph(Path(sys.argv[1]))
