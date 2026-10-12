"""Incremental native delivery audit for a placed spatial-attention run.

Cycles are observed input-data activity envelopes, not isolated phase latency.
Delivery counts include on-chip transport and cannot be read as HBM traffic.
"""
from __future__ import annotations
import argparse
from collections import Counter
import json
from itertools import permutations
from pathlib import Path
import re

DELIVERY=re.compile(r'\[CC:\s*(\d+)\].*?\[Port (\d+)\].*?to \((\d+), (\d+)\):')
STREAM=re.compile(r'StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+)')
WRITER=re.compile(r'file_path_id:(\d+)')


def communication_activity(routes, ports):
    """Count delivered native data tiles on verified directed input ports.

    Counts include physical tile padding and repeated broadcast deliveries.
    They exclude headers, credits, fallback hops, and external memory reads.
    """
    configs=routes['native_configs']
    origins={}
    for gid,config in configs.items():
        for target in config['targets']:
            origins.setdefault(f"{target['group']}:{target['port']}",set()).add(int(gid))
    def targets(source,destination):
        matches=[f"{destination}:{t['port']}" for t in configs[str(source)]['targets']
                 if t['group']==destination]
        if not matches:raise ValueError('missing native communication target')
        if any(origins[k]!={source} for k in matches):
            raise ValueError('communication input has multiple possible producers')
        return matches
    def summarize(keys):
        rows=[ports[k] for k in sorted(set(keys)) if k in ports]
        active=[r for r in rows if r['data']]
        result=dict(data_tile_deliveries=sum(r['data'] for r in rows),
                    end_deliveries=sum(r['ends'] for r in rows),
                    observed_input_ports=len(rows),expected_input_ports=len(set(keys)))
        if active:
            result.update(first_cycle=min(r['first'] for r in active),
                          last_cycle=max(r['last'] for r in active))
            result['activity_span_cycles']=result['last_cycle']-result['first_cycle']+1
        return result
    merge=[];all_merge=[]
    for route in routes['reduction_routes']:
        keys=[]
        for path in route['physical_paths']:
            keys+=targets(*path['groups'][-2:])
        all_merge+=keys
        merge.append(dict(source=route['source'],destination=route['destination'],
                          level=route['merge_level'],
                          input_ports=[dict(key=k,**ports.get(k,dict(data=0,ends=0,other=0)))
                                       for k in sorted(set(keys))],**summarize(keys)))
    queries=[];all_queries=[]
    for tree in routes['query_trees']:
        nodes={n['id']:n for n in tree['nodes']}
        for edge in tree['edges']:
            a,b=nodes[edge['source']],nodes[edge['target']]
            keys=targets(a['group'],b['group']);all_queries+=keys
            queries.append(dict(source_rank=None if a['owner'] is None else a['owner']['shard'],
                                destination_rank=b['owner']['shard'],**summarize(keys)))
    return dict(scope='Delivered native tiles on verified communication input ports; includes tile padding and repeated copies, excludes packet headers, fallback hops, and HBM reads',
                global_merge=summarize(all_merge),query_distribution=summarize(all_queries),
                reduction_edges=merge,query_edges=queries)



def attention_prefix_errors(schedule, communication):
    """Reject impossible prefixes without requiring unfinished streams to end.

    Full GPT-OSS lowering uses four native tiles per 64-element head and four
    input streams per merge edge: m twice, l once, and O. Port order is not
    semantic, so match observed prefixes against the possible stream lengths.
    This is an early failure check, not proof of completion or numerical values.
    """
    engines={e['rank']:e for e in schedule['engines']}
    errors=[]
    for edge in communication['query_edges']:
        rank=edge['destination_rank'];engine=engines[rank]
        expected=4*(engine['query_head_range'][1]-engine['query_head_range'][0])
        count,ends=edge['data_tile_deliveries'],edge['end_deliveries']
        if count>expected or ends>1 or (ends==1 and count!=expected):
            errors.append(f'query rank {rank}: {count} tiles, {ends} Ends; expected {expected} tiles and one End')
    for edge in communication['reduction_edges']:
        engine=engines[edge['source']]
        heads=engine['query_head_range'][1]-engine['query_head_range'][0]
        ports=edge['input_ports'];expected=(heads,heads,heads,heads*4)
        # Completed ports must match exactly; open ones may still receive data.
        possible=(len(ports)==4 and len({p['key'] for p in ports})==4 and
            any(all(p['other']==0 and p['ends'] in (0,1) and
                    (p['data']==limit if p['ends'] else 0<=p['data']<=limit)
                    for p,limit in zip(ports,limits))
                for limits in set(permutations(expected))))
        if not possible:
            observed=[(p['data'],p['ends']) for p in ports]
            errors.append(f"reduction {edge['source']} -> {edge['destination']} level {edge['level']}: impossible partial-state prefix {observed}; expected lengths {expected}")
    return errors


