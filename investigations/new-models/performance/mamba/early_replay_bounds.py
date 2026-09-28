#!/usr/bin/env python3
"""Conditional serial-phase service floor; excludes latency and non-GEMM issue details."""
import argparse,collections,json,re
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__);p.add_argument('placement',type=Path);p.add_argument('trace',type=Path);p.add_argument('routes',type=Path);p.add_argument('local_compute',type=Path);p.add_argument('--output',type=Path);a=p.parse_args()
t=json.loads((a.trace/'df-graph.json').read_text());c=json.loads((a.trace/'channel-counts.json').read_text())['counts'];chmap={e['dam_ch']:int(re.search(r'id: (\d+)',e['graph_edge'])[1]) for e in t['edges']}
source={int(ch):int(s) for s,d,ch in re.findall(r'(\d+) -> (\d+) \[label="Channel\((\d+)\)"',(a.placement/'graph_packing.dot').read_text())};groups={}
for gid,ids in re.findall(r'Group (\d+):[^\n]+\n  Nodes: \[([^]]*)\]',(a.placement/'graph_packing.txt').read_text()):
 for n in ids.split(','):
  if n.strip():groups[int(n)]=int(gid)
phases={}
for name in json.loads((a.placement/'placement_phases.json').read_text()):
 for g in json.loads((a.placement/name).read_text())['final']['groups']:phases.setdefault(g.get('global_id',g['id']),name)
reads=collections.Counter();gemms=collections.Counter()
for n in t['nodes']:
 if n['operator']!='AddressReader' and n.get('map_ops')!=['MatmulT']:continue
 assert len(n['out_channels'])==1
 ch=n['out_channels'][0];phase=phases[groups[source[chmap[ch]]]];count=c[str(ch)].get('Tile',0)
 (reads if n['operator']=='AddressReader' else gemms)[phase]+=count
routes=json.loads(a.routes.read_text());assert not routes['unmapped_channels'];local=json.loads(a.local_compute.read_text())['phases'];rows=[]
for ph in routes['phases']:
 name=ph['name'];memory=reads[name]/2;aggregate=gemms[name]/16;compute=local.get(name,{}).get('local_compute_floor',0)
 floor=max(memory,aggregate,compute,ph['max_channel_tiles'],ph['max_input_port_tiles'])
 rows.append(dict(phase=name,read_tiles=reads[name],gemm_tiles=gemms[name],memory_floor=memory,aggregate_gemm_floor=aggregate,local_gemm_floor=compute,single_channel_floor=ph['max_channel_tiles'],destination_port_floor=ph['max_input_port_tiles'],conditional_floor=floor))
r={'assumptions':__doc__+' Unit tile/cycle endpoints and MMUs; two source-read tiles/cycle; serial phases. Writes omitted (optimistic). This is not predicted runtime or proof of an80% ceiling.','phases':rows,'sum_conditional_floor':sum(r['conditional_floor'] for r in rows)}
s=json.dumps(r,indent=2)+'\n'
if a.output:a.output.write_text(s)
else:print(s,end='')
