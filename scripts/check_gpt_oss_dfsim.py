#!/usr/bin/env python3
"""Check a GPT-OSS dfsim run's termination and sink counts, not numeric results.

Run after exporting programs.gpt_oss_layer and running pnr --dfsim-only with
HWSIM_DF_TRACE=jsonl, HWSIM_DF_TRACE_FILE and HWSIM_DF_GRAPH_JSON. The graph and
trace must be fresh files from the same run: the simulator appends trace events.
"""
import argparse
from collections import Counter
import json
import math
from pathlib import Path
import re


def check(graph_path, trace_path, log_path, manifest_path):
    graph = json.loads(graph_path.read_text())
    manifest = json.loads(manifest_path.read_text())
    log = log_path.read_text()
    completed = re.search(r'DF sim: elapsed cycles = Some\((\d+)\)', log)
    if not completed or 'panicked at' in log or 'deadline (' in log:
        raise ValueError('dfsim did not report successful completion')
    if any(n['operator'] == 'SyntheticInputBurst' for n in graph['nodes']):
        raise ValueError('graph contains synthetic orphan inputs')
    tiles, ends = Counter(), Counter()
    for line in trace_path.open():
        event = json.loads(line)
        if event.get('dir') == 'error':
            raise ValueError(f'dfsim error: {event}')
        if event.get('dir') != 'send':
            continue
        channel, kind = event['ch'], event['msg']['kind']
        if ends[channel]:
            raise ValueError(f'channel {channel} sent data after End')
        if kind == 'End':
            ends[channel] += 1
        elif kind == 'Tile':
            tiles[channel] += 1
    channels = {e['dam_ch'] for e in graph['edges']}
    if set(ends) != channels or any(n != 1 for n in ends.values()):
        raise ValueError('not every graph channel emitted exactly one End')
    stores = {s['node_id']: s for s in manifest['streams']
              if s['category'] in ('activation_write', 'kv_write', 'debug_write')}
    writers = [n for n in graph['nodes'] if n['operator'] == 'AddressWriter']
    if {n['file_path_id'] for n in writers} != set(stores):
        raise ValueError('lowered writers do not match STeP manifest stores')
    sinks = []
    for node in writers:
        channel, = node['in_channels']
        expected = math.prod(max(1, int(d)) for d in node['tensor_shape_tiled'])
        if tiles[channel] != expected:
            raise ValueError(f'writer {node["file_path_id"]}: {tiles[channel]} tiles, expected {expected}')
        sinks.append(dict(name=stores[node['file_path_id']]['name'],
                          tiles=tiles[channel], expected_tiles=expected, end_count=ends[channel]))
    return dict(passed=True, scope='streaming completion; not numerical or machine timing validation',
                full_model_dimensions=manifest['full_model_dimensions'], batch_size=1,
                context=manifest['context'], layer_index=manifest['layer_index'],
                config=manifest['config'],
                expert_kernel={k:v for k,v in manifest.get('expert_kernel', {}).items() if k != 'node_roles'},
                simulator_cycles=int(completed[1]),
                nodes=len(graph['nodes']), channels=len(channels),
                every_channel_ended_once=True, synthetic_orphan_inputs=0, sinks=sinks)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--graph', type=Path, required=True)
    parser.add_argument('--trace', type=Path, required=True)
    parser.add_argument('--log', type=Path, required=True)
    parser.add_argument('--manifest', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    result = check(args.graph, args.trace, args.log, args.manifest)
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(f'PASS: {result["nodes"]} nodes, {result["channels"]} channels, {len(result["sinks"])} sinks; all complete')


if __name__ == '__main__':
    main()
