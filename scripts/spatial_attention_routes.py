"""Verify spatial attention ownership and forwarding against placed artifacts.

Logical reduction payloads count each (m,l,O) once. Physical packet traffic is
not inferred from these counts. Display paths are Manhattan endpoint paths,
not observed runtime routes (the network can take a fallback).
"""
from __future__ import annotations
import argparse
import hashlib
import json
from pathlib import Path
import re

OWNER = re.compile(r"chiplet_placement: Some\(ChipletPlacement \{ domain: (\d+), shard: (\d+)")
CHANNEL = re.compile(r"ChannelID \{ id: (\d+) \}")


def extract(schedule, directory, streams=None):
    domain=schedule['chiplet_domain']
    count=schedule['chiplet_count']
    sp=schedule['sequence_parallel_degree']
    packing=json.loads((directory/'packing-details.json').read_text())
    broadcasts={}; by_input={}; group_nodes={}; query_receivers={}
    for group in packing:
        group_nodes[group['group']]=[n['id'] for n in group['nodes']]
        for node in group['nodes']:
            text=node['operator']
            if text.startswith('Bufferize {'):
                owner=OWNER.search(text)
                inputs=re.search(r'data_inputs: \[(.*?)\]',text)
                if owner and inputs:
                    for channel in CHANNEL.findall(inputs[1]):
                        query_receivers[int(channel)]=dict(id=node['id'],group=group['group'],
                            owner=list(map(int,owner.groups())))
            if not text.startswith('Broadcast {'): continue
            owner=OWNER.search(text)
            input_ch=int(re.search(r'input: ChannelID \{ id: (\d+) \}',text)[1])
            outputs=list(map(int,CHANNEL.findall(re.search(r'outputs: \[(.*?)\]',text)[1])))
            broadcasts[node['id']]=dict(id=node['id'],group=group['group'],input=input_ch,
                outputs=outputs,owner=None if owner is None else list(map(int,owner.groups())),
                context=group['context'],anchor='routing_anchor: true' in text)
            assert input_ch not in by_input, 'duplicate broadcast consumer'
            by_input[input_ch]=node['id']
    phases=[]; ranks={}; sites={}; physical_edges=set()
    for filename in json.loads((directory/'placement_phases.json').read_text()):
        placement=json.loads((directory/filename).read_text())
        topo=placement['chiplets'];groups=placement['final']['groups']
        local={g['id']:g['global_id'] for g in groups}
        for group in groups:
            gid=group['global_id']
            site=dict(router=[group['col'],group['row']],
                chip=[group['col']//topo['local_width'],group['row']//topo['local_height']],
                owner=group['owner'])
            assert sites.setdefault(gid,site)==site, 'group moved across live phases'
            owner=site['owner']
            if owner is not None and owner['domain']==domain:
                rank=owner['shard']
                assert ranks.setdefault(rank,site['chip'])==site['chip'], 'attention owner split'
        edges={(local[e['src']],local[e['dst']]) for e in placement['connections']}
        physical_edges.update(edges)
        phases.append(dict(source=filename,groups=len(groups)))
    assert set(ranks)==set(range(count)), 'missing attention engines'
    assert len(set(map(tuple,ranks.values())))==count, 'two engines share a chiplet'
    trees=[]
    # Owned injection roots need not carry routing_anchor. Discover complete
    # local-attention broadcast components from their input connectivity;
    # otherwise explicit ownership would make the verifier miss valid trees.
    local_context=schedule['phase_groups']['local']
    local_outputs={ch for n in broadcasts.values() if n['context']==local_context
                   for ch in n['outputs']}
    for anchor in (n for n in broadcasts.values() if n['context']==local_context
                   and n['input'] not in local_outputs):
        visited=set();edges=[];outputs=[]
        def walk(nid):
            assert nid not in visited, 'cyclic or duplicate query forwarding'
            visited.add(nid)
            for ch in broadcasts[nid]['outputs']:
                if ch in by_input:
                    target=by_input[ch];edges.append(dict(source=nid,target=target));walk(target)
                else: outputs.append(ch)
        walk(anchor['id'])
        receivers=[dict(query_receivers[ch],channel=ch) for ch in outputs if ch in query_receivers]
        owned={tuple(r['owner']) for r in receivers} | {tuple(broadcasts[n]['owner']) for n in visited if broadcasts[n]['owner'] is not None}
        if not any(o[0]==domain for o in owned): continue
        # Arithmetic-local fanouts are not query-distribution collectives.
        if len({rank for dom,rank in owned if dom==domain})<=1 and sp>1: continue
        assert all(o[0]==domain for o in owned), 'query tree crosses ownership domains'
        partitions={rank//sp for _,rank in owned}
        assert len(partitions)==1, 'query tree crosses head partitions'
        h=next(iter(partitions))
        assert owned=={(domain,rank) for rank in range(h*sp,(h+1)*sp)}, 'incomplete query forwarding'
        assert len(outputs)==len(set(outputs)), 'duplicate query output channel'
        assert max(len(broadcasts[n]['outputs']) for n in visited)<=3, 'unbounded broadcast'
        nodes=[]
        for nid in sorted(visited):
            node=broadcasts[nid];site=sites[node['group']]
            if node['owner'] is not None: assert site['chip']==ranks[node['owner'][1]]
            nodes.append(dict(node,**site))
        for edge in edges:
            a,b=broadcasts[edge['source']],broadcasts[edge['target']]
            assert a['group']==b['group'] or (a['group'],b['group']) in physical_edges, 'missing forwarding edge'
        for receiver in receivers:
            site=sites[receiver['group']]
            assert site['chip']==ranks[receiver['owner'][1]], 'query receiver escaped owner'
            producers=[broadcasts[n]['group'] for n in visited
                       if receiver['channel'] in broadcasts[n]['outputs']]
            assert len(producers)==1, 'ambiguous query receiver source'
            assert producers[0]==receiver['group'] or (producers[0],receiver['group']) in physical_edges, 'missing terminal query forwarding edge'
        trees.append(dict(head_partition=h,root=anchor['id'],nodes=nodes,edges=edges,
            receivers=[dict(r,**sites[r['group']]) for r in receivers],outputs=len(outputs)))
    if sp>1:
        assert {t['head_partition'] for t in trees}==set(range(schedule['head_parallel_degree'])), 'missing query trees'
    # Native IDs are allocated while parsing/lowering Scans; they are NOT
    # protobuf operator IDs. Resolve actual program targets by location +
    # compute type + StreamID, including inserted phase-boundary buffers.
    source=(directory/'graph/PackedConfigs.bsv').read_text()
    blocks={int(m[1]):m[2] for m in re.finditer(
        r'Reconfigurable\w+_Config config_(\d+) = (.*?)\n \};',source,re.S)}
    keys={}; native={}
    for gid,block in blocks.items():
        sid=re.search(r'\n    id: StreamID\{ id:(\d+), compute_type: ComputeType_(\w+) \}',block)
        loc=re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\) \}',block)
        assert sid and loc, 'unsupported native configuration'
        key=(int(loc[1]),int(loc[2]),sid[2],int(sid[1]))
        assert key not in keys, 'ambiguous native configuration identity'
        keys[key]=gid
        assert sites[gid]['router']==list(key[:2]), 'program/placement mismatch'
        native[gid]=dict(sid=int(sid[1]),compute_type=sid[2],router=list(key[:2]),targets=[])
    kv_readers=[]
    if streams is not None:
        readers={}
        for gid,block in blocks.items():
            if 'direction: tagged Read' not in block:continue
            match=re.search(r'file_path_id: (\d+),',block)
            if match:readers.setdefault(int(match[1]),[]).append(gid)
        by_rank={rank:[] for rank in range(count)}
        for entry in streams:
            if entry['category']!='kv_read':continue
            gids=readers.get(entry['node_id'],[])
            assert len(gids)==1, 'KV reader missing or duplicated in native program'
            gid=gids[0];rank=entry['rank']
            assert sites[gid]['chip']==ranks[rank], 'KV reader escaped owning engine'
            by_rank[rank].append(entry['name'].rsplit('.',1)[-1])
            kv_readers.append(dict(entry,group=gid,router=sites[gid]['router'],chip=sites[gid]['chip']))
        assert all(sorted(v)==['k','v'] for v in by_rank.values()), 'not one K and one V reader per chiplet'
    adjacency={gid:[] for gid in blocks}
    target_pattern=r'TargetLoc\{ gpid: GlobalPortID\{ sid: StreamID\{ id:(\d+), compute_type:ComputeType_(\w+) \}, pid: (\d+) \}, location: Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\) \} \}'
    for gid,block in blocks.items():
        for sid,kind,port,x,y in re.findall(target_pattern,block):
            target=keys[int(x),int(y),kind,int(sid)]
            adjacency[gid].append(target)
            native[gid]['targets'].append(dict(group=target,port=int(port)))
    merge_levels=set(schedule['phase_groups']['merge_levels'])
    global_groups={g['group'] for g in packing if g['context'] in merge_levels}
    transit_groups={b['group'] for b in broadcasts.values()
                    if b['anchor'] and b['owner'] is not None and len(b['outputs'])==1}
    observed={}
    for a,site in sites.items():
        oa=site['owner']
        if oa is None or oa['domain']!=domain:continue
        queue=[(b,[a,b]) for b in adjacency[a]];seen={a}
        while queue:
            b,path=queue.pop()
            if b in seen:continue
            seen.add(b);ob=sites[b]['owner']
            if ob is not None and b not in transit_groups:
                if ob['domain']==domain and ob['shard']!=oa['shard'] and b in global_groups:
                    observed.setdefault((oa['shard'],ob['shard']),[]).append(path)
                continue
            queue.extend((c,path+[c]) for c in adjacency[b] if c not in seen)
    routes=[]
    detours=[]
    for route in schedule['global_routes']:
        a,b=route['source'],route['destination']
        assert a//sp==b//sp==route['head_partition'], 'reduction crosses head partitions'
        assert (a,b) in observed, f'missing placed reduction {a} -> {b}'
        pa,pb=ranks[a],ranks[b]
        paths=[]
        for path in observed[a,b]:
            chips=[sites[g]['chip'] for g in path]
            hops=sum(abs(x[0]-y[0])+abs(x[1]-y[1]) for x,y in zip(chips,chips[1:]))
            extra=hops-abs(pa[0]-pb[0])-abs(pa[1]-pb[1])
            paths.append(dict(groups=path,routers=[sites[g]['router'] for g in path],
                              chips=chips,chiplet_hops=hops,extra_chiplet_hops=extra))
            if extra:detours.append(dict(source=a,destination=b,groups=path,extra_chiplet_hops=extra))
        routes.append(dict(route,source_chip=pa,destination_chip=pb,
            chiplet_hops=abs(pa[0]-pb[0])+abs(pa[1]-pb[1]),physical_paths=paths))
    return dict(schedule=schedule,physical_ranks=ranks,query_trees=trees,reduction_routes=routes,
        phases=phases,native_configs=native,kv_readers=kv_readers,buffer_detours=detours,
        validation=dict(ownership=True,query_forwarding=True,reduction_edges=True,
                        reduction_buffer_locality=not detours,
                        kv_reader_ownership=True if streams is not None else None),
        routing='Verified native configuration targets and placed endpoints, including unowned phase buffers; illustrated Manhattan paths are not runtime packet routes.')


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--manifest',type=Path,required=True)
    parser.add_argument('--placement-dir',type=Path,required=True)
    parser.add_argument('--output',type=Path,required=True)
    parser.add_argument('--require-local-buffers',action='store_true')
    args=parser.parse_args()
    manifest=json.loads(args.manifest.read_text())
    schedule=manifest.get('flashdecode',manifest.get('attention',manifest))
    result=extract(schedule,args.placement_dir,manifest.get('streams',manifest.get('readers')))
    result['source_hashes']={
        'manifest_sha256':hashlib.sha256(args.manifest.read_bytes()).hexdigest(),
        'packed_source_sha256':hashlib.sha256((args.placement_dir/'graph/PackedConfigs.bsv').read_bytes()).hexdigest(),
    }
    if args.require_local_buffers:
        assert result['validation']['reduction_buffer_locality'], 'reduction detours through phase buffers'
    args.output.write_text(json.dumps(result,indent=2)+'\n')
    print(f"Verified {len(result['physical_ranks'])} engines, {len(result['query_trees'])} query trees, {len(result['reduction_routes'])} reduction routes")

if __name__=='__main__':main()
