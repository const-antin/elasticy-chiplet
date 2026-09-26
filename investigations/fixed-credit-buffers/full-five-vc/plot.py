"""Plot measured throughput over the full execution, including startup and tail."""
from pathlib import Path
import os,json
os.environ.setdefault('MPLCONFIGDIR','/tmp/flashdecode-matplotlib')
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
here=Path(__file__).resolve().parent;a=json.loads((here/'results.json').read_text());bins=a['timeline_1000_cycles']
fig,(ax,bx)=plt.subplots(2,1,figsize=(10,7),gridspec_kw={'height_ratios':[2,1]},layout='constrained')
for fid,color in [('104','#2563eb'),('120','#e87924')]:
 ax.step([b['start'] for b in bins],[b['counts'][fid]/1000 for b in bins],where='post',label=f'Reader {fid}',color=color,lw=1.4)
ax.axhline(1,color='black',ls='--',lw=1,label='One tile/cycle interface limit')
ax.axvspan(10000,15000,color='#86efac',alpha=.3,label='Original measured window')
ax.axvline(a['report']['global_done_cycle'],color='#6b7280',ls=':',label='Global done')
ax.set(xlabel='Hardware cycle',ylabel='KV tiles / cycle / reader',ylim=(0,1.08),title='Five-VC FlashDecode: full execution (1,000-cycle bins)');ax.legend(loc='lower center',ncol=2,fontsize=8);ax.grid(alpha=.15)
values=[a['roofline']['whole_job_interface_efficiency'],a['common_reader_output_span']['mean_tiles_per_cycle'],sum(r['rates']['output'] for r in a['busy_window']['readers'])/2]
labels=['Whole execution','Common KV output span','Original busy window']
bx.barh(labels,values,color=['#64748b','#2563eb','#16a34a'])
for i,v in enumerate(values):bx.text(v+.01,i,f'{v:.4f}',va='center')
bx.axvline(1,color='black',ls='--',lw=1);bx.set(xlim=(0,1.1),xlabel='Mean tiles / cycle / reader');bx.grid(axis='x',alpha=.15)
fig.suptitle('C16 · all sequence lengths 128 · 65,536 tiles per reader\nMocked tensor arithmetic; simulated throughput, not physical FLOP/s',fontsize=12)
fig.savefig(here/'throughput.png',dpi=170);fig.savefig(here/'throughput.pdf');print(here/'throughput.png')
