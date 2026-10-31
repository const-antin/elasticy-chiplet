"""Read-only status of the authoritative baseline and direct-merge batch runs."""
import json,re
from pathlib import Path
ROOT=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029')
def read(p):
 try:return json.loads(p.read_text())
 except (FileNotFoundError,json.JSONDecodeError):return {}
def alive(pid):
 if not pid:return False
 try:return Path(f'/proc/{pid}/stat').read_text().split(') ',1)[1].split()[0]!='Z'
 except FileNotFoundError:return False
def tail(p,n=12000):
 try:
  with p.open('rb') as f:
   f.seek(0,2);f.seek(max(0,f.tell()-n));return f.read().decode(errors='replace')
 except FileNotFoundError:return ''
rows=[]
overlap_queue = next((f'direct_overlap_sweep_v{v}' for v in (7,6,5,4,3,2,1) if (ROOT/f'example/out/direct_overlap_sweep_v{v}/queue.json').is_file()), 'direct_overlap_sweep_v1')
for b in (2,4,8,16):
 for overlap in (0,1):
  key=f'b{b}_overlap{overlap}'
  qdir=ROOT/'example/out'/(overlap_queue if overlap else 'baseline_batch_sweep_v3')
  q=read(qdir/'queue.json');steps=q.get('steps',{})
  point=(ROOT/'example/out/baseline_b2_retry_v4/g8_bw1-1_lat1') if (b,overlap)==(2,0) else qdir/key/'g8_bw1-1_lat1'
  # A separately launched recovery supersedes the original failed BS8 step.
  retry_dir=ROOT/'example/out/b8_overlap_retry_v8'
  retry=read(retry_dir/'status.json') if (b,overlap)==(8,1) else {}
  if retry:
   point=retry_dir/'measurement/g8_bw1-1_lat1'
   steps={k:v for k,v in steps.items() if not k.startswith(key+'-')}
   retry_stage=retry.get('state','starting')
   stage='place' if retry_stage.startswith('place-') else retry_stage
   if stage in ('place','encode','hardware'):
    steps[key+'-'+stage]=dict(state='running',pid=retry.get('child_pid'),log=str(retry_dir/(retry_stage+'.log')))
  p=read(point/'status.json')
  row=dict(batch=b,overlap=bool(overlap),grid_n=4,state='planned',cycles=None)
  if p:
   state=p.get('state','unknown');row['point']=str(point)
   row['live']=alive(p.get('pid')) or alive(p.get('child_pid'))
   row['state']=state if state!='running' or row['live'] else 'needs_inspection'
   if state=='passed':row['cycles']=p.get('execution_cycles')
   runs=list((point/'hwsim/dam').glob('run-*'))
   if len(runs)==1:
    log=tail(runs[0]/'driver.log')
    progress=re.findall(r'DAM_PROGRESS cycle=(\d+) start_cycle=(\d+) execution_cycles=(\d+).*?wall_seconds=([\d.]+)',log)
    if progress:
     cycle,start,execution,wall=progress[-1]
     row.update(last_cycle=int(cycle),execution_cycles_observed=int(execution),wall_seconds=float(wall),phase='configuration' if int(cycle)<int(start) else 'executing')
    done=re.search(r'CHIPLET_EXECUTION_CYCLES=(\d+)',log)
    if done and 'Chiplet test complete' in log:
     row.update(hardware_completed=True,hardware_execution_cycles=int(done[1]))
     if state=='running' and row['live']:row.update(state='postprocessing',phase='trace_audits')
  else:
   for stage in ('hardware','encode','place','compile'):
    s=steps.get(key+'-'+stage)
    if not s:continue
    row.update(state=f'{stage}_{s["state"]}',live=alive(s.get('pid')))
    if s['state']=='running' and not row['live']:row['state']=f'{stage}_needs_inspection'
    if stage=='place' and row['live']:
     try:
      if 'locks_lock_inode_wait' in Path(f'/proc/{s["pid"]}/wchan').read_text():row['state']='waiting_placement_slot'
     except FileNotFoundError:pass
    log=tail(Path(s.get('log',str(qdir/f'{key}-{stage}.log'))))
    chunks=re.findall(r'encoded chunk (\d+)/(\d+)',log)
    if stage=='encode' and chunks:row['encoding']=dict(completed=len({int(n) for n,total in chunks}),total=int(chunks[-1][1]))
    progress=re.findall(r'Packing progress: (\d+)/(\d+) proposals.*?overflow: (\d+)',log)
    if progress:row['packing']=dict(zip(('proposals','budget','overflow'),map(int,progress[-1])))
    if 'Waiting for a hardware slot' in log:row['state']='waiting_hardware_slot'
    break
  if retry:
   row['recovery']=str(retry_dir)
   if retry.get('state')=='failed':
    row.update(state='recovery_failed',live=alive(retry.get('child_pid')),error=retry.get('error'))
  rows.append(row)
print(json.dumps(rows,indent=2))
