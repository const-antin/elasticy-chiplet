"""Rebuild completed placement-ablation figures from saved measurements."""
import json
from pathlib import Path
import statistics
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
root=Path(__file__).resolve().parent
out=root/'results/completed-comparison';out.mkdir(exist_ok=True)
paths=[root/'results/attention-skew/b16-baseline.json', root/'results/feedback-20261104/feedback-analysis/attention-skew-gate.json',root/'results/congestion-20261104/congestion-analysis/attention-skew-gate.json']
names=['Original','Feedback-only','Congestion-aware']
colors=['#666666','#ca7029','#087e8b']
fig,axes=plt.subplots(1,3,figsize=(14,8),sharex=True,sharey=True)
rows=[]
for ax,p,name,color in zip(axes,paths,names,colors):
 d=json.loads(p.read_text());es=d['engines'];dur=[e['duration'] for e in es];skew=100*(max(dur)-min(dur))/statistics.median(dur)
 for e in es: ax.plot([e['first']/1000,e['last']/1000],[e['rank']]*2,color=color,lw=2)
 ax.set_title(f'{name}\n{d["cycles"]:,} cycles · skew {skew:.2f}%');ax.set_xlabel('Execution cycles (thousands)');ax.grid(alpha=.2)
 rows.append({'placement':name,'cycles':d['cycles'],'kv_window_skew_pct':skew,'min_window':min(dur),'max_window':max(dur),'median_window':statistics.median(dur),'kv_reads':sum(e['reads'] for e in es),'slow_ranks_over_180k':[e['rank'] for e in es if e['duration']>180000]})
axes[0].set_ylabel('Chiplet / engine rank');axes[0].invert_yaxis()
fig.suptitle('BS16 · ISL131072 · 8×8 · grid_n=4\nAccepted KV-read windows; not compute retirement',fontsize=14)
fig.tight_layout();fig.savefig(out/'kv-windows.png',dpi=170);fig.savefig(out/'kv-windows.pdf')
(out/'comparison.json').write_text(json.dumps(rows,indent=2)+'\n')
print(json.dumps(rows,indent=2))
