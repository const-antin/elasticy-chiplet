import json,re,subprocess,concurrent.futures,csv
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
ROOT=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');DEST=ROOT/'validation/attention-skew';DEST.mkdir(exist_ok=True)
rows=json.loads(subprocess.check_output(['python3',str(ROOT/'scripts/batch_campaign_status.py')]))
pat=re.compile(r'CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)')
def analyze(row):
 p=Path(row['point']);run=next((p/'hwsim/dam').glob('run-*'));rep=json.loads((run/'report.json').read_text());start=rep['start_cycle']
 m=json.loads((p/'step/gpt_oss_layer_manifest.json').read_text());routes=json.loads((p/'hwsim/spatial-attention-routes.json').read_text());kv={s['node_id']:s['rank'] for s in m['streams'] if s['category']=='kv_read'}
 times=[[] for _ in range(64)];chips=[set() for _ in range(64)]
 for f in sorted(run.glob('chip_*.log')):
  cp=int(f.stem.split('_')[1]);proc=subprocess.Popen(['rg','AR_TRACE',str(f)],stdout=subprocess.PIPE,text=True)
  for line in proc.stdout:
   t,fid,addr,bits=map(int,pat.search(line).groups())
   if fid in kv:times[kv[fid]].append(t-start);chips[kv[fid]].add(cp)
  assert proc.wait()==0
 eng=[]
 owners={}
 for phase in json.loads((p/'hwsim/placement_phases.json').read_text()):
  if 'local_attention' not in phase:continue
  for g in json.loads((p/'hwsim'/phase).read_text())['final']['groups']:
   if g.get('owner') and g['owner'].get('domain')==1:owners[g['global_id']]=g['owner']['shard']
 dists=[[] for _ in range(64)];native=routes['native_configs']
 for gid,rank in owners.items():
  cfg=native[str(gid)]
  for target in cfg['targets']:
   other=target['group']
   if owners.get(other)==rank:
    dest=native[str(other)]['router'];dists[rank].append(sum(abs(a-b) for a,b in zip(cfg['router'],dest)))
 for e,ts in zip(m['flashdecode']['engines'],times):
  rank=e['rank'];ts=np.sort(ts);assert len(ts)>0
  eng.append(dict(rank=rank,hp=e['head_partition'],sp=e['sequence_partition'],physical=routes['physical_ranks'][str(rank)],log_chips=sorted(chips[rank]),reads=len(ts),first=int(ts[0]),q10=int(ts[len(ts)//10]),median=int(ts[len(ts)//2]),q90=int(ts[len(ts)*9//10]),last=int(ts[-1]),duration=int(ts[-1]-ts[0]+1),rate=len(ts)/(ts[-1]-ts[0]+1),local_edge_mean=float(np.mean(dists[rank])),local_edge_max=max(dists[rank]),hist=np.histogram(ts,bins=np.arange(0,rep['execution_cycles']+1024,1024))[0].tolist()))
 result=dict(batch=row['batch'],overlap=row['overlap'],cycles=row['cycles'],start_cycle=start,point=str(p),bin_cycles=1024,engines=eng,scope='Accepted KV reads, not compute start/finish. Edge lengths are Manhattan placement distances, not measured route delays.')
 assert sum(e['reads'] for e in eng)==row['batch']*524288
 name=f"b{row['batch']}-{'overlap' if row['overlap'] else 'baseline'}";(DEST/(name+'.json')).write_text(json.dumps(result,indent=2))
 print(name,'first',min(e['first'] for e in eng),max(e['first'] for e in eng),'last',min(e['last'] for e in eng),max(e['last'] for e in eng),flush=True)
 return result
with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:results=list(pool.map(analyze,rows))
fig,axs=plt.subplots(4,2,figsize=(16,15),layout='constrained')
for r,ax in zip(results,axs.flat):
 es=r['engines'];last=max(e['last'] for e in es)
 for e in es:
  ax.plot([e['first']/1000,e['last']/1000],[e['rank']]*2,color=plt.cm.tab10(e['hp']),lw=2)
  ax.scatter(e['median']/1000,e['rank'],color='black',s=5,zorder=3)
 ax.set(title=f"BS={r['batch']} | {'Overlapping merge' if r['overlap'] else 'Baseline'}",xlabel='Cycles from execution start (thousands)',ylabel='Chiplet rank = 8 × head partition + sequence partition',ylim=(64,-1));ax.grid(alpha=.15)
for pair in axs:
 mx=max(a.get_xlim()[1] for a in pair)
 for a in pair:a.set_xlim(0,mx)
fig.suptitle('Per-chiplet KV-read windows: equal work, different progress\nLine: first → last accepted K/V read · dot: 50% of reads · color: head partition',fontsize=17)
fig.savefig(DEST/'all-chiplet-windows.png',dpi=150);fig.savefig(DEST/'all-chiplet-windows.pdf');plt.close(fig)
fig,axs=plt.subplots(2,3,figsize=(16,10),layout='constrained')
for r,axes in zip([r for r in results if r['batch']==16],axs):
 for key,ax,title in zip(['first','last','rate'],axes,['First KV read (kcycles)','Last KV read (kcycles)','KV tiles/cycle during read window']):
  mat=np.zeros((8,8))
  for e in r['engines']:x,y=e['physical'];mat[y,x]=e[key]/(1000 if key!='rate' else 1)
  im=ax.imshow(mat,cmap='viridis');fig.colorbar(im,ax=ax,shrink=.8)
  for y in range(8):
   for x in range(8):ax.text(x,y,f'{mat[y,x]:.2f}' if key=='rate' else f'{mat[y,x]:.1f}',ha='center',va='center',fontsize=8,color='white' if mat[y,x]<np.mean(mat) else 'black')
  ax.set(title=('Overlap: ' if r['overlap'] else 'Baseline: ')+title,xlabel='Physical column / sequence partition',ylabel='Physical row / head partition')
fig.suptitle('BS=16 · 128K context · 64 chiplets · each chiplet reads 131,072 KV tiles',fontsize=16);fig.savefig(DEST/'b16-chiplet-maps.png',dpi=150)
with (DEST/'chiplet-timings.csv').open('w') as f:
 fields=['batch','overlap','rank','hp','sp','first','q10','median','q90','last','duration','reads','rate','local_edge_mean','local_edge_max'];w=csv.DictWriter(f,fields);w.writeheader()
 for r in results:
  for e in r['engines']:w.writerow({k:r[k] if k in r else e[k] for k in fields})
(DEST/'summary.json').write_text(json.dumps([{**{k:r[k] for k in ['batch','overlap','cycles']},'first_range':[min(e['first'] for e in r['engines']),max(e['first'] for e in r['engines'])],'last_range':[min(e['last'] for e in r['engines']),max(e['last'] for e in r['engines'])],'rates':[min(e['rate'] for e in r['engines']),max(e['rate'] for e in r['engines'])],'last_vs_sp_correlation':float(np.corrcoef([e['last'] for e in r['engines']],[e['sp'] for e in r['engines']])[0,1]),'duration_vs_local_edge_correlation':float(np.corrcoef([e['duration'] for e in r['engines']],[e['local_edge_mean'] for e in r['engines']])[0,1])} for r in results],indent=2))
