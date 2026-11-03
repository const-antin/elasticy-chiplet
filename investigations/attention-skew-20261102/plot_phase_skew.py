import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
ROOT=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029/validation/phase-skew')
order=['projection','local_attention','local_attention_and_merge','attention_merge','attention_normalize','output_projection_router','streamed_experts','residual']
for b in [2,4,8,16]:
 fig,axs=plt.subplots(1,2,figsize=(16,10),layout='constrained')
 for overlap,ax in zip([False,True],axs):
  data=json.loads((ROOT/f"b{b}-{'overlap' if overlap else 'baseline'}.json").read_text());phases=[ph for ph in order if any(e['phase']==ph for e in data['chiplets'])]
  for pi,ph in enumerate(phases):
   es=[e for e in data['chiplets'] if e['phase']==ph];color=plt.cm.tab10(order.index(ph))
   for e in es:
    y=pi*70+e['chiplet'];ax.plot([e['first_data']/1000,e['last_data']/1000],[y,y],color=color,lw=1);ax.scatter([e['last_end']/1000],[y],s=2,color='black')
  ax.set_yticks([i*70+32 for i in range(len(phases))],[p.replace('_',' ') for p in phases]);ax.invert_yaxis();ax.set_xlabel('Cycles from execution start (thousands)');ax.set_title('Overlapping merge' if overlap else 'Baseline');ax.grid(axis='x',alpha=.2)
 mx=max(a.get_xlim()[1] for a in axs)
 for a in axs:a.set_xlim(0,mx)
 fig.suptitle(f'BS={b}: phase input activity on each chiplet\nEach band has chiplets 0–63 · line: first–last data arrival · black dot: last End arrival\nIncludes prefetch and carried buffers; these are NOT compute issue/retirement intervals.',fontsize=14)
 fig.savefig(ROOT/f'b{b}-phase-windows.png',dpi=150);fig.savefig(ROOT/f'b{b}-phase-windows.pdf');plt.close(fig)
