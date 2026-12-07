#!/usr/bin/env python3
"""Plot the measured grid_n=2 PMU-memory-fabric capacity and IO intervals."""
import argparse,collections,hashlib,json,math,re
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
import numpy as np
ROOT=Path(__file__).resolve().parents[1]
def stats(t):
 if len(t)<2:return {'tiles':len(t)}
 d=np.diff(t)
 return {'tiles':len(t),'first_cycle':int(t[0]),'last_cycle':int(t[-1]),'mean_ii':float(d.mean()),'min_ii':int(d.min()),'max_ii':int(d.max()),'interval_counts':dict(sorted(collections.Counter(map(int,d)).items()))}
def main():
 ap=argparse.ArgumentParser();ap.add_argument('--out',type=Path,required=True);a=ap.parse_args();a.out.mkdir(parents=True,exist_ok=True)
 b=ROOT/'build-grid2';p=b/'grid2.log';s=p.read_text();prov=json.loads((b/'grid2-provenance.json').read_text())
 assert prov['log_sha256']==hashlib.sha256(p.read_bytes()).hexdigest()
 assert prov['sources']=={str(q.relative_to(ROOT/'elasticy')):hashlib.sha256(q.read_bytes()).hexdigest() for q in (ROOT/'elasticy/src').rglob('*') if q.is_file()}
 assert re.search(r'^PASS IO_PREFETCH_GRID2',s,re.M) and not re.search(r'^FAIL|^Error:|fatal',s,re.M|re.I)
 holds=re.findall(r'MIB_HOLD cycle=(\d+) a_reads=(\d+) b_reads=(\d+) c_reads=(\d+)',s);assert len(holds)==1
 hold,*counts=map(int,holds[0]);release=int(re.search(r'GRID_RELEASE cycle=(\d+)',s)[1]);cap=sum(counts)
 events={kind:{k:np.array([int(x) for x in re.findall(fr'DB_{kind} cycle=(\d+) config={k} index=\d+',s)],dtype=np.int64) for k in range(3)} for kind in ['READ','OUT']}
 reads=np.sort(np.concatenate(list(events['READ'].values())));outs=np.sort(np.concatenate(list(events['OUT'].values())))
 assert len(reads)==len(outs)==34816 and np.count_nonzero(reads<hold)==cap and np.count_nonzero(outs<hold)==0
 traffic=[json.loads(t) for t in re.findall(r'MEMORY_TRAFFIC (.*)',s)]
 assert len(traffic)==56
 for t in traffic:assert all(t[k]==0 for k in ['storage_spill_write_tiles','storage_reload_read_tiles','evictions','offchip_reads','offchip_writes'])
 ts=np.unique(np.concatenate(([0],reads,outs,[hold,release])))
 backlog=np.searchsorted(reads,ts,side='right')-np.searchsorted(outs,ts,side='right')
 peak=int(backlog.max());peak_cycle=int(ts[backlog.argmax()])
 result={'rate_plot_definition':'Accepted off-chip read requests and external output handshakes per cycle, averaged in fixed 256-cycle windows; maximum input 1 tile/cycle. Not SRAM write-commit timestamps.', 'ii_plot_definition':'256 cycles / transferred tiles in fixed 256-cycle windows; no-transfer windows have infinite II and are shaded.', 'scope':'Native grid_n=2 memory subsystem: all 28 PMUs, production neighbor endpoint/control-link topology and XY routers, full source IO-PSG; inactive compute pipelines omitted. External IO output handshakes terminate at the test sink. No HBM model.',
         'tile_bytes':512,'physical_pmus':28,'physical_tiles_per_pmu':1024,'installed_payload_mib':14,'capacity_plot_denominator_tiles':28672,'blocked_output_capacity_percent':100*cap/28672,'peak_outstanding_capacity_percent':100*peak/28672,'logical_page_slots':4096,'logical_tile_ceiling':32768,
         'accepted_tiles_at_hold':cap,'capacity_definition':'Cold-start allocation plateau with output blocked for at least 8192 cycles without another read; not proof that all grid SRAM is full.','peak_outstanding_tiles_during_stream':peak,'peak_outstanding_mib_during_stream':peak/2048,'peak_outstanding_cycle':peak_cycle,'effective_capacity_mib':cap/2048,'hold_cycle':hold,'release_cycle':release,'counts_at_hold':counts,
         'fill_total':stats(reads[reads<hold]),'fill_local_A':stats(events['READ'][0]),'fill_neighbor_B':stats(events['READ'][1][events['READ'][1]<hold]),
         'output_total':stats(outs),'output_by_context':{str(k):stats(events['OUT'][k]) for k in range(3)},
         'total_verified_payload_tiles':len(reads),'memory_traffic':traffic,'source_provenance':prov,'log_sha256':hashlib.sha256(p.read_bytes()).hexdigest()}
 (a.out/'grid2-results.json').write_text(json.dumps(result,indent=2)+'\n')
 plt.rcParams.update({'font.family':'DejaVu Sans','font.size':11,'axes.spines.top':False,'axes.spines.right':False})
 total_tiles=28*1024
 percent=lambda tiles:100*tiles/total_tiles
 fig,(ax,rate_ax)=plt.subplots(2,1,figsize=(12,8),sharex=True,gridspec_kw={'height_ratios':[1.3,1]})
 ts=np.unique(np.concatenate(([0],reads,outs,[hold,release])))
 backlog=np.searchsorted(reads,ts,side='right')-np.searchsorted(outs,ts,side='right')
 ax.step(ts/1000,percent(backlog),where='post',color='#008779',lw=1.7,label='Prefetched data awaiting the reader')
 ax.axhline(100,color='#809098',ls='--',lw=1,label='Total on-chip capacity: 14 MiB')
 ax.axvline(release/1000,color='#8b6b33',ls=':',label='Reader enabled')
 ax.scatter([hold/1000],[percent(cap)],color='#008779',zorder=4)
 ax.annotate(f'{percent(cap):.2f}% ({cap:,} tiles)\nCold start: reader blocked',xy=(hold/1000,percent(cap)),xytext=(15,22),textcoords='offset points',fontsize=10,arrowprops={'arrowstyle':'-','color':'#008779'})
 ax.scatter([peak_cycle/1000],[percent(peak)],color='#9c4268',zorder=4)
 ax.annotate(f'Concurrent fill/drain: peak {percent(peak):.2f}%',xy=(peak_cycle/1000,percent(peak)),xytext=(10,14),textcoords='offset points',fontsize=9,color='#9c4268')
 ax.set_xlabel('Simulation cycles [thousands]');ax.set_ylabel('% of total on-chip capacity used');ax.set_ylim(0,118);ax.grid(alpha=.18);ax.legend(frameon=True,facecolor='white',edgecolor='none',framealpha=.95,loc='upper right',fontsize=9)
 ax.set_title('Prefetch-PMU with a slow reader',loc='left',fontweight='bold',fontsize=16)
 edges=np.arange(0,int(outs[-1])+512,256)
 assert np.all(np.diff(reads)>=1), 'Input exceeds one tile per cycle'
 for t,color,label in [(reads,'#266aa0','Prefetch input (accepted read requests)'),(outs,'#9c4268','Reader output')]:
  rates=np.histogram(t,bins=edges)[0]/256.0
  rate_ax.stairs(rates,edges/1000,color=color,lw=1.25,label=label)
 rate_ax.axhline(1,color='#4b555a',ls='--',lw=1,label='Maximum input: 1 tile/cycle')
 rate_ax.axvline(release/1000,color='#8b6b33',ls=':',lw=1)
 rate_ax.set_ylim(0,1.16);rate_ax.set_yticks([0,.25,.5,.75,1])
 rate_ax.set_ylabel('Tiles / cycle');rate_ax.set_xlabel('Simulation cycles [thousands]')
 rate_ax.set_title('Prefetch input and slow-reader output',loc='left',fontsize=12)
 rate_ax.grid(alpha=.18);rate_ax.legend(loc='upper right',fontsize=8,framealpha=.95)
 ax.set_xlabel('')
 fig.text(.01,.028,'Capacity: outstanding payload / 14 MiB installed SRAM. Rates: transfers per 256-cycle window; 1 tile = 512 bytes.',fontsize=9)
 fig.text(.01,.009,'Input counts read-request admissions, not SRAM write commits. 28 existing PMUs · No additional payload storage · 0 spill/reload',fontsize=9)
 fig.tight_layout(rect=[0,.05,1,1])
 for ext in ['png','svg','pdf']:fig.savefig(a.out/f'grid2-effective-capacity.{ext}',dpi=180)
 fig,axs=plt.subplots(2,1,figsize=(12,7),sharex=True)
 colors={'READ':'#266aa0','OUT':'#9c4268'}
 for ax,kind,title in zip(axs,['READ','OUT'],['Off-chip → prefetch: input II','PMU → reader: output II']):
  t=reads if kind=='READ' else outs
  edges=np.arange(0,int(outs[-1])+512,256)
  counts=np.histogram(t,bins=edges)[0]
  values=np.full(len(counts),np.nan,dtype=float)
  np.divide(256.0,counts,out=values,where=counts>0)
  mids=(edges[:-1]+128)/1000
  ax.step(mids,values,where='mid',color=colors[kind],lw=1.3,label='256 cycles / transferred tiles')
  empty=(counts==0)&(edges[:-1]>=t[0])&(edges[1:]<=t[-1])
  starts=np.where(empty & ~np.r_[False,empty[:-1]])[0]
  ends=np.where(empty & ~np.r_[empty[1:],False])[0]
  for j,(lo,hi) in enumerate(zip(starts,ends)):
   ax.axvspan(edges[lo]/1000,edges[hi+1]/1000,color='#aab3ba',alpha=.22,label='No transfers' if j==0 else None)
  if kind=='READ':
   ax.axvline(t[-1]/1000,color=colors[kind],ls=':',lw=.8)
   ax.text(t[-1]/1000+1.5,1.1,'Input complete',color=colors[kind],fontsize=9)
  ax.axhline(1,color='#4b555a',ls='--',lw=.9,label='II=1');ax.axvline(release/1000,color='#8b6b33',ls=':',label='Reader enabled')
  ax.set_yscale('log',base=2);ax.set_ylabel('Cycles / tile');ax.set_title(title,loc='left',fontsize=12);ax.grid(alpha=.2);ax.legend(frameon=True,facecolor='white',edgecolor='none',framealpha=.95,fontsize=8,loc='upper right')
 axs[1].set_xlabel('Simulation cycles [thousands]')
 fig.suptitle('Prefetch-PMU with a slow reader',fontweight='bold',fontsize=16)
 fig.text(.01,.015,'Effective II in 256-cycle windows. Gray: no transfers (infinite II). The reader is initially blocked.',fontsize=9)
 fig.tight_layout(rect=[0,.045,1,.96])
 for ext in ['png','svg','pdf']:fig.savefig(a.out/f'grid2-ii.{ext}',dpi=180)
 print(json.dumps({k:v for k,v in result.items() if k not in ['memory_traffic','source_provenance']},indent=2))
if __name__=='__main__':main()
