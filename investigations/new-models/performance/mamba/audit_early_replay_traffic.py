"""Compare exact DFSIM service counts, retaining only output ancestry for production.

Usage: python3 audit_early_replay_traffic.py BASELINE_TRACE EARLY2_TRACE --output report.json
Each trace directory contains df-graph.json and channel-counts.json. No simulator
is launched. This Mamba fixture has one 48-tile final output; ambiguity is fatal.
"""
import argparse
import json
from pathlib import Path


def audit(directory):
    graph = json.loads((directory / 'df-graph.json').read_text())
    trace = json.loads((directory / 'channel-counts.json').read_text())
    assert trace['exit_code'] == 0 and not trace['errors'], 'Incomplete/error trace'
    nodes, counts = graph['nodes'], trace['counts']
    owners = {}
    for i, node in enumerate(nodes):
        for channel in node.get('out_channels', []):
            assert channel not in owners, 'Ambiguous producer'
            owners[channel] = i
    assert all(ch in owners for n in nodes for ch in n.get('in_channels', [])), 'Missing producer in trace graph'
    def tiles(channels):
        return sum(counts[str(ch)].get('Tile', 0) for ch in channels)
    outputs = [i for i, n in enumerate(nodes)
               if n['operator'] == 'AddressWriter' and tiles(n['in_channels']) == 48]
    assert len(outputs) == 1, 'Expected unique 48-tile final output'
    seen, pending = set(), outputs[:]
    while pending:
        i = pending.pop()
        if i in seen:
            continue
        seen.add(i)
        pending.extend(owners[ch] for ch in nodes[i].get('in_channels', []))
    def totals(indices):
        return dict(
            read_tiles=sum(tiles(nodes[i].get('out_channels', [])) for i in indices
                           if nodes[i]['operator'] == 'AddressReader'),
            gemm_tiles=sum(tiles(nodes[i].get('out_channels', [])) for i in indices
                           if 'MatmulT' in nodes[i].get('map_ops', [])),
            write_tiles=sum(tiles(nodes[i].get('in_channels', [])) for i in indices
                            if nodes[i]['operator'] == 'AddressWriter'))
    return dict(graph_sha256=trace['pb_sha256'],
                compiler_sha256=trace['binary_sha256'],
                production_output_file_id=nodes[outputs[0]]['file_path_id'],
                production=totals(seen), with_diagnostics=totals(range(len(nodes))))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('baseline', type=Path)
    parser.add_argument('early2', type=Path)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    result = dict(baseline=audit(args.baseline), early2=audit(args.early2))
    text = json.dumps(result, indent=2) + '\n'
    if args.output:
        args.output.write_text(text)
    else:
        print(text, end='')
