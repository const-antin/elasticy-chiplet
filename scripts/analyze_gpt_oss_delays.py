import json,re,collections,hashlib
from pathlib import Path
import argparse
parser=argparse.ArgumentParser(description="Analyze completed C8 Bluesim traces")
parser.add_argument('--out',type=Path,required=True)
parser.add_argument('--run',type=Path,required=True)
parser.add_argument('--output-dir',type=Path,required=True)
args=parser.parse_args()
base=args.out.resolve()/'hwsim';run=args.run.resolve();out=args.output_dir.resolve();out.mkdir(parents=True,exist_ok=True)
report=json.loads((run/'report.json').read_text());routes=json.loads((base/'spatial-attention-routes.json').read_text());configs=routes['native_configs'];start=report['start_cycle'];done=report['global_done_cycle'];width=512
mapping={}
for fn in json.loads((base/'placement_phases.json').read_text()):
 for g in json.loads((base/fn).read_text())['final']['groups']:
  gid=g['global_id'];cfg=configs[str(gid)];mapping[g['col'],g['row'],cfg['sid'],cfg['compute_type']]=(gid,fn)
deliv=re.compile(r'\[CC:\s*(\d+)\].*?\[Port (\d+)\].*?to \((\d+), (\d+)\):'); sid=re.compile(r'StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+)');credit=re.compile(r'\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+) rd_stalls=(\d+) wr_grants=(\d+) wr_stalls=(\d+)');aw=re.compile(r'\[AW_(TRACE|END) CC:(\d+) file_path_id:(\d+)');sched=re.compile(r'SCHED_NOTFIN loc=\((\d+),(\d+)\) busy=(\d) readyNE=(\d) ow=(\d+) promote=(\d)')
phase=collections.defaultdict(collections.Counter);active=collections.defaultdict(lambda:collections.defaultdict(set));ports=collections.defaultdict(list);credits={};events=collections.Counter();sch=collections.Counter();writers=collections.defaultdict(list);mem=[]
for path in sorted(run.glob('chip_*.log')):
 cr=[]
 for line in path.open():
  if 'VC Interconnect -> CU' in line and 'tagged Tag_Data <tagged Tag_Tile' in line:
   m=deliv.search(line);s=sid.search(line)
   if not m or not s:raise ValueError(line)
   t,p,x,y=map(int,m.groups());gid,ph=mapping[x,y,int(s[1]),s[2]];b=(t-start)//width;phase[ph][b]+=1;active[ph][b].add(gid);ports[f'{gid}:{p}'].append(t)
  elif '[OC_CREDIT]' in line:cr.append(list(map(int,credit.search(line).groups())))
  elif '[AW_' in line:
   m=aw.search(line)
   if m:writers[m[3]].append([m[1],int(m[2])])
  elif 'SCHED_NOTFIN' in line:
   m=sched.search(line)
   if m:sch[str(tuple(map(int,m.groups()[2:])))]+=1
  elif line.startswith('MEMORY_TRAFFIC '):mem.append(json.loads(line[len('MEMORY_TRAFFIC '):]))
  for tag in ['next_config.get:','order-blocked, buffered','promote_order_waiting:','Got request, moving','End token received, moving','drop_stale_ready:']:
   if tag in line:events[tag]+=1
 credits[path.stem]=cr
 print(path.name,flush=True)
common=set.intersection(*({r[0]for r in rows}for rows in credits.values())); ticks=sorted(common); lookup={ch:{r[0]:r[1:]for r in rows}for ch,rows in credits.items()};samples=[]
for a,b in zip(ticks,ticks[1:]):
 if b<=start or a>=done:continue
 delta=[sum(rows[b][i]-rows[a][i] for rows in lookup.values())for i in range(4)]
 samples.append(dict(start=a-start,end=b-start,rd_grants=delta[0],rd_stalls=delta[1],wr_grants=delta[2],wr_stalls=delta[3],read_credits_per_cycle=delta[0]/(b-a)))
writers={k:dict(tiles=sum(e[0]=='TRACE' for e in v),first=min(t for k,t in v),last_data=max(t for k,t in v if k=='TRACE'),end=max(t for k,t in v if k=='END'))for k,v in writers.items()}
# Query edge delivery events, using the verified native target ports.
queries=[]
for tree in routes['query_trees']:
 nodes={n['id']:n for n in tree['nodes']}
 for e in tree['edges']:
  a,b=nodes[e['source']],nodes[e['target']];ks=[f"{b['group']}:{t['port']}"for t in configs[str(a['group'])]['targets']if t['group']==b['group']];ts=sorted(t for k in ks for t in ports[k]);gaps=sorted([(v-u,u,v)for u,v in zip(ts,ts[1:])],reverse=True)
  queries.append(dict(rank=b['owner']['shard'],source=None if a['owner']is None else a['owner']['shard'],times=ts,largest_gap=gaps[0]if gaps else None))
phaseout={k:dict(bins=dict(v),active_groups={b:len(s)for b,s in active[k].items()},total=sum(v.values()))for k,v in phase.items()}
result=dict(start=start,done=done,execution=done-start,wall=report['wall_seconds'],bin_width=width,phases=phaseout,credits=samples,queries=queries,writers=writers,scheduler_samples=dict(sch),events=dict(events),boundary=dict(transfers=report['boundary_transfers'],full_lane_cycle_samples=sum(n['full_port_cycles']for n in report['nodes']),directed_lanes=report['directed_channels'],per_chiplet=report['nodes']),memory_traffic=mem,scope='Tile arrivals at unit inputs, not compute issue/occupancy; external credit allocations, not actual HBM transactions. Scheduler samples only report state, not stall cause.')
(out/'c8-delay-analysis.json').write_text(json.dumps(result)+'\n');print('SAVED',out/'c8-delay-analysis.json')
