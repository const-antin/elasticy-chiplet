"""Plot measured delay evidence without assuming a particular context or phase count."""
import argparse,json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--output-dir',type=Path,required=True)
a=p.parse_args();out=a.output_dir
d=json.loads((out/'c8-delay-analysis.json').read_text())
e=json.loads((out/'engine-tail.json').read_text()) if (out/'engine-tail.json').exists() else None
width=d['bin_width'];end=d['execution'];n=int(np.ceil(end/width))
phases=list(d['phases'])
order=['projection','local_attention','attention_merge','attention_normalize','output_projection_router','experts','residual']
def phase_order(k):
 name=k.removeprefix('graph_phase_')
 return next((i for i,p in enumerate(order) if name.startswith(p)),99),name
phases.sort(key=phase_order)
fig,axes=plt.subplots(3,1,figsize=(15,12),gridspec_kw={'height_ratios':[1.5,1,2]})
fig.suptitle(f"FlashDecode tail and phase activity · {end:,} execution cycles",fontsize=19)
mat=[]
for key in phases:
 v=np.array([d['phases'][key]['bins'].get(str(i),0) for i in range(n)],float)
 mat.append(v/max(v.max(),1))
axes[0].imshow(mat,aspect='auto',extent=(0,n*width,len(phases)-.5,-.5),cmap='Blues',vmin=0,vmax=1)
axes[0].set_yticks(range(len(phases)),[k.removeprefix('graph_phase_').removesuffix('_placement.json').replace('_',' ') for k in phases])
axes[0].set_title('Unit-input arrivals: each row normalized to its own peak; includes prefetch')
s=d['credits']
if s:
 axes[1].stairs([r['rd_grants']/(r['end']-r['start']) for r in s],[s[0]['start']]+[r['end'] for r in s],fill=True,color='#238c86')
axes[1].set_ylabel('Read credits / cycle')
axes[1].set_title('Allocated read credits, not accepted-read bandwidth utilization')
if e:
 for row in e['engines']:
  y=row['rank'];color=plt.cm.tab10(row['hp'])
  axes[2].plot([row['first'],row['last']],[y,y],color=color,alpha=.35,lw=2)
  axes[2].plot([row['q10'],row['q90']],[y,y],color=color,lw=3)
  axes[2].scatter(row['median'],y,color='black',s=6)
  axes[2].scatter(row['last_local_end'],y,color=color,marker='x',s=12)
 axes[2].invert_yaxis();axes[2].set_ylabel('Engine / chiplet rank')
 axes[2].set_title('KV read span: thin first–last, thick 10–90%, dot median; × last local input End')
else:
 for q in d['queries']:
  axes[2].scatter(np.array(q['times'])-d['start'],np.full(len(q['times']),q['rank']),s=5)
 axes[2].set_title('Query receiver arrivals')
for ax in axes:
 ax.set_xlim(0,end);ax.spines[['top','right']].set_visible(False);ax.grid(axis='x',alpha=.15)
axes[-1].set_xlabel('Cycles since execution start; configuration preload excluded')
fig.text(.02,.015,'Synthetic-payload regular-PMU hardware timing. Input arrival ranges are not compute occupancy or additive phase delays.\nEngine skew is observed; its microarchitectural cause requires a controlled ablation.',fontsize=10)
fig.tight_layout(rect=(0,.05,1,.96))
fig.savefig(out/'c8-delay-analysis.png',dpi=160);fig.savefig(out/'c8-delay-analysis.pdf')
print(out/'c8-delay-analysis.png')
