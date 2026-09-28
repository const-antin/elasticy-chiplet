"""Count exact lowered Matmul tile executions per placed MMU, by phase.
A MatmulT Map produces one tile per tile GEMM; this assumes unit throughput
of one tile GEMM/cycle for each independently configured physical MMU.
Phase-floor sums assume serial phases and omit pipeline/dependency overhead.
"""
import argparse
import collections
import json
from pathlib import Path
import re

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('placement',type=Path);p.add_argument('trace',type=Path)
p.add_argument('--output',type=Path);a=p.parse_args()
counts=json.loads((a.trace/'channel-counts.json').read_text())['counts']
trace=json.loads((a.trace/'df-graph.json').read_text())
chmap={e['dam_ch']:int(re.search(r'id: (\d+)',e['graph_edge'])[1]) for e in trace['edges']}
dot=(a.placement/'graph_packing.dot').read_text()
source={int(ch):int(s) for s,d,ch in re.findall(r'(\d+) -> (\d+) \[label="Channel\((\d+)\)"',dot)}
groups={}
for gid,nids in re.findall(r'Group (\d+):[^\n]+\n  Nodes: \[([^]]*)\]',(a.placement/'graph_packing.txt').read_text()):
 for n in nids.split(','):
  if n.strip():groups[int(n)]=int(gid)
positions={};phases={}
for phase,path in enumerate(json.loads((a.placement/'placement_phases.json').read_text())):
 for g in json.loads((a.placement/path).read_text())['final']['groups']:
  gid=g.get('global_id',g['id']);phases.setdefault(gid,path);positions[gid]=[g['col'],g['row']]
rows=[];summed=collections.Counter()
for n in trace['nodes']:
 ops=n.get('map_ops',[])
 if 'MatmulT' not in ops:continue
 assert len(ops)==1,ops
 assert len(n['out_channels'])==1,n
 channel=n['out_channels'][0];source_index=source[chmap[channel]];gid=groups[source_index]
 tiles=counts[str(channel)].get('Tile',0)
 row=dict(trace_node=n['graph_node_id'],packed_node=source_index,group=gid,position=positions[gid],phase=phases[gid],tile_gemms=tiles)
 rows.append(row);summed[(phases[gid],tuple(positions[gid]))]+=tiles
byphase=collections.defaultdict(list)
for (phase,position),tiles in summed.items():byphase[phase].append(dict(position=position,tile_gemms=tiles))
result={'assumptions':__doc__,'total_tile_gemms':sum(r['tile_gemms'] for r in rows),'operators':rows,'phases':{k:{'local_compute_floor':max(r['tile_gemms'] for r in v),'physical_mmus':sorted(v,key=lambda r:r['tile_gemms'],reverse=True)} for k,v in byphase.items()}}
s=json.dumps(result,indent=2)+'\n'
if a.output:a.output.write_text(s)
else:print(s,end='')
