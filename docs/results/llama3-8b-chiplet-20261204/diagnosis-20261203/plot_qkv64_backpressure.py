from pathlib import Path
import json,gzip
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
D=Path(__file__).resolve().parent
A=Path('/Users/hossfeld/Documents/ChatGPT/Elasticy-Chiplet Paper/outputs/llama-placed-scan-scaling/diagnosis-20261203')
g=json.loads((D/'groups-64.json').read_text());p=json.load(gzip.open(D/'ports-64.json.gz','rt'))['ports']
fig,axs=plt.subplots(1,2,figsize=(13,6.5));evidence=[]
series=[[(1627,0,'Reassemble G1627: input A','#0072b2'),(1627,1,'Reassemble G1627: input B','#d55e00'),(1620,0,'Shared B broadcast G1620: input','#009e73')],[(1636,0,'Promote G1636: input','#6d5ab5'),(4298,0,'QKV matmul G4298: activation input','#0072b2')]]
for ax,items in zip(axs,series):
 for gid,port,label,color in items:
  ts=p[g[str(gid)]['key']+','+str(port)][0];ii=(ts[-1]-ts[0])/(len(ts)-1)
  ax.step([t/1000 for t in ts],range(1,len(ts)+1),where='post',label=f'{label}\nobserved II {ii:.2f}',color=color)
  evidence.append({'group':gid,'port':port,'count':len(ts),'first':ts[0],'last':ts[-1],'mean_observed_ii':ii,'max_gap':max(b-a for a,b in zip(ts,ts[1:])),'events':ts})
 ax.set(xlabel='Time from start signal (µs at 1 GHz)',ylabel='Accepted data tiles');ax.grid(alpha=.17);ax.legend(fontsize=8,loc='upper center',bbox_to_anchor=(.5,-.2))
ooc=next(x for x in json.loads((D/'qkv64-ooc.json').read_text()) if x['id']==26418)['events'][0][:-1]
assert len(ooc)==256
axs[1].step([t/1000 for t in ooc],range(1,len(ooc)+1),where='post',color='#6d5ab5',ls='--',label='Same Promote input in OOC\n1-cycle channels, independent operators')
axs[1].legend(fontsize=8,loc='upper center',bbox_to_anchor=(.5,-.2))
axs[0].axvspan(1.630,2.250,color='#d55e00',alpha=.1);axs[0].annotate('620-cycle input-B gap\nwhile A is still arriving',xy=(1.95,4),xytext=(1.65,75),arrowprops={'arrowstyle':'->'},fontsize=10)
axs[0].set_title('Blockwise A/B reassembly stalls a shared broadcast');axs[1].set_title('The activation-distribution tail reaches QKV')
fig.suptitle('Llama 3-8B · 64 chiplets · BS=1 · ISL=8192 · OSL=1\nPlaced 10 ns-hop fabric: observed QKV dependency path')
fig.text(.5,.015,'Input events include buffering and backpressure; observed II is not intrinsic operator latency.\nThe traces locate the blocked path, but do not isolate every router from downstream readiness.',ha='center',fontsize=9)
fig.tight_layout(rect=(0,.15,1,.9))
for ext in ['png','pdf','svg']:fig.savefig(A/f'qkv64-backpressure.{ext}',dpi=170)
(A/'qkv64-backpressure.json').write_text(json.dumps(evidence,indent=2))
