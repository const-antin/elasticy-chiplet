import json,re,subprocess,collections,time
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
B=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029/example/out/skew_ablation_20261102_v6'); D=B/'live-mbu-20261103';D.mkdir(exist_ok=True)
pat=re.compile(r'CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)'); results=[];W=2048
for key in ['feedback','congestion']:
 p=B/(key+'-measurement/g8_bw1-1_lat1');run=next((p/'hwsim/dam').glob('run-*'));logs=sorted(run.glob('chip_*.log'))
 driver=(run/'driver.log').read_text();progress=re.findall(r'cycle=(\d+) start_cycle=(\d+) execution_cycles=(\d+).*wall_seconds=([\d.]+)',driver);cycle,start,execution,wall=progress[-1];start=int(start);cut=(int(cycle)-start)//W*W
 manifest=json.loads((p/'step/gpt_oss_layer_manifest.json').read_text());kv={s['node_id'] for s in manifest['streams'] if s['category']=='kv_read'}
 hist=collections.Counter();khist=collections.Counter();perchip=collections.Counter();sizes={str(f):f.stat().st_size for f in logs}
 # Bound each live file to its snapshot size; do not chase appended data.
 for f in logs:
  head=subprocess.Popen(['head','-c',str(sizes[str(f)]),str(f)],stdout=subprocess.PIPE)
  rg=subprocess.Popen(['rg','AR_TRACE'],stdin=head.stdout,stdout=subprocess.PIPE,text=True);head.stdout.close()
  for line in rg.stdout:
   m=pat.search(line)
   if not m:continue
   t,fid,addr,bits=map(int,m.groups());t-=start
   if 0<=t<cut:
    hist[t//W]+=1
    if fid in kv:khist[t//W]+=1;perchip[f.stem]+=1
  assert rg.wait() in (0,1);assert head.wait()==0
 r=dict(key=key,run=str(run),start_cycle=start,cutoff_execution_cycle=cut,bin_cycles=W,total_read_credits=sum(hist.values()),kv_read_credits=sum(khist.values()),observed_read_utilization=sum(hist.values())/(64*cut),hist=[hist[i] for i in range(cut//W)],kv_hist=[khist[i] for i in range(cut//W)],per_chip_kv_reads=dict(perchip),snapshot_file_bytes=sizes,scope='Live partial trace; external read credits / (64 chiplets * bin cycles). Includes metadata and padding; synthetic payload, not byte-accurate BF16 HBM. Final bin truncated to full 2048 cycles. Buffered log tails may undercount recent bins.')
 results.append(r);print(key,r['cutoff_execution_cycle'],r['observed_read_utilization'],flush=True)
(D/'live-mbu.json').write_text(json.dumps(results,indent=2))
fig,axes=plt.subplots(2,1,figsize=(12,7),sharex=True,sharey=True,layout='constrained')
for r,ax in zip(results,axes):
 x=[(i+.5)*W/1000 for i in range(len(r['hist']))]
 ax.plot(x,[v/(64*W)*100 for v in r['hist']],label='All external read credits',color='#176b96')
 ax.plot(x,[v/(64*W)*100 for v in r['kv_hist']],label='KV-cache reads',color='#ed8b35',ls='--')
 ax.set_title(('Feedback-only' if r['key']=='feedback' else 'Congestion-aware')+f" placement · partial average {r['observed_read_utilization']*100:.1f}%")
 ax.set_ylabel('Read-credit utilization (%)');ax.set_ylim(0,105);ax.grid(alpha=.2);ax.legend(loc='lower right');ax.axhline(100,c='grey',lw=.7,ls=':')
axes[-1].set_xlabel('Execution cycles (thousands; configuration excluded)')
fig.suptitle('Live attention-skew ablations · BS16 / 128K / 8×8\nPartial runs; 2,048-cycle bins; 64 reads/cycle aggregate ceiling')
fig.savefig(D/'live-mbu.png',dpi=160);fig.savefig(D/'live-mbu.pdf')
