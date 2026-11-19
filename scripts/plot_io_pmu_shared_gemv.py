#!/usr/bin/env python3
"""Measured response-port utilization and two folded GEMV timelines."""
import json
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
R=Path(__file__).resolve().parents[1]
report=json.loads((R/'elasticy/build/io-pmu-shared/gemv-results.json').read_text())
out=R/'elasticy/build/io-pmu-shared/plots';out.mkdir(parents=True,exist_ok=True)
plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'svg.fonttype':'none'})
fig,axes=plt.subplots(2,2,figsize=(13,7),layout='constrained',gridspec_kw={'height_ratios':[1.2,1]})
colors=['#2667a0','#db702e'];window=64
fig.suptitle('Zwei GEMV-Zeitpläne auf demselben MMU · 2×2-Fabric',fontsize=18,fontweight='bold')
for col,(key,label) in enumerate([('ideal','Idealer Speicherantworter'),('memory-stalls','Jeder fünfte Antworttakt gesperrt')]):
 c=report['cases'][key];reads=c['events']['reads'];writes=c['events']['writes'];end=c['last_output_cycle']
 bins=np.arange(0,end+window+1,window);widths=np.minimum(window,end+1-bins[:-1]);valid=widths>0
 ax=axes[0,col];bottom=np.zeros(len(bins)-1)
 for k in range(2):
  n=np.histogram([e['cycle'] for e in reads if e['config']==k],bins=bins)[0]
  util=n[valid]/widths[valid]*100
  ax.bar(bins[:-1][valid],util,width=widths[valid],bottom=bottom[valid],align='edge',color=colors[k],label=f'GEMV {"AB"[k]}: W + x')
  bottom[valid]+=util
 ax.axhline(100 if key=='ideal' else 80,color='#525b66',ls='--',lw=1,label='Angebotene Rate')
 ax.set(title=label,ylabel='Leseantworten / 1 Tile pro Takt (%)',ylim=(0,110),xlim=(0,end+1))
 ax.text(.98,.95,f"Lesefenster: {100*c['first_to_last_read_utilization']:.1f}%\nBis letztes Ergebnis: {100*c['first_read_to_last_output_utilization']:.1f}%",transform=ax.transAxes,ha='right',va='top',bbox=dict(facecolor='white',alpha=.9,edgecolor='none'))
 ax.legend(loc='lower left',fontsize=8,ncol=1,framealpha=.9)
 ax=axes[1,col]
 for k in range(2):
  for kind,offset in [('W',.3),('X',0)]:
   ts=[e['cycle'] for e in reads if e['config']==k and e['kind']==kind]
   ax.scatter(ts,[2-k+offset]*len(ts),s=3,color=colors[k],alpha=.8,marker='|')
  ts=[e['cycle'] for e in writes if e['config']==k]
  ax.scatter(ts,[.35-k*.35]*len(ts),s=16,color=colors[k],marker='|')
 ax.set(yticks=[2.3,2,1.3,1,.35,0],yticklabels=['A Matrix lesen','A Vektor lesen','B Matrix lesen','B Vektor lesen','A Ergebnisse','B Ergebnisse'],xlim=(0,end+1),ylim=(-.2,2.55),xlabel='Simulationstakt (Testbench-Zähler)')
 ax.set_title(f"B liest ab Takt {c['weight_b_first_response']:,}; letztes A-Ergebnis bei {c['gemv_a_last_write']:,}",fontsize=10,loc='left')
 for a in axes[:,col]:
  a.spines[['top','right']].set_visible(False);a.grid(axis='x',alpha=.15);a.set_axisbelow(True)
fig.text(.02,-.055,'Je GEMV: 512×1024 Matrix, 1 MiB Gewichte; IO-PMU je 512 KiB, ohne große Zusatz-FIFOs.\n'
 '64-Takt-Fenster; Nenner einschließlich letzter Teilfenster. Zeit-/Datenflusstest mit ALU-Platzhaltern; keine BF16-Numerik oder DRAM-Busmessung.',fontsize=10,color='#4b5563')
for ext in ('png','svg','pdf'):fig.savefig(out/f'io-pmu-folded-gemv.{ext}',dpi=160,bbox_inches='tight')
print(out/'io-pmu-folded-gemv.png')
