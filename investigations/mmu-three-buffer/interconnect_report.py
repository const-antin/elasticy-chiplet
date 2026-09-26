#!/usr/bin/env python3
"""Summarize existing DAM telemetry; never interpret missing traces as zero stalls."""
import argparse
from collections import Counter, defaultdict, deque
import json
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
EVENT = re.compile(r'\[CC:\s*(\d+)\]\s+(VC Interconnect -> \w+|\w+ -> VC Interconnect)\s+\[Port\s+(\d+)\]\s+\((\d+),\s*(\d+)\) to \((\d+),\s*(\d+)\)(.*)')
OUTPUT = re.compile(r'\[IC_STATS CC:(\d+)\] OUTPUT (\d+) (\d+) (\d+) STARVED:(\d+) DELIVERED:(\d+) CONS_STALL:(\d+) CRED_STALL:(\d+)')


def read_json(path):
    return json.loads(path.read_text()) if path.exists() else {}


def rectangles(design):
    result = []
    y = 0
    for height in design.get('partition', {}).get('row_heights', []):
        x = 0
        for width in design['partition']['col_widths']:
            result.append((x, y, width, height))
            x += width
        y += height
    return result


def owner(xy, rects):
    return next((i for i, (x, y, w, h) in enumerate(rects)
                 if x <= xy[0] < x+w and y <= xy[1] < y+h), None)


def category(signature):
    if 'Tag_Tile' in signature:
        return 'tile_payload'
    if 'Tag_EndToken' in signature:
        return 'end_token'
    if signature:
        return 'other_message'
    return 'unknown'


def summarize(run_dir, design_path=None):
    report = read_json(run_dir / 'report.json')
    config = read_json(run_dir / 'runtime-config.json')
    if design_path is None:
        name = config.get('design') or report.get('design')
        candidates = list((ROOT / 'designs').glob('*.json'))
        design_path = next((p for p in candidates if read_json(p).get('name') == name), None)
    rects = rectangles(read_json(design_path)) if design_path else []
    links = config.get('links')
    seam = []
    for node in report.get('nodes', []):
        index = node['index']
        outgoing = len({link[1] for link in links if link[0] == index}) if links is not None else None
        # fabric.rs skips ready queries at cycle0; cycles1..end-1 check all connected outputs.
        checked_cycles = max(0, node.get('simulated_cycles', 0)-1)
        denominator = outgoing * checked_cycles if outgoing is not None else None
        seam.append(dict(index=index, connected_output_lanes=outgoing,
                         checked_cycles=checked_cycles, denominator_port_cycles=denominator,
                         full_port_cycles=node.get('full_port_cycles'),
                         unavailable_fraction=(node['full_port_cycles']/denominator
                                               if denominator else None),
                         sent=node.get('sent'), received=node.get('received'),
                         pending_polls=node.get('pending_polls')))
    events, latest = [], {}
    for log in sorted(run_dir.glob('chip_*.log')):
        index = int(log.stem.split('_')[1])
        with log.open(errors='replace') as stream:
            for line in stream:
                m = EVENT.search(line)
                if m:
                    cc, direction, port, sx, sy, dx, dy, tail = m.groups()
                    signature = ' '.join(tail.split('Flit:', 1)[1].split()) if 'Flit:' in tail else ''
                    events.append((int(cc), direction.startswith('VC'), (int(sx), int(sy)),
                                   (int(dx), int(dy)), signature))
                m = OUTPUT.search(line)
                if m:
                    cc, x, y, port, starved, delivered, consumer, credit = map(int, m.groups())
                    latest[index, x, y, port] = dict(node=index, local_xy=[x,y], port=port,
                        snapshot_cycle=cc, starved=starved, delivered=delivered,
                        consumer_stall=consumer, credit_stall=credit)
    pending = defaultdict(deque)
    counts = Counter()
    streams = {}
    # Same-cycle sends precede receives; repeated identical payloads pair FIFO.
    for cc, incoming, src, dst, signature in sorted(events):
        kind = category(signature)
        counts[('received_' if incoming else 'sent_') + kind] += 1
        key = (src, dst, signature)
        stream_key = (src, dst, kind)
        info = streams.setdefault(stream_key, dict(src=list(src), dst=list(dst), kind=kind,
            src_node=owner(src, rects), dst_node=owner(dst, rects), sent=0, received=0,
            matched=0, latency_sum=0, latency_max=None, latency_min=None,
            unmatched_receives=0, unmatchable_events=0))
        info['received' if incoming else 'sent'] += 1
        if not signature:
            info['unmatchable_events'] += 1
        elif not incoming:
            pending[key].append(cc)
        elif pending[key]:
            latency = cc-pending[key].popleft()
            info['matched'] += 1
            info['latency_sum'] += latency
            info['latency_max'] = max(info['latency_max'] or 0, latency)
            info['latency_min'] = min(info['latency_min'], latency) if info['latency_min'] is not None else latency
        else:
            info['unmatched_receives'] += 1
    for info in streams.values():
        info['latency_mean'] = info.pop('latency_sum')/info['matched'] if info['matched'] else None
        info['unmatched_sends'] = info['sent']-info['matched'] if info['kind'] != 'unknown' else None
        info['crosses_seam'] = (info['src_node'] != info['dst_node']
                               if info['src_node'] is not None and info['dst_node'] is not None else None)
    return dict(execution_cycles=report.get('execution_cycles'), seam=seam,
        endpoint_trace_available=bool(events), endpoint_counts=dict(counts),
        endpoint_streams=list(streams.values()), ic_output_snapshots=list(latest.values()),
        caveats=[
            'Seam unavailable fraction is all simulated cycles, including setup/quiet suffix; aggregate runtime counters cannot isolate execution.',
            'Seam counters combine payload and control/credit planes and count unavailable capacity even without offered traffic; they do not establish actual traffic stalls.',
            'pending_polls measures runtime scheduling probes, not hardware stall cycles.',
            'Endpoint categories classify message bodies, not physical transport lanes. Other messages can contain refs/control; boundary bytes cannot be recovered from totals.',
            'Endpoint latency is injection-to-consumer-delivery, includes consumer backpressure, and cannot isolate router transit.',
            'FIFO matching assumes full single-line flit prints, complete ordered traces, and unchanged signatures; source/destination port numbers intentionally are not equated.',
            'IC snapshots are cumulative at their own printed cycle, may stop before completion, and are unavailable unless enabled; consumer and credit stalls have different causes.',
            'Unmatched events or absent telemetry are not proof of dropped traffic, zero congestion, or deadlock.' ])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('run_dir', type=Path)
    parser.add_argument('--design', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    result = json.dumps(summarize(args.run_dir, args.design), indent=2) + '\n'
    if args.output:
        args.output.write_text(result)
    else:
        print(result, end='')


if __name__ == '__main__':
    main()
