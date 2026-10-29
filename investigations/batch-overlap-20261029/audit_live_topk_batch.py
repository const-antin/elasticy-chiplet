"""Audit one streamed TopK engine and every request's dynamic expert reads."""
import json,math,re,subprocess
from pathlib import Path

def audit(out,run):
 m=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text());cfg=m['live_topk'];batch=m.get('batch_size',1)
 entries={s['node_id']:s for s in m['streams'] if s.get('dispatch')=='runtime expert index'}
 assert entries
 per={}
 for line in (out/'hwsim/graph/PackedConfigs.bsv').read_text().splitlines():
  f=re.search(r'file_path_id: (\d+),',line)
  if not f or int(f[1]) not in entries:continue
  fid=int(f[1]);assert 'tagged IndexedPulse' in line and 'direction: tagged Read' in line
  shape=re.search(r'shape: vecFromListPad\((.*?), stride:',line)[1]
  per[fid]=math.prod(max(1,int(v)) for v in re.findall(r'Cons\((\d+),',shape))
 assert per.keys()==entries.keys()
 starts=[];results=[];counts={fid:0 for fid in per};firsts={fid:[None]*batch for fid in per}
 # Save bounded per-request summaries while reading potentially large traces.
 proc=subprocess.Popen(['rg','--no-filename','TOPK_TRACE|AR_TRACE',*[str(p) for p in sorted(run.glob('chip_*.log'))]],stdout=subprocess.PIPE,text=True)
 for line in proc.stdout:
  if 'event:start' in line:
   starts.append(tuple(map(int,re.search(r'CC:(\d+) event:start k:(\d+) width:(\d+) override:(\d+)',line).groups())))
  elif 'event:result' in line:
   x=re.search(r'CC:(\d+) event:result mask:([0-9a-fA-F]+)',line);results.append((int(x[1]),int(x[2],16)))
  elif 'AR_TRACE' in line:
   x=re.search(r'CC:(\d+) file_path_id:(\d+)',line);cc,fid=map(int,x.groups())
   if fid not in per:continue
   request=counts[fid]//(cfg['k']*per[fid]);assert request<batch,'too many dynamic reads'
   if firsts[fid][request] is None:firsts[fid][request]=cc
   counts[fid]+=1
 assert proc.wait()==0
 starts.sort();results.sort()
 assert len(starts)==len(results)==batch,(len(starts),len(results),batch)
 masks=None
 if cfg.get('mock_file') is not None:
  masks=[int(line,16) for line in (out/'step'/f"{cfg['mock_file']}.hex").read_text().splitlines()]
  assert len(masks)==batch
 rows=[]
 for i,((start,k,width,override),(done,mask)) in enumerate(zip(starts,results)):
  assert (k,width)==(cfg['k'],cfg['width']) and mask.bit_count()==k and mask>>width==0
  assert done-start>=k+1
  if masks is not None:assert override==1 and mask==masks[i]
  else:assert override==0
  assert all(firsts[fid][i] is not None and firsts[fid][i]>=done for fid in per),f'request {i} read before selection'
  rows.append(dict(request=i,start_cycle=start,result_cycle=done,selection_to_result_cycles=done-start,first_expert_read=min(firsts[fid][i] for fid in per),selected_experts=[j for j in range(width) if mask>>j&1]))
 assert all(counts[fid]==batch*cfg['k']*per[fid] for fid in per)
 return dict(passed=True,batch_size=batch,topk_engines=1,expert_reader_count=len(per),requests=rows,read_tiles=counts,scope='Per-request runtime selection dependency and read counts; synthetic payloads, not numerical validation')
