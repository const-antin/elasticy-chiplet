import json
from pathlib import Path
import argparse
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
from matplotlib.patches import Patch
p=argparse.ArgumentParser();p.add_argument('--data',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
colors=['#4878b8','#9bb8df','#1b9e77','#8a63b8','#e4a338','#d45d50','#775c50','#9ca3af']
labels=['QKV projection','Query assembly','Local attention (includes merge when overlapped)','Attention merge / normalization','Output projection / router','Expert FFN / mixture','Final residual','Metadata']
plt.rcParams.update({'font.family':'DejaVu Sans','font.size':10,'axes.spines.top':False,'axes.spines.right':False,'axes.titleweight':'bold','savefig.facecolor':'white'})
data={(b,o):json.loads((a.data/f'b{b}-{o}.json').read_text()) for b in [2,4,8,16] for o in ['baseline','overlap']}
def panel(ax,b,o,xmax):
 d=data[b,o]; x=np.array(d['bins']); width=np.diff(x); c=np.array(d['phase_read_counts']); y=c/(64*width)*100; lo=np.zeros(len(width)); xx=x/1000
 for vals,col in zip(y,colors):
  hi=lo+vals;ax.fill_between(xx,np.r_[lo,lo[-1]],np.r_[hi,hi[-1]],step='post',color=col,linewidth=0);lo=hi
 ax.axhline(100,color='#444',ls=':',lw=1); ax.axhline(d['mean_utilization']*100,color='#182431',ls='--',lw=1)
 ax.set_ylim(0,108);ax.set_xlim(0,xmax/1000);ax.set_yticks([0,25,50,75,100]);ax.grid(axis='y',alpha=.17);ax.set_axisbelow(True)
 ax.set_title(f"BS={b} · {'Baseline' if o=='baseline' else 'Overlapped merge'}\n{d['execution_cycles']:,} cycles · mean {100*d['mean_utilization']:.2f}%",loc='left',fontsize=11)
 ax.set_xlabel('Execution cycles (thousands)');ax.set_ylabel('Read bandwidth utilization (%)')
 ax.axvline(d['execution_cycles']/1000,color='#182431',lw=.7,alpha=.5)
handles=[Patch(color=c,label=l) for c,l in zip(colors,labels)]
fig,axes=plt.subplots(4,2,figsize=(16,15))
for i,b in enumerate([2,4,8,16]):
 xmax=max(data[b,o]['execution_cycles'] for o in ['baseline','overlap'])*1.025
 for j,o in enumerate(['baseline','overlap']):panel(axes[i,j],b,o,xmax)
fig.suptitle('Full-layer memory bandwidth over time',x=.06,ha='left',fontsize=23,fontweight='bold',y=.985)
fig.text(.06,.955,'8×8 chiplets · grid_n=4 · BS=2/4/8/16 · ISL=128K global attention · C=8 · BW=1 · hop latency=1',fontsize=12)
fig.legend(handles=handles,loc='lower center',bbox_to_anchor=(.5,.035),ncol=3,frameon=False,fontsize=10)
fig.text(.06,.018,'256-cycle bins; dashed line = full-run mean. Matching time axes within each batch pair; time ranges differ between rows.',fontsize=10)
fig.text(.06,.003,'Accepted read credits / (64 × cycles). Padding + metadata included, writes excluded. Phase colors show reader ownership; scalar-1 BSV timing, not BF16 byte bandwidth.',fontsize=9)
fig.subplots_adjust(left=.065,right=.98,top=.925,bottom=.13,hspace=.53,wspace=.18)
for ext in ['png','svg','pdf']:fig.savefig(a.out/f'all-batches-mbu.{ext}',dpi=150)
plt.close(fig)
for b in [2,4,8,16]:
 fig,axes=plt.subplots(2,1,figsize=(14,8));xmax=max(data[b,o]['execution_cycles'] for o in ['baseline','overlap'])*1.025
 for ax,o in zip(axes,['baseline','overlap']):panel(ax,b,o,xmax)
 fig.suptitle(f'BS={b} · Full-layer read bandwidth',x=.08,ha='left',fontsize=19,fontweight='bold')
 fig.legend(handles=handles,loc='lower center',bbox_to_anchor=(.5,.025),ncol=3,fontsize=8,frameon=False)
 fig.text(.08,.01,'8×8 · ISL=128K · 256-cycle bins · 100% = 64 read credits/cycle · phase ownership, not compute activity',fontsize=9)
 fig.subplots_adjust(left=.08,right=.98,top=.87,bottom=.18,hspace=.55)
 fig.savefig(a.out/f'b{b}-mbu.png',dpi=150);plt.close(fig)
print(json.dumps({f'b{b}-{o}':round(data[b,o]['mean_utilization']*100,3) for b,o in data}))
