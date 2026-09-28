"""Read-only directed XY link-load audit. Volumes are whole-run trace Tile counts,
not simultaneous rates or dynamic VC assignments. Source/destination links share
one physical directional lane even when their logical ports/VCs differ.
"""
import argparse,collections,json,pathlib,re
p=argparse.ArgumentParser();p.add_argument('placement',type=pathlib.Path);p.add_argument('trace',type=pathlib.Path);p.add_argument('--output',type=pathlib.Path);p.add_argument('--barrier-audit',type=pathlib.Path);a=p.parse_args()
phases=json.loads((a.placement/'placement_phases.json').read_text());pos={};first={}
for phase,name in enumerate(phases):
 for g in json.loads((a.placement/name).read_text())['final']['groups']:
  gid=g.get('global_id',g['id']);xy=(g['col'],g['row'])
  if gid in pos: assert pos[gid]==xy,(gid,pos[gid],xy)
  pos[gid]=xy;first.setdefault(gid,phase)
trace=json.loads((a.trace/'channel-counts.json').read_text())['counts']
edges=json.loads((a.trace/'df-graph.json').read_text())['edges']
vol={e['graph_edge']:trace.get(str(e['dam_ch']),{}).get('Tile',0) for e in edges}
# Match audited boundary inputs in the current emitted graph. Group indices
# change when packing adds/removes groups, so old group IDs are not identities.
physical_edges=json.loads((a.placement/'graph/bluesim_channel_map.json').read_text())['edges']
barrier_rows=[]
if (a.trace/'emitted-barrier-audit.json').exists():
 barrier_rows.extend((r['group'],r['graph_channel'],r['counts']['Tile'])
  for r in json.loads((a.trace/'emitted-barrier-audit.json').read_text()))
if a.barrier_audit:
 for r in json.loads(a.barrier_audit.read_text())['barriers']:
  if 'graph_input_edge' in r:
   barrier_rows.append((r['group'],r['graph_input_edge'],r['tiles']))
  else:
   barrier_rows.append((r['barrier'],r['input_graph_channel'],r['counts']['Tile']))
barrier_identities=[]
labels={}
if barrier_rows:
 labels=dict((int(g),label) for g,label in re.findall(r'g(\d+) \[label="([^"\n]+)',
  (a.placement/'graph_groups_by_phase.dot').read_text()))
for old_gid,input_id,tiles in barrier_rows:
 channel=f'ChannelID {{ id: {input_id} }}'
 incoming=[e for e in physical_edges if e['channel_id']==channel]
 assert len(incoming)==1, f'audited boundary input {channel} has {len(incoming)} physical consumers'
 gid=incoming[0]['dst_gid']
 outputs=[e for e in physical_edges if e['src_gid']==gid]
 assert labels.get(gid,'').endswith(' [Bufferize]'), f'boundary {gid} is not a singleton Bufferize'
 assert len(outputs)==1 and sum(e['dst_gid']==gid for e in physical_edges)==1, f'ambiguous boundary {gid}'
 assert vol.get(channel)==tiles, f'audited boundary input count changed on {channel}'
 output=outputs[0]['channel_id']
 assert output not in vol or vol[output]==tiles, f'boundary output count disagrees on {output}'
 vol[output]=tiles
 barrier_identities.append(dict(audited_group=old_gid,current_group=gid,input_channel=channel,
  output_channel=output,tiles=tiles))
endpoints=[collections.Counter() for _ in phases];max_channels=[0 for _ in phases]
links=[collections.defaultdict(list) for _ in phases];pairs=[collections.defaultdict(list) for _ in phases];missing=[];same=[]
for e in physical_edges:
 s,d=e['src_gid'],e['dst_gid'];phase=max(first[s],first[d]);n=vol.get(e['channel_id'])
 record={'source_group':s,'target_group':d,'channel':e['channel_id'],'target_port':e['dst_pid'],'tiles':n}
 if n is None:missing.append(record);continue
 endpoints[phase][d,e['dst_pid']]+=n;max_channels[phase]=max(max_channels[phase],n)
 if s==d:same.append(record)
 xy,goal=pos[s],pos[d];pairs[phase][(*xy,*goal)].append(record)
 x,y=xy
 while (x,y)!=goal:
  xx=x+(1 if goal[0]>x else -1) if x!=goal[0] else x
  yy=y if x!=goal[0] else y+(1 if goal[1]>y else -1)
  links[phase][(x,y,xx,yy)].append(record);x,y=xx,yy
result={'assumptions':__doc__,'unmapped_channels':missing,'same_group_mesh_channels':same,'barrier_identities':barrier_identities,'phases':[]}
for i,name in enumerate(phases):
 def summaries(items):
  return sorted([{'physical_endpoints':list(k),'tiles':sum(r['tiles'] for r in v),'logical_channels':len(v),'channels':v} for k,v in items],key=lambda x:x['tiles'],reverse=True)
 result['phases'].append({'name':name,'max_channel_tiles':max_channels[i],
 'max_input_port_tiles':max(endpoints[i].values(),default=0),
 'max_input_port':list(max(endpoints[i],key=endpoints[i].get)) if endpoints[i] else None,'worst_directed_links':summaries(links[i].items())[:5],
 'multiple_channels_same_coordinates':summaries((k,v) for k,v in pairs[i].items() if len(v)>1)})
s=json.dumps(result,indent=2)+'\n'
if a.output:a.output.write_text(s)
else:print(s,end='')
