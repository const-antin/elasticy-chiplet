from pathlib import Path
import json,gzip,hashlib
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
D=Path(__file__).resolve().parent
O=Path('/Users/hossfeld/Documents/ChatGPT/Elasticy-Chiplet Paper/outputs/llama-placed-scan-scaling/diagnosis-20261203');O.mkdir(parents=True,exist_ok=True)
fig,axs=plt.subplots(2,2,figsize=(13,7.7),gridspec_kw={'width_ratios':[1.15,1]})
series=[(128,'128-chiplet attention scan',744,22082,22083,1,32,8),(64,'64-chiplet MLP gate/up',156,12868,12869,2,256,7)]
proof=[]
for row,(n,title,node,src,dst,port,tiles,repeats) in enumerate(series):
 groups=json.loads((D/f'groups-{n}.json').read_text());ports=json.load(gzip.open(D/f'ports-{n}.json.gz','rt'))['ports']
 a=groups[str(src)];b=groups[str(dst)];inp=ports[a['key']+',0'][0];out=ports[b['key']+','+str(port)][0]
 if n==128:states=json.loads((D/'scan-storage-128.json').read_text())['sram'];states=[dict(d,cycle=d['execution_cycle']) for d in states]
 else:states=[d for d in json.loads((D/f'sram-{n}-{node}.json').read_text()) if d['type']=='ASYNC_SRAM']
 times=[int(d['cycle'])/1000 for d in states];occupied=[int(d['write'])-int(d['released']) for d in states]
 ax=axs[row,0];ax.step(times,occupied,where='post',color='#377eb8',lw=1.8,label='Live prefetched tiles')
 ax.axhline(1024,color='black',ls='--',lw=1,label='Shared PMU capacity: 1,024 tiles')
 ax.axvspan(inp[0]/1000,inp[-1]/1000,color='#e69f00',alpha=.18,label='Reusable operand arrives')
 ax.set(xlim=(0,10.5 if n==128 else 20),ylim=(0,1120),ylabel='Live FIFO tiles',title=title+' — shared SRAM')
 ax.legend(loc='lower right',fontsize=8);ax.grid(alpha=.15)
 ax=axs[row,1];ax.step([x/1000 for x in inp],range(1,len(inp)+1),where='post',color='#e69f00',label=f'Buffer input ({len(inp)} tiles)')
 ax.step([x/1000 for x in out],range(1,len(out)+1),where='post',color='#009e73',label=f'Matmul operand ({len(out)} tiles)')
 ii=(out[-1]-out[0])/(len(out)-1)
 ax.set(title=f'{tiles} reusable tiles → neighbor PMU; {repeats}× replay',ylabel='Cumulative accepted data tiles')
 ax.text(.04,.95,f'Mean observed operand II = {ii:.2f} cycles\nNo off-chip spill or reload',transform=ax.transAxes,va='top',fontsize=9)
 ax.legend(loc='lower right',fontsize=8);ax.grid(alpha=.15)
 proof.append(dict(chiplets=n,buffer_group=src,consumer_group=dst,consumer_port=port,input_tiles=len(inp),input_first=inp[0],input_last=inp[-1],replayed_tiles=len(out),operand_first=out[0],operand_last=out[-1],observed_operand_ii=ii,neighbor_stores=tiles))
for ax in axs.flat:ax.set_xlabel('Time from start signal (µs at 1 GHz)')
fig.suptitle('Llama 3–8B layer · BS=1 · ISL=8192 · OSL=1\nFuture prefetch occupies SRAM needed by earlier reusable operands',fontsize=14)
fig.text(.5,.012,'Hardware trace: accepted input events; observed II includes backpressure. Neighbor PMU remains on-chip. Mock tensor payload.',ha='center',fontsize=9)
fig.tight_layout(rect=(0,.03,1,.91))
for ext in ['png','pdf','svg']:fig.savefig(O/('prefetch-reuse-contention.'+ext),dpi=170)
(O/'bottleneck-evidence.json').write_text(json.dumps(proof,indent=2)+'\n')
print(O/'prefetch-reuse-contention.png')
