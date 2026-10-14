import json,re,collections,sys
from pathlib import Path
import argparse
parser=argparse.ArgumentParser(description="Measure accepted KV reads and local attention input tails per engine")
parser.add_argument('--out',type=Path,required=True)
parser.add_argument('--run',type=Path,required=True)
parser.add_argument('--output-dir',type=Path)
args=parser.parse_args()
out=args.out.resolve();run=args.run.resolve();dest=args.output_dir or out/'analysis';dest.mkdir(parents=True,exist_ok=True)
m=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text());r=json.loads((run/'report.json').read_text());start=r['start_cycle']
pack=json.loads((out/'hwsim/packing-final-details.json').read_text());routes=json.loads((out/'hwsim/spatial-attention-routes.json').read_text());native=routes['native_configs'];pg={g['group']:g for g in pack};owners={}
for g in pack:
 owners[g['group']]=sorted({int(s) for n in g['nodes'] for s in re.findall(r'ChipletPlacement \{ domain: 1, shard: (\d+)',n['operator'])})
reads=collections.defaultdict(list);ids={s['node_id']:s for s in m['streams']};pat=re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
for f in run.glob('chip_*.log'):
 for line in f.open():
  if '[AR_TRACE ' in line:
   t,fid,addr,bits=map(int,pat.search(line).groups());reads[fid].append(t-start)
ports=json.loads((dest/'end-token-gaps.json').read_text())['all_streams'];local=collections.defaultdict(list);phase=collections.defaultdict(list)
for p in ports:
 phase[p['phase']].append(p)
 if 'local_attention' in p['phase']:
  for rank in owners[p['group']]:local[rank].append(p)
engines=[]
for e in m['flashdecode']['engines']:
 rank=e['rank'];rr=sorted(t for fid,s in ids.items() if s['category']=='kv_read' and s['rank']==rank for t in reads[fid]); ps=local[rank]
 engines.append(dict(rank=rank,hp=e['head_partition'],sp=e['sequence_partition'],reads=len(rr),first=rr[0],q10=rr[len(rr)//10],median=rr[len(rr)//2],q90=rr[len(rr)*9//10],last=rr[-1],last_local_data=max(p['last_data'] for p in ps)-start,last_local_end=max(p['end'] for p in ps)-start))
phase_summary={ph:dict(first=min(p['first_data'] for p in ps)-start,last=max(p['last_data'] for p in ps)-start,last_end=max(p['end'] for p in ps)-start) for ph,ps in phase.items()}
result=dict(scope='Accepted KV read times; local data/End are unit-input arrivals, not compute issue. Phase ranges include prefetch and are not additive critical-path latency.', start=start,cycles=r['execution_cycles'],engines=engines,phases=phase_summary)
(dest/'engine-tail.json').write_text(json.dumps(result,indent=2)+'\n')
print('phase ranges',json.dumps(phase_summary,indent=2))
print('rank hp sp first median q90 last last_local_data last_local_end')
for e in engines:print(*(e[k] for k in ('rank','hp','sp','first','median','q90','last','last_local_data','last_local_end')))
