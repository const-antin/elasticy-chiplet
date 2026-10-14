"""Plot accepted tensor reads by program phase, with observed fabric activity."""
import argparse
import json
import re
from pathlib import Path
import numpy as np
import matplotlib
matplotlib.use('Agg')
import matplotlib.pyplot as plt
from matplotlib.ticker import FuncFormatter

p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--out',type=Path,required=True)
p.add_argument('--run',type=Path,required=True)
p.add_argument('--output',type=Path,required=True)
p.add_argument('--bin-cycles',type=int,default=256)
p.add_argument('--target',type=float,help='Aggregate target; defaults to one tile/cycle per chiplet')
p.add_argument('--cached-data',type=Path)
a=p.parse_args();hw=a.out/'hwsim'
repro_path=hw/'reproduction-config.json'
read_cap=json.loads(repro_path.read_text()).get('local_memory_read_tiles_per_cycle') if repro_path.exists() else None
if read_cap is not None:
 runtime=json.loads((a.run/'runtime-config.json').read_text())
 for model_dir in {Path(n['model']).parent for n in runtime['nodes']}:
  assert json.loads((model_dir/'model.json').read_text())['local_memory_read_tiles_per_cycle']==read_cap
cap_note=(f'Read-credit refill: {read_cap}/cycle/chiplet; IO endpoints can spend prepaid credits in short bursts.'
          if read_cap is not None else 'The plotted target is a reference; instantaneous requests may exceed it.')
m=json.loads((a.out/'step/gpt_oss_layer_manifest.json').read_text())
r=json.loads((a.run/'report.json').read_text());start=r['start_cycle'];duration=r['execution_cycles']
if a.target is None:a.target=r['grid'][0]*r['grid'][1]
fp=m['flashdecode']['phase_groups']
contexts=[0,fp['local'],*fp['merge_levels'],fp['normalize'],fp['normalize']+1,20,21]
labels=['QKV projection','Local FlashDecode',*[f'Attention merge {i+1}' for i in range(len(fp['merge_levels']))],'Attention normalization','Output projection + router','Expert FFN + mixture','Final residual']
packing=json.loads((hw/'packing-final-details.json').read_text())
if any(g['context']==1 for g in packing) and 1 not in contexts:
 contexts.append(1);labels.append('Query assembly')
ordered=sorted(zip(contexts,labels));contexts=[c for c,_ in ordered];labels=[label for _,label in ordered]
assert len(contexts)==len(set(contexts))
phase_index={c:i for i,c in enumerate(contexts)}
group_phase={g['group']:phase_index[g['context']] for g in packing}
source=(hw/'graph/PackedConfigs.bsv').read_text();native={};readers={};all_readers=set()
for match in re.finditer(r'Reconfigurable\w+_Config config_(\d+) = (.*?)\n \};',source,re.S):
 gid=int(match[1]);body=match[2];phase=group_phase[gid]
 sid=re.search(r'\n    id: StreamID\{ id:(\d+), compute_type: ComputeType_(\w+) \}',body)
 xy=re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\) \}',body)
 key=(int(xy[1]),int(xy[2]),int(sid[1]),sid[2]);assert key not in native
 native[key]=phase
 if 'direction: tagged Read' in body:
  fid=int(re.search(r'file_path_id: (\d+)',body)[1]);assert fid not in all_readers;all_readers.add(fid)
  if 'scalar_metadata: False' in body:readers[fid]=phase
edges=np.append(np.arange(0,duration,a.bin_cycles),duration);widths=np.diff(edges);nb=len(widths)
counts=np.zeros((len(labels),nb),dtype=np.int64);activity=np.zeros_like(counts)
read_re=re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
delivery=re.compile(r'\[CC:\s*(\d+)\].*?\[Port (\d+)\].*?to \((\d+), (\d+)\):')
stream=re.compile(r'StreamID \{ id:\s*(\d+), compute_type: ComputeType_(\w+)')
kv_ids={s['node_id'] for s in m['streams'] if s['category']=='kv_read'};kv_count=0;metadata=0
if a.cached_data:
 cache=json.loads(a.cached_data.read_text())
 assert cache['execution_cycles']==duration and cache['bin_cycles']==a.bin_cycles
 counts=np.array(cache['phase_read_counts'],dtype=np.int64);activity=np.array(cache['phase_activity_counts'],dtype=np.int64)
 kv_count=cache['kv_read_tiles'];metadata=cache['excluded_scalar_metadata_requests']
