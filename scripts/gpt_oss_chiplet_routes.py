"""Extract physical TP reduction routes from the placed full-layer artifacts."""
import argparse
from collections import Counter
import json
import math
import re
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ROOT / 'step_tl/src'), str(ROOT / 'step_tl/src/proto')]
from proto import graph_pb2


def extract(out_dir):
    hwsim = out_dir / 'hwsim'
    manifest = json.loads((out_dir / 'step/gpt_oss_layer_manifest.json').read_text())
    graph = graph_pb2.ProgramGraph()
    graph.ParseFromString((out_dir / 'step/gpt_oss_layer.pb').read_bytes())
    operators = {op.id: op for op in graph.operators}
    roles = manifest['expert_kernel']['node_roles']
    packing = json.loads((hwsim / 'packing-details.json').read_text())
    node_group = {n['id']: group['group'] for group in packing for n in group['nodes']}
    packed_nodes = {n['id']: n for group in packing for n in group['nodes']}
    producers = {}
    for group in packing:
        for node in group['nodes']:
            for field in re.findall(r'outputs?: (ChannelID \{ id: \d+ \}|\[[^\]]*\])', node['operator']):
                for channel in re.findall(r'ChannelID \{ id: (\d+) \}', field):
                    producers[int(channel)] = group['group']
    phases = []
    ranks = {}
    for filename in json.loads((hwsim / 'placement_phases.json').read_text()):
        placement = json.loads((hwsim / filename).read_text())
        groups = placement['final']['groups']
        tile_types = {(t['row'], t['col']): {'PM': 'PMU', 'MM': 'MMU'}.get(t['type'], t['type'])
                      for t in placement['tiles']}
        topology = placement['chiplets']
        for group in groups:
            owner = group['owner']
            if owner is not None:
                assert owner['domain'] == manifest['expert_kernel']['chiplet_domain']
                chip = [group['col'] // topology['local_width'], group['row'] // topology['local_height']]
                old = ranks.setdefault(owner['shard'], chip)
                assert old == chip, ('owner split across chiplets', owner, old, chip)
        phases.append({
            'name': 'Attention + router + KV update' if not any(g['owner'] for g in groups) else 'Expert waves + mixture + residual',
            'source': filename,
            'groups': [[g['global_id'], g['col'], g['row'], tile_types[g['row'], g['col']],
                        None if g['owner'] is None else g['owner']['shard']] for g in groups],
            'counts': dict(Counter(tile_types[g['row'], g['col']] for g in groups)),
            'connections': placement['connections'],
            'local_to_global': {g['id']: g['global_id'] for g in groups},
        })
    assert len(ranks) == manifest['expert_kernel']['rank_count']
    assert len(set(map(tuple, ranks.values()))) == len(ranks)
    experts = phases[-1]
    placed = {g[0]: g for g in experts['groups']}
    connections = {(experts['local_to_global'][e['src']], experts['local_to_global'][e['dst']])
                   for e in experts['connections']}
    reductions = []
    levels = {}
    for role in sorted(roles.values(), key=lambda r: r['node_id']):
        if role['role'] != 'tp_reduce':
            continue
        op = operators[role['node_id']]
        left, right = op.binarymap.input_id1, op.binarymap.input_id2
        level = 1 + max(levels.get(left, 0), levels.get(right, 0))
        levels[op.id] = level
        # Downtiling can move the down-projection output accumulator into
        # another packed group. Follow the actual second input channel.
        inputs = re.search(r'inputs: \[([^\]]*)\]', packed_nodes[op.id]['operator']).group(1)
        channel = int(re.findall(r'ChannelID \{ id: (\d+) \}', inputs)[1])
        src_group, dst_group = producers[channel], node_group[op.id]
        assert (src_group, dst_group) in connections, ('missing placed connection', right, op.id)
        src, dst = placed[src_group], placed[dst_group]
        source_rank = roles[str(right)]['rank']
        target_rank = role['rank']
        assert src[4] == source_rank and dst[4] == target_rank
        a, b = ranks[source_rank], ranks[target_rank]
        assert a != b
        reductions.append({'node': op.id, 'level': level, 'from': source_rank, 'to': target_rank,
                           'source_group': src_group, 'target_group': dst_group,
                           'path': [[src[1], src[2]], [dst[1], src[2]], [dst[1], dst[2]]],
                           'chiplet_hops': abs(a[0]-b[0]) + abs(a[1]-b[1]),
                           'router_hops': abs(src[1]-dst[1]) + abs(src[2]-dst[2])})
    tp = manifest['expert_kernel']['tensor_parallel']
    ep = manifest['expert_kernel']['expert_parallel']
    assert len(reductions) == ep * (tp - 1)
    assert max(levels.values()) == math.ceil(math.log2(tp))
    for phase in phases:
        del phase['connections'], phase['local_to_global']
    return {'grid_x': topology['grid_x'], 'grid_y': topology['grid_y'],
            'local_width': topology['local_width'], 'local_height': topology['local_height'],
            'cols': placement['cols'], 'rows': placement['rows'], 'ranks': ranks,
            'phases': phases, 'reductions': reductions,
            'tensor_parallel': tp, 'expert_parallel': ep, 'waves': manifest['expert_kernel']['waves'],
            'routing': 'X then Y, programmed data routes; not a timed packet trace',
            'validation': {'ownership': 'all ranks colocated; distinct chiplets',
                           'edges': 'all reduction edges exist in final placement graph'},
            'total_chiplet_hops_per_wave': sum(e['chiplet_hops'] for e in reductions)}


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out-dir', type=Path, required=True)
    args = parser.parse_args()
    data = extract(args.out_dir)
    target = args.out_dir / 'hwsim/chiplet-routes.json'
    target.write_text(json.dumps(data, separators=(',', ':')) + '\n')
    print(f'{len(data["ranks"])} distinct rank placements; {len(data["reductions"])} verified reduction edges; '
          f'{data["total_chiplet_hops_per_wave"]} chiplet-boundary crossings per wave')
    print(target)
