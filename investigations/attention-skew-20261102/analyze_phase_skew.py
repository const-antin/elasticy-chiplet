import os,json,csv,subprocess,concurrent.futures,statistics
from pathlib import Path
ROOT=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');dest=Path(os.environ.get('SKEW_PHASE_DEST',str(ROOT/'validation/phase-skew')));dest.mkdir(exist_ok=True)
rows=json.loads(Path(os.environ['SKEW_POINTS_FILE']).read_text()) if os.environ.get('SKEW_POINTS_FILE') else json.loads(subprocess.check_output(['python3',str(ROOT/'scripts/batch_campaign_status.py')]))
def work(r):
 p=Path(r['point']);hw=p/'hwsim';run=next((hw/'dam').glob('run-*'));start=json.loads((run/'report.json').read_text())['start_cycle'];key=f"b{r['batch']}-{'overlap' if r['overlap'] else 'baseline'}";raw=dest/(key+'-ports.csv')
 if not raw.exists():
  with raw.open('w') as f:subprocess.run([str(ROOT/'scripts/phase_ports'),*map(str,sorted(run.glob('chip_*.log')))],stdout=f,check=True)
 native=json.loads((hw/'spatial-attention-routes.json').read_text())['native_configs'];mapping={}
 for fn in json.loads((hw/'placement_phases.json').read_text()):
  data=json.loads((hw/fn).read_text());phase=fn.removeprefix('graph_phase_').removesuffix('_placement.json')
  for g in data['final']['groups']:
   if g.get('fixed'):continue
   cfg=native[str(g['global_id'])];k=(g['col'],g['row'],cfg['sid'],cfg['compute_type']);assert k not in mapping or mapping[k]['phase']==phase
   mapping[k]=dict(phase=phase,chiplet=(g['row']//10)*8+g['col']//9,group=g['global_id'])
 agg={};unmapped=0
 for v in csv.DictReader(raw.open()):
  k=(int(v['x']),int(v['y']),int(v['sid']),v['type']);meta=mapping.get(k)
  if meta is None:unmapped+=1;continue
  if int(v['tiles'])==0:continue
  a=agg.setdefault((meta['phase'],meta['chiplet']),dict(phase=meta['phase'],chiplet=meta['chiplet'],first_data=10**12,last_data=-1,last_end=-1,input_tiles=0,ports=0,ports_missing_end=0))
  a['first_data']=min(a['first_data'],int(v['first'])-start);a['last_data']=max(a['last_data'],int(v['last'])-start);a['input_tiles']+=int(v['tiles']);a['ports']+=1
  if int(v['end'])>=0:a['last_end']=max(a['last_end'],int(v['end'])-start)
  else:a['ports_missing_end']+=1
 assert unmapped==0,unmapped
 values=list(agg.values());summary=[]
 for ph in dict.fromkeys(x['phase'] for x in values):
  es=[v for v in values if v['phase']==ph];duration=[v['last_data']-v['first_data']+1 for v in es];span=max(v['last_data'] for v in es)-min(v['first_data'] for v in es)+1;med=statistics.median(duration)
  summary.append(dict(phase=ph,active_chiplets=len(es),first_min=min(v['first_data'] for v in es),first_max=max(v['first_data'] for v in es),last_min=min(v['last_data'] for v in es),last_max=max(v['last_data'] for v in es),start_skew=max(v['first_data'] for v in es)-min(v['first_data'] for v in es),end_skew=max(v['last_data'] for v in es)-min(v['last_data'] for v in es),duration_skew=max(duration)-min(duration),median_duration=med,duration_skew_pct=100*(max(duration)-min(duration))/med,end_skew_pct_of_span=100*(max(v['last_data'] for v in es)-min(v['last_data'] for v in es))/span,last_end=max(v['last_end'] for v in es)))
 result=dict(batch=r['batch'],overlap=r['overlap'],scope='Physical unit INPUT arrivals: first/last data and last End. Not compute issue/retirement. Carried buffers are attributed to their configured placement phase. Unequal phase ownership/work means skew is descriptive, not necessarily imbalance.',start_cycle=start,cycles=r['cycles'],chiplets=values,summary=summary)
 (dest/(key+'.json')).write_text(json.dumps(result,indent=2));print(key,'done',len(values),flush=True);return result
with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:results=list(pool.map(work,rows))
for name,field in [('phase-chiplet-timings','chiplets'),('phase-skew-summary','summary')]:
 records=[dict(batch=r['batch'],overlap=r['overlap'],**v) for r in results for v in r[field]]
 with (dest/(name+'.csv')).open('w') as f:w=csv.DictWriter(f,list(records[0]));w.writeheader();w.writerows(records)