def observe(out,run):
    base=out/'hwsim'
    routes=json.loads((base/'spatial-attention-routes.json').read_text())
    schedule=routes['schedule'];configs=routes['native_configs']
    groups={}
    for filename in json.loads((base/'placement_phases.json').read_text()):
        placement=json.loads((base/filename).read_text())
        for group in placement['final']['groups']:
            gid=group['global_id'];cfg=configs[str(gid)]
            groups[(group['col'],group['row'],cfg['sid'],cfg['compute_type'])]=(gid,filename)
    logs=sorted(run.glob('chip_*.log'))
    cache=run/'spatial-observation-cache.json';state={}
    if cache.exists():
        state=json.loads(cache.read_text())
        if state.get('version')!=4 or any(f.name not in state.get('files',{}) or
            f.stat().st_ino!=state['files'][f.name]['inode'] or
            f.stat().st_size<state['files'][f.name]['offset'] for f in logs):state={}
    rows=state.get('groups',{});writes=Counter(state.get('writes',{}));ends=Counter(state.get('ends',{}))
    errors=state.get('errors',[]);files={};last=state.get('last_cycle',0)
    loaded=state.get('loaded_configurations',0)
    ports=state.get('ports',{})
    for path in logs:
        with path.open('rb') as stream:
            offset=state.get('files',{}).get(path.name,{}).get('offset',0)
            stream.seek(offset);raw=stream.read()
        consumed=raw.rfind(b'\n')+1
        files[path.name]=dict(inode=path.stat().st_ino,offset=offset+consumed)
        for line in raw[:consumed].decode().splitlines():
            if line.startswith('write_config id '):loaded+=1
            if any(mark in line for mark in ('ERROR:', 'FAIL:', 'FATAL', 'Fatal:')) or line.lstrip().startswith('Error:'):
                errors.append(f'{path.name}: {line}')
            if '[AW_TRACE ' in line:writes[WRITER.search(line)[1]]+=1
            elif '[AW_END ' in line:ends[WRITER.search(line)[1]]+=1
            if 'VC Interconnect -> CU' not in line:continue
            m=DELIVERY.search(line);s=STREAM.search(line)
            if not m or not s:raise ValueError('unrecognized native delivery')
            tick=int(m[1]);last=max(last,tick)
            key=(int(m[3]),int(m[4]),int(s[1]),s[2]);gid,phase=groups[key]
            group=rows.setdefault(str(gid),dict(phase=phase,data=0,ends=0,other=0))
            port=ports.setdefault(f'{gid}:{int(m[2])}',dict(data=0,ends=0,other=0))
            for row in (group,port):
                if 'tagged Tag_Data <tagged Tag_Tile' in line:
                    row['data']+=1;row['first']=min(row.get('first',tick),tick);row['last']=max(row.get('last',tick),tick)
                elif 'tagged Tag_End' in line:row['ends']+=1
                else:row['other']+=1
    snapshot=dict(version=4,ports=ports,loaded_configurations=loaded,files=files,groups=rows,writes=dict(writes),ends=dict(ends),errors=errors,last_cycle=last)
    temporary=cache.with_suffix('.tmp');temporary.write_text(json.dumps(snapshot)+'\n');temporary.replace(cache)
    phases={}
    for row in rows.values():
        phase=phases.setdefault(row['phase'],dict(data_deliveries=0,end_deliveries=0,other_deliveries=0,active_groups=0))
        phase['data_deliveries']+=row['data'];phase['end_deliveries']+=row['ends'];phase['other_deliveries']+=row['other']
        if row['data']:
            phase['active_groups']+=1;phase['first_cycle']=min(phase.get('first_cycle',row['first']),row['first'])
            phase['last_cycle']=max(phase.get('last_cycle',row['last']),row['last'])
    for phase in phases.values():
        if 'first_cycle' in phase:phase['activity_span_cycles']=phase['last_cycle']-phase['first_cycle']+1
    summary=dict(scope='Observed native input-data activity envelopes and delivery counts; not isolated latency or HBM throughput',
        run=str(run),last_delivery_cycle=last,loaded_configurations=loaded,
        expected_configurations=len(configs),phases=phases,writes=dict(writes),ends=dict(ends),errors=errors,
        declared_kv_useful_bytes=schedule['useful_kv_bytes'],declared_kv_padding_bytes=schedule['padding_kv_bytes'],
        logical_global_state_payload_elements=schedule['global_merge_payload_elements'],
        communication=communication_activity(routes,ports))
    # This counter is specialized to the full GPT-OSS 64-wide physical layout,
    # just like the final completion auditor. Do not infer this for other D.
    manifest=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())
    if manifest['config']['head_dim']==64:
        summary['stream_prefix_errors']=attention_prefix_errors(schedule,summary['communication'])
    (run/'spatial-attention-activity.json').write_text(json.dumps(summary,indent=2)+'\n')
    return summary


if __name__=='__main__':
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out',type=Path,required=True);parser.add_argument('--run',type=Path,required=True)
    args=parser.parse_args();result=observe(args.out,args.run)
    # Detailed edge rows are saved in the activity JSON; keep polling concise.
    result['communication']={k:v for k,v in result['communication'].items() if not k.endswith('_edges')}
    print(json.dumps(result,indent=2))
