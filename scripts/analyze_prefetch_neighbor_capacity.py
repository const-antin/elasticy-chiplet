#!/usr/bin/env python3
"""Summarize measured native IO-PSG capacity and request/output timing."""
import argparse, collections, hashlib, json, re
from pathlib import Path
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
ROOT=Path(__file__).resolve().parents[1]
def summarize(cs):
 if len(cs)<2:return {'tiles':len(cs)}
 ds=[b-a for a,b in zip(cs,cs[1:])]
 return {'tiles':len(cs),'first_cycle':cs[0],'last_cycle':cs[-1],
         'mean_ii':sum(ds)/len(ds),'min_ii':min(ds),'max_ii':max(ds),
         'interval_histogram':dict(sorted(collections.Counter(ds).items()))}
def read(name):
 p=ROOT/'build'/f'{name}.log';s=p.read_text()
 provenance=json.loads((ROOT/'build'/f'{name}-provenance.json').read_text())
 assert provenance['log_sha256']==hashlib.sha256(p.read_bytes()).hexdigest()
 assert all(hashlib.sha256((ROOT/'elasticy'/rel).read_bytes()).hexdigest()==h for rel,h in provenance['sources'].items())
 assert re.search(r'^PASS',s,re.M) and not re.search(r'^FAIL|^Error:|fatal',s,re.M|re.I)
 points={kind:{k:[int(c) for c in re.findall(fr'DB_{kind} cycle=(\d+) config={k} index=\d+',s)] for k in range(3)} for kind in ['READ','OUT']}
 hold=re.search(r'MIB_HOLD cycle=(\d+) a_reads=(\d+) b_reads=(\d+) c_reads=(\d+)',s)
 assert hold
 hold_cycle,*counts=map(int,hold.groups());n=sum(counts)
 assert sum(len([c for c in points['OUT'][k] if c<hold_cycle]) for k in range(3))==0
 assert counts==[len([c for c in points['READ'][k] if c<hold_cycle]) for k in range(3)]
 traffic=[json.loads(x) for x in re.findall(r'MEMORY_TRAFFIC (.*)',s)]
 for t in traffic:
  assert all(t[x]==0 for x in ['storage_spill_write_tiles','storage_reload_read_tiles','evictions','offchip_reads','offchip_writes'])
 result={'log':str(p),'log_sha256':hashlib.sha256(p.read_bytes()).hexdigest(),
         'hold_cycle':hold_cycle,'release_cycle':30000,'accepted_tiles_at_hold':n,'accepted_payload_bytes_at_hold':n*512,
         'hold_counts':counts,'all_input':{str(k):summarize(points['READ'][k]) for k in range(3)},'fill':{str(k):summarize([c for c in points['READ'][k] if c<hold_cycle]) for k in range(3)},
         'output':{str(k):summarize(points['OUT'][k]) for k in range(3)},
         'total_requests':sum(map(len,points['READ'].values())),'total_outputs':sum(map(len,points['OUT'].values())),
         'memory_traffic_snapshots':traffic,
         'state_transitions':[{'cycle':int(c),'config':int(k),'event':e} for c,k,e in re.findall(r'DB_STATE cycle=(\d+) config=(\d+) event=(\w+)',s)]}
 assert result['total_requests']==result['total_outputs']
 return result,points

def main():
 ap=argparse.ArgumentParser();ap.add_argument('--out',type=Path,required=True);a=ap.parse_args();a.out.mkdir(parents=True,exist_ok=True)
 names=['local','one-neighbor','two-neighbors'];labels=['Nur lokale PMU','+ 1 Nachbar-PMU','+ 2 Nachbar-PMUs']
 results={};points={}
 for name in names:results[name],points[name]=read(name)
 (a.out/'results.json').write_text(json.dumps({'definition':'Accepted native 512-byte tiles with external output blocked; includes existing shallow pipeline storage, not additional RAM. Full test uses unchanged SRAM and direct one-message/cycle neighbor links.','cases':results},indent=2)+'\n')
 plt.rcParams.update({'font.family':'DejaVu Sans','font.size':11,'axes.spines.top':False,'axes.spines.right':False})
 fig,axs=plt.subplots(1,2,figsize=(13,4.5),gridspec_kw={'width_ratios':[1,1.7]})
 colors=['#35647c','#008779','#a05e28']
 caps=[results[n]['accepted_payload_bytes_at_hold']/1024 for n in names]
 axs[0].bar(labels,caps,color=colors,width=.6)
 for i,v in enumerate(caps):axs[0].text(i,v+18,f'{int(v):,} KiB\n{results[names[i]]["accepted_tiles_at_hold"]:,} Tiles',ha='center',fontsize=10)
 axs[0].set_ylim(0,max(caps)*1.2);axs[0].set_ylabel('Effektive Prefetch-Kapazität [KiB]');axs[0].tick_params(axis='x',labelsize=9)
 for name,label,color in zip(names,labels,colors):
  cs=sorted(c for k in range(3) for c in points[name]['READ'][k] if c<29000)
  xs=[0]+cs+[6000];ys=[0]+[i*.5 for i in range(1,len(cs)+1)]+[len(cs)*.5]
  axs[1].step(xs,ys,where='post',label=label,color=color,lw=1.8)
 axs[1].set_xlim(0,6000);axs[1].set_xlabel('Simulationszyklus');axs[1].set_ylabel('Angenommene Daten [KiB]');axs[1].legend(frameon=False);axs[1].grid(alpha=.2)
 fig.suptitle('Effective prefetch capacity accessible from one IO-unit',fontweight='bold')
 fig.text(.5,.01,'Native Bluesim • 512 Byte/Tile • 1024 Tiles SRAM je PMU • Ausgabe bis Zyklus 30.000 blockiert • 0 Spill/Reload',ha='center',fontsize=9)
 fig.tight_layout(rect=[0,.05,1,.94])
 for ext in ['png','svg','pdf']:fig.savefig(a.out/f'capacity.{ext}',dpi=180)
 fig,axs=plt.subplots(3,1,figsize=(12,8),sharex=True)
 for ax,name,label,color in zip(axs,names,labels,colors):
  for kind,style,lab in [('READ','-','Off-chip → Prefetch'),('OUT','--','IO-Ausgabe')]:
   cs=sorted(c for k in range(3) for c in points[name][kind][k]);ax.step(cs,[(i+1)*.5 for i in range(len(cs))],where='post',ls=style,color=color,label=lab)
  ax.axvspan(0,30000,color='grey',alpha=.08);ax.set_title(label,loc='left',fontsize=11);ax.set_ylabel('KiB kumulativ');ax.grid(alpha=.2);ax.legend(frameon=False,loc='upper left',fontsize=9)
 axs[-1].set_xlabel('Simulationszyklus');fig.suptitle('Füllen, Rückstau und Entleeren — drei IO-Kontexte',fontweight='bold');fig.tight_layout()
 for ext in ['png','svg','pdf']:fig.savefig(a.out/f'fill-and-drain.{ext}',dpi=180)
 print(json.dumps({n:{k:results[n][k] for k in ['accepted_tiles_at_hold','fill','total_outputs']} for n in names},indent=2))
if __name__=='__main__':main()
