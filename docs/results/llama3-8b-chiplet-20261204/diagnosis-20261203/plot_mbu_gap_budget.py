from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
A=Path('/Users/hossfeld/Documents/ChatGPT/Elasticy-Chiplet Paper/outputs/llama-placed-scan-scaling/diagnosis-20261203')
counts=np.array([[922720,224785,272078,3521],[922720,830907,1513463,6766]],dtype=float)
p=counts/counts.sum(axis=1)[:,None]*100
fig,ax=plt.subplots(figsize=(11,5.6));left=np.zeros(2)
labels=['Read admitted','Pending reads: PMU pressure','All assigned reads already finished','Read-credit contention'];colors=['#178b79','#df9426','#a5acb5','#6d5ab5']
for k,(label,color) in enumerate(zip(labels,colors)):
 ax.barh([1,0],p[:,k],left=left,color=color,label=label,height=.5)
 if k<3:
  for row,y in enumerate([1,0]):ax.text(left[row]+p[row,k]/2,y,f'{p[row,k]:.2f}%',ha='center',va='center',color='white' if k==0 else '#14202b',fontweight='bold')
 left+=p[:,k]
ax.set_yticks([1,0],['64 chiplets\n22,236 cycles','128 chiplets\n25,577 cycles']);ax.set_xlim(0,100);ax.set_xlabel('Share of chiplet × execution cycles (%)');ax.set_title('Llama 3-8B layer · BS=1 · ISL=8192 · OSL=1\nPlaced fabric: where end-to-end read utilization is lost');ax.legend(loc='upper center',bbox_to_anchor=(.5,-.22),ncol=2,frameon=False);ax.spines[['top','right']].set_visible(False)
fig.text(.5,.015,'1 read tile/chiplet/cycle · 10 ns chiplet hops · PMU pressure includes live non-FIFO storage\nNo remaining reads is a compute/transport tail, not missing prefetch of outstanding work.',ha='center',fontsize=9)
fig.subplots_adjust(left=.16,right=.98,top=.84,bottom=.29)
for ext in ['png','svg','pdf']:fig.savefig(A/f'mbu-gap-budget.{ext}',dpi=170,bbox_inches='tight')
