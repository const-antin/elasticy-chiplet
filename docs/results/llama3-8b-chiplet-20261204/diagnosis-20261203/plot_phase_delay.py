from pathlib import Path
import json,shutil
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
D=Path(__file__).resolve().parent
A=Path('/Users/hossfeld/Documents/ChatGPT/Elasticy-Chiplet Paper/outputs/llama-placed-scan-scaling/diagnosis-20261203')
rows=json.loads((D/'phase-milestones.json').read_text())
fig,axs=plt.subplots(1,2,figsize=(14,7),layout='constrained')
for ax,n in zip(axs,[64,128]):
 r=[v for v in rows if v['chiplets']==n];y=np.arange(len(r));a=np.array([v['ooc_last_input_event'] for v in r])/1000;b=np.array([v['placed_last_input_event'] for v in r])/1000
 ax.hlines(y,a,b,color='#bfc7cf',lw=3);ax.scatter(a,y,color='#238b8d',label='Out of context',s=35,zorder=3);ax.scatter(b,y,color='#d65a31',label='Placed fabric',s=35,zorder=3)
 ax.set_yticks(y,[v['phase'].replace('_',' ').title().replace('Mlp','MLP').replace('Qkv','QKV').replace('Rope','RoPE') for v in r]);ax.invert_yaxis();ax.set_xlabel('Last accepted input event in phase (µs at 1 GHz)');ax.set_title(f'{n} chiplets');ax.grid(axis='x',alpha=.2);ax.legend(loc='upper right');ax.set_xlim(0,27)
fig.suptitle('Llama 3-8B layer · BS=1 · ISL=8192 · OSL=1\nWhere the placed dependency path falls behind',fontsize=15)
fig.supxlabel('These are observed input-event milestones, not isolated phase runtimes.\nOOC: separate operator PMUs, 1-cycle channels. Placed: shared PMUs, 10 ns chiplet hops.',fontsize=10)
for ext in ['png','pdf','svg']:fig.savefig(A/f'phase-delay.{ext}',dpi=160)
if D!=A:shutil.copy2(D/'phase-milestones.json',A/'phase-milestones.json')