else:
 for path in sorted(a.run.glob('chip_*.log')):
  for line in path.open():
   if '[AR_TRACE ' in line:
    cc,fid,address,bits=map(int,read_re.search(line).groups());assert fid in all_readers
    if fid not in readers:metadata+=1;continue
    assert bits==256, f'Expected one 16x16 tile with one-bit simulated lanes, got {bits}'
    t=cc-start;assert 0<=t<duration
    counts[readers[fid],t//a.bin_cycles]+=1
    kv_count+=fid in kv_ids
   elif 'VC Interconnect ->' in line and 'tagged Tag_Tile' in line:
    d=delivery.search(line);s=stream.search(line)
    if not d or not s:continue
    t=int(d[1])-start
    if 0<=t<duration:activity[native[int(d[3]),int(d[4]),int(s[1]),s[2]],t//a.bin_cycles]+=1
  print(path.name,flush=True)
audit=json.loads((a.run/'bounded-attention-audit.json').read_text())
assert kv_count==audit['kv_reads']
assert audit['storage_spill_write_tiles']==audit['storage_reload_read_tiles']==0
mbu=100*counts/widths/a.target;aggregate=mbu.sum(axis=0);mean=100*counts.sum()/duration/a.target
colors=['#5975ba','#168b99','#935bb0','#af78be','#c39dd0','#678d57','#d99b30','#ca5d43','#78797b']
fig,(top,bottom)=plt.subplots(2,1,figsize=(14,9.3),sharex=True,gridspec_kw={'height_ratios':[3.0,2.3]})
fig.subplots_adjust(left=.205,right=.965,top=.87,bottom=.20,hspace=.24)
fig.suptitle('Full GPT-OSS layer · memory bandwidth utilization by phase',fontsize=18,x=.205,ha='left',y=.965)
fig.text(.205,.921,f'BS=1 · context {m["context"]:,} · HP{m["flashdecode"]["head_parallel_degree"]}/SP{m["flashdecode"]["sequence_parallel_degree"]} · C={m["flashdecode"]["local_chunks"]} · TP{m["expert_kernel"]["tensor_parallel"]}/EP{m["expert_kernel"]["expert_parallel"]} · {duration:,} execution cycles',fontsize=11,color='#52657b')
baseline=np.zeros(nb)
for i,color in enumerate(colors[:len(labels)]):
 top.stairs(baseline+mbu[i],edges,baseline=baseline,fill=True,color=color,alpha=.95)
 baseline+=mbu[i]
top.axhline(100,color='#777',lw=1,ls=':')
top.axhline(mean,color='#182735',lw=1.3,ls='--',label=f'Full-run average: {mean:.1f}%')
top.legend(loc='upper right',frameon=False,fontsize=10)
top.set(ylabel=f'Read rate (% of {a.target:g}-tile/cycle target)',ylim=(0,max(105,float(max(aggregate))*1.08)),xlim=(0,duration))
top.set_title(f'Accepted tensor reads, colored by owning phase · 100% = {a.target:g} tiles/cycle · {a.bin_cycles}-cycle bins',loc='left',fontsize=10)
top.grid(axis='y',alpha=.2)
normalized=activity/np.maximum(activity.max(axis=1,keepdims=True),1)
bottom.pcolormesh(edges,np.arange(len(labels)+1)-.5,normalized,cmap='Blues',vmin=0,vmax=1,shading='flat')
bottom.set_ylim(len(labels)-.5,-.5)
bottom.set_yticks(range(len(labels)),labels,fontsize=10)
for tick,c in zip(bottom.get_yticklabels(),colors):tick.set_color(c)
bottom.set_title('Observed fabric activity by phase · input-tile arrivals, normalized to each row’s peak',loc='left',fontsize=10)
bottom.set_xlabel('Cycles after execution start (configuration excluded)',fontsize=11)
for ax in (top,bottom):
 ax.xaxis.set_major_formatter(FuncFormatter(lambda x,_:f'{x/1000:g}k'))
 ax.spines[['top','right']].set_visible(False)
fig.text(.205,.04,'Phase colors attribute reads to their configured consumer phase; prefetch may occur before computation.\nActivity is not compute occupancy. Scalar metadata and output writes are excluded; PMU spill/reload is zero.\nReal BSV request timing with synthetic payloads. '+cap_note,fontsize=9,color='#52657b',linespacing=1.4)
a.output.parent.mkdir(parents=True,exist_ok=True);fig.savefig(a.output,dpi=160)
summary=dict(read_credit_cap_per_chiplet=read_cap,scope='Accepted tensor read tiles by owning program phase, not HBM byte measurements',bin_cycles=a.bin_cycles,target_tiles_per_cycle=a.target,execution_cycles=duration,total_tensor_read_tiles=int(counts.sum()),kv_read_tiles=kv_count,excluded_scalar_metadata_requests=metadata,mean_mbu_percent=float(mean),peak_bin_mbu_percent=float(max(aggregate)),phases=[dict(name=label,read_tiles=int(counts[i].sum()),full_run_mbu_contribution_percent=float(counts[i].sum()*100/duration/a.target)) for i,label in enumerate(labels)],bins=edges.tolist(),phase_read_counts=counts.tolist(),phase_activity_counts=activity.tolist())
a.output.with_suffix('.json').write_text(json.dumps(summary,indent=2)+'\n')
print(json.dumps({k:v for k,v in summary.items() if k not in ('bins','phase_read_counts','phase_activity_counts')},indent=2))
