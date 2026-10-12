"""Export receiver-owned TP forwarding and verified placement endpoints.

Illustrated paths are shortest X-then-Y paths, not observed hardware packets.
"""
from __future__ import annotations
import argparse
import json
import re
from pathlib import Path


def extract(out: Path):
    base = out / 'hwsim'
    packing = json.loads((base / 'packing-details.json').read_text())
    broadcasts, input_to_node, node_group = {}, {}, {}
    for group in packing:
        for node in group['nodes']:
            node_group[node['id']] = group['group']
            text = node['operator']
            if not text.startswith('Broadcast {'):
                continue
            owner = re.search(r'chiplet_placement: Some\(ChipletPlacement \{ domain: (\d+), shard: (\d+)', text)
            input_ch = int(re.search(r'input: ChannelID \{ id: (\d+) \}', text)[1])
            outputs = [int(x) for x in re.findall(r'ChannelID \{ id: (\d+) \}', re.search(r'outputs: \[(.*?)\]', text)[1])]
            broadcasts[node['id']] = dict(id=node['id'], group=group['group'], input=input_ch, outputs=outputs,
                                         owner=None if owner is None else [int(owner[1]), int(owner[2])],
                                         anchor='routing_anchor: true' in text)
            assert input_ch not in input_to_node
            input_to_node[input_ch] = node['id']
    anchors = [n for n in broadcasts.values() if n['anchor']]
    assert len(anchors) == 1, f'expected one expert input tree, got {len(anchors)}'
    root = anchors[0]['id']
    visited, edges, outputs = set(), [], []
    def walk(nid):
        assert nid not in visited, 'forwarding tree contains a cycle or duplicate delivery'
        visited.add(nid)
        for channel in broadcasts[nid]['outputs']:
            if channel in input_to_node:
                child = input_to_node[channel]
                edges.append(dict(source=nid, target=child))
                walk(child)
            else:
                outputs.append(channel)
    walk(root)
    assert len(outputs) == len(set(outputs)) == 128
    assert len(edges) == len(visited) - 1
    assert max(len(broadcasts[n]['outputs']) for n in visited) <= 3
    owned = {tuple(broadcasts[n]['owner']) for n in visited if broadcasts[n]['owner'] is not None}
    assert owned == {(0, rank) for rank in range(64)}
    data = dict(root=root, nodes=[broadcasts[n] for n in sorted(visited)], edges=edges,
                output_count=len(outputs), views={},
                routing='Placement endpoints verified; drawn paths use X then Y. Hardware may choose fallback routes.',
                hardware_completion_proven=False)
    for name in json.loads((base / 'placement_phases.json').read_text()):
        placement = json.loads((base / name).read_text())
        gids = {g['global_id'] for g in placement['final']['groups']}
        if not {broadcasts[n]['group'] for n in visited} <= gids:
            continue
        local_to_global = {g['id']: g['global_id'] for g in placement['final']['groups']}
        connections = {(local_to_global[e['src']], local_to_global[e['dst']]) for e in placement['connections']}
        topo = placement['chiplets']
        data.update(grid_x=topo['grid_x'], grid_y=topo['grid_y'],
                    local_width=topo['local_width'], local_height=topo['local_height'], phase=name)
        for view in ('initial','final'):
            groups = {g['global_id']: g for g in placement[view]['groups']}
            ranks, positions = {}, {}
            for g in groups.values():
                if g['owner'] is not None:
                    assert g['owner']['domain'] == 0
                    rank = g['owner']['shard']
                    chip = [g['col']//topo['local_width'], g['row']//topo['local_height']]
                    assert ranks.setdefault(rank,chip) == chip, 'split owner'
            assert len(ranks) == len({tuple(p) for p in ranks.values()}) == 64
            for n in visited:
                g=groups[broadcasts[n]['group']]
                positions[n]=dict(router=[g['col'],g['row']],chip=[g['col']//topo['local_width'],g['row']//topo['local_height']])
                owner = broadcasts[n]['owner']
                if owner is not None:
                    assert positions[n]['chip'] == ranks[owner[1]], 'relay escaped receiving chiplet'
            receiver_hops=0
            for edge in edges:
                a,b=edge['source'],edge['target']
                ga,gb=broadcasts[a]['group'],broadcasts[b]['group']
                assert ga == gb or (ga,gb) in connections, 'missing physical forwarding edge'
                oa,ob=broadcasts[a]['owner'],broadcasts[b]['owner']
                if oa is not None and ob is not None and oa != ob:
                    pa,pb=positions[a]['chip'],positions[b]['chip']
                    receiver_hops += abs(pa[0]-pb[0])+abs(pa[1]-pb[1])
            data['views'][view]=dict(ranks=ranks,nodes=positions,receiver_hops=receiver_hops)
        break
    assert set(data['views']) == {'initial','final'}, 'forwarding tree spans an unexpected phase boundary'
    return data


if __name__ == '__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out-dir',type=Path,required=True)
    args=parser.parse_args()
    data=extract(args.out_dir)
    path=args.out_dir/'hwsim/tp-broadcast-routes.json'
    path.write_text(json.dumps(data,indent=2)+'\n')
    print(json.dumps(dict(path=str(path),nodes=len(data['nodes']),edges=len(data['edges']),
                         outputs=data['output_count'],views={k:v['receiver_hops'] for k,v in data['views'].items()})))
