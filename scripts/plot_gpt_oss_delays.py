import json
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.ticker import FuncFormatter
import argparse
parser=argparse.ArgumentParser(description="Plot output of analyze_gpt_oss_delays.py")
parser.add_argument('--output-dir',type=Path,required=True)
p=parser.parse_args().output_dir.resolve();d=json.loads((p/'c8-delay-analysis.json').read_text());start=d['start'];end=d['execution']
names=[('projection','QKV + input preparation'),('local_attention','Local FlashDecode + KV prefetch'),('attention_merge_0','Global merge · level 1'),('attention_merge_1','Global merge · level 2'),('attention_merge_2','Global merge · level 3'),('attention_normalize','Sink + normalization'),('output_projection_router','Output proj. + residual / norm / router'),('experts','Expert FFN + mixture'),('residual','Final residual')]
fig=plt.figure(figsize=(15,13),facecolor='#f6f8fc');gs=fig.add_gridspec(4,1,height_ratios=[.85,2.4,1.3,2.1],hspace=.42);axes=[fig.add_subplot(gs[i])for i in range(4)]
fig.suptitle('Where the 40,202 execution cycles go',x=.23,y=.985,ha='left',fontsize=23,fontweight='bold',color='#17304b');fig.text(.23,.952,'Full GPT-OSS layer · BS=1 · context 2,048 · HP8/SP8 · C=8 · TP64/EP1',fontsize=11,color='#52657b')
a=axes[0];a.barh(0,9092,left=-9092,color='#9aa9bb',height=.6);a.barh(0,39481,color='#3c79b4',height=.6);a.barh(0,721,left=39481,color='#de9c41',height=.6)
a.text(-4546,0,'9,092\nsetup',ha='center',va='center',color='white',fontsize=10);a.text(18000,0,'39,481 cycles to final output End',ha='center',va='center',color='white',fontsize=11);a.annotate('721 drain',xy=(39841,0),xytext=(35500,.65),arrowprops=dict(arrowstyle='-',color='#926624'),fontsize=10);a.set_ylim(-.6,1);a.set_yticks([]);a.set_title('Initialization is outside the reported execution time',loc='left',fontsize=12)
a.set_xlim(-9092,41000)
# Phase-specific rates normalize to each row maximum, to expose activity without equating unlike operations.
a=axes[1];n=int(np.ceil(end/512));mat=[];tot=[]
for key,label in names:
 ph=d['phases']['graph_phase_'+key+'_placement.json'];v=np.array([ph['bins'].get(str(i),0)for i in range(n)],float);mat.append(v/max(v.max(),1));tot.append(ph['total'])
a.imshow(mat,aspect='auto',extent=(0,n*512,8.5,-.5),cmap='Blues',vmin=0,vmax=1,interpolation='nearest');a.set_yticks(range(9),[v for k,v in names],fontsize=10);a.set_title('Unit-input activity by phase · 512-cycle bins · intensity relative to each row’s peak',loc='left',fontsize=12)
a.set_xlim(0,41000)
# credits
ax=axes[2];s=d['credits'];ax.stairs([r['read_pct']for r in s],[s[0]['start']]+[r['end']for r in s],fill=True,color='#1a978f',alpha=.8);ax.axhline(100,ls='--',color='#789',lw=1);ax.set_ylim(0,108);ax.set_ylabel('Read-credit\nallocation (%)');ax.set_title('External memory demand is bursty · mean allocation 10.6% · peak bin 62.6%',loc='left',fontsize=12);ax.set_xlim(0,41000)
# queries
ax=axes[3]
for q in d['queries']:
 ts=np.array(q['times'])-start;ax.scatter(ts,np.full(len(ts),q['rank']),s=5,c=[plt.cm.tab10(q['rank']//8)],marker='|')
for y in np.arange(7.5,63,8):ax.axhline(y,color='#ccd5de',lw=.6)
ax.annotate('3,378 cycles with no next query tile\nat sequence receiver 43',xy=(24500-start,43),xytext=(1800,54),fontsize=10,arrowprops=dict(arrowstyle='->',color='#b05234'),color='#98472e')
ax.set_ylim(64,-1);ax.set_xlim(0,41000);ax.set_yticks([3.5+8*i for i in range(8)],[f'Head partition {i}'for i in range(8)],fontsize=10);ax.set_title('Actual query-tile arrivals at the 64 FlashDecode receivers',loc='left',fontsize=12)
for ax in axes:
 ax.set_facecolor('white');ax.spines[['top','right']].set_visible(False);ax.spines[['left','bottom']].set_color('#c7d0db');ax.tick_params(colors='#52657b');ax.xaxis.set_major_formatter(FuncFormatter(lambda x,pos:f'{x/1000:g}k'));ax.axvline(0,color='#738399',lw=.8)
axes[-1].set_xlabel('Cycles since execution start (configuration preload ends at 0)',fontsize=11)
fig.text(.23,.025,'Activity includes buffered/preloaded inputs; it is not compute occupancy or additive phase latency.\nMemory curve measures allocated credits, not consumed HBM bytes. Tensor payloads are synthetic; completion is verified.',fontsize=10,color='#52657b',linespacing=1.6)
fig.subplots_adjust(left=.23,right=.965,top=.91,bottom=.125);fig.savefig(p/'c8-delay-analysis.png',dpi=160);fig.savefig(p/'c8-delay-analysis.pdf');print(p/'c8-delay-analysis.png')
