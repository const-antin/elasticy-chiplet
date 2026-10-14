import argparse,json,re,collections
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
parser=argparse.ArgumentParser(description='Plot accepted KV reads and output writes from bounded-attention Bluesim logs.')
parser.add_argument('--out',type=Path,required=True);parser.add_argument('--run',type=Path,required=True);parser.add_argument('--output',type=Path,required=True)
parser.add_argument('--bin-cycles',type=int,default=128)
parser.add_argument('--roofline',type=float,default=64)
args=parser.parse_args();p=args.out;r=args.run
m=json.loads((p/'step/bounded_spatial_attention_manifest.json').read_text())
report=json.loads((r/'report.json').read_text());start=report['start_cycle'];duration=report['execution_cycles'];bins=np.append(np.arange(0,duration,args.bin_cycles),duration)
kv={e['node_id'] for e in m['readers'] if e['category']=='kv_read'};reads=[];outs=[]
for f in r.glob('chip_*.log'):
 for line in f.open():
  x=re.search(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+)',line)
  if x and int(x[2]) in kv:reads.append(int(x[1])-start)
  x=re.search(r'\[AW_TRACE CC:(\d+)',line)
  if x:outs.append(int(x[1])-start)
fig,(ax,bt)=plt.subplots(2,1,figsize=(12,5.5),gridspec_kw={'height_ratios':[4,1]},sharex=True,layout='constrained')
widths=np.diff(bins)
bw=np.histogram(reads,bins)[0]/widths
mbu=100*bw/args.roofline
whole=100*len(reads)/(duration*args.roofline)
window=100*len(reads)/((max(reads)-min(reads)+1)*args.roofline)
ax.stairs(mbu,bins,fill=True,color='#287b9e',alpha=.85)
ax.axhline(whole,color='#b66b2e',ls='--',lw=1.5,label=f'Whole-attention average: {whole:.1f}%')
ax.set(ylabel='Aggregate KV memory bandwidth utilization (%)',title=f"Context {m['attention']['query_position']+1:,} · streaming attention · {m['attention']['chiplet_count']} chiplets · HP{m['attention']['head_parallel_degree']}/SP{m['attention']['sequence_parallel_degree']} · C={m['attention']['local_chunks']}",ylim=(0,max(100,max(mbu)*1.05)))
ax.grid(axis='y',alpha=.2)
ax.legend(loc='upper right',frameon=False)
ax.text(.985,.86,f'{len(reads):,} KV tiles · {duration:,} execution cycles\nRead-window average: {window:.1f}%\n100% = {args.roofline:g} tiles/cycle · {args.bin_cycles}-cycle bins',transform=ax.transAxes,ha='right',va='top',fontsize=10)
bt.broken_barh([(min(reads),max(reads)-min(reads)+1)],(1.1,.7),facecolors='#287b9e')
bt.broken_barh([(min(outs),max(outs)-min(outs)+1)],(.1,.7),facecolors='#db8c42')
bt.set(yticks=[.45,1.45],yticklabels=['Final outputs','KV reads'],xlabel='Cycles after start (configuration excluded)',xlim=(0,duration),ylim=(0,2));bt.grid(axis='x',alpha=.2)
fig.savefig(args.output,dpi=150)
print(json.dumps(dict(whole_attention_mbu_percent=whole,read_window_mbu_percent=window,peak_bin_mbu_percent=float(max(mbu)),bin_cycles=args.bin_cycles,kv_read_interval=[min(reads),max(reads)],output_write_interval=[min(outs),max(outs)])))
