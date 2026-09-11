from pathlib import Path
import json
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
O=Path(__file__).resolve().parent
stores=json.loads((O/'store-accounting.json').read_text());reads=json.loads((O/'read-accounting.json').read_text())
order=[(n,l) for n in [1,2,4,8] for l in [2,20]]
colors={'work':'#2688b5','credit':'#a4b6c2','input':'#ccd5dc','cooldown':'#e8bc58','token':'#77b4aa','free':'#df8c63','unlink':'#b57798','handoff':'#dc8a32','missing':'#a4b6c2','accept':'#e4bb79','end':'#ccd5dc'}
fig,axs=plt.subplots(2,1,figsize=(11,8.5),sharex=True,layout='constrained')
for ax,data,kind in zip(axs,[stores,reads],['Stores','Reads']):
 d={(x['N'],x['limit']):x for x in data};bottom=np.zeros(len(order))
 groups=([('Data accepted',['stored'],'work'),('Logical credit',['logical_credit'],'credit'),('Input/front end',['input_not_available','input_presentation'],'input'),('Chunk cooldown',['emit_cooldown'],'cooldown'),('Token output occupied',['token_output_pending'],'token'),('Deallocation',['deallocation'],'free'),('Eviction-list removal',['eviction_list_remove'],'unlink')] if kind=='Stores' else [('Read issued',['issued'],'work'),('Next reference missing',['next_reference_not_available'],'missing'),('Reference acceptance',['reference_acceptance_cycle'],'accept'),('Queued-reference handoff',['queued_reference_handoff'],'handoff'),('End-token priority',['data_end_token_priority'],'end')])
 for label,keys,col in groups:
  values=np.array([sum(d[k]['counts'].get(a,0) for a in keys)/(32*k[0]) for k in order]);ax.bar(range(len(order)),values,bottom=bottom,label=label,color=colors[col],width=.68);bottom+=values
 ax.axhline(1,color='#617d8b',ls=':',lw=1.2);ax.set_ylabel('Cycles per tile');ax.set_title(kind+' — accepted hardware, small fabric',loc='left',fontsize=12);ax.grid(axis='y',alpha=.16);ax.set_axisbelow(True);ax.legend(ncol=3,fontsize=8,loc='upper right');ax.spines[['top','right']].set_visible(False)
 for i,y in enumerate(bottom):ax.text(i,y+.055,f'{y:.2f}',ha='center',fontsize=9,color='#344b59')
 ax.set_ylim(0,max(bottom)+.7)
axs[-1].set_xticks(range(len(order)),[f'N={n}\nlimit {l}' for n,l in order]);fig.suptitle('Where short-stream cycles go',fontsize=16,color='#284a60')
fig.supxlabel('Inclusive PMU-interface windows; categories partition each window.\nStore windows differ from the throughput PDF’s upstream input windows.',fontsize=9,color='#617d8b')
fig.savefig(O/'short-stream-profile.pdf');fig.savefig(O/'short-stream-profile.png',dpi=160)
