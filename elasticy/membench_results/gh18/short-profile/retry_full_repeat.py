from pathlib import Path
import json,importlib.util,concurrent.futures,time,hashlib
from threading import Event
R=Path(__file__).resolve().parents[3];V=R/'build/gh18-cleanup-handoff';O=Path(__file__).resolve().parent/'cleanup/attempt2'
s=importlib.util.spec_from_file_location('bench',V/'membench.py');b=importlib.util.module_from_spec(s);s.loader.exec_module(b)
f=O/'full-progress.json';status=json.loads(f.read_text());assert len(status['failed'])==2 and status['passed']==24
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest();assert sha(V/'build/bin/mkModernHeteroSystemTest_b_sim.so')==status['simulator_sha256']
status['initial_attempt_failures']=status.pop('failed');status['failed']=[];status['state']='running';status['retry_timeout_seconds']=600;status['retry_started_unix']=time.time()
f.write_text(json.dumps(status,indent=2)+'\n')
with concurrent.futures.ThreadPoolExecutor(max_workers=2) as pool:
 jobs={}
 for l in [2,20]:
  p=O/f'full/repeat/storage_limit_{l}/tiles_0128';(p/'simulation.log').rename(p/'simulation-timeout-300s.log')
  jobs[pool.submit(b.simulate_point,p,128,600,Event(),'repeat','full')]=l
 for job in concurrent.futures.as_completed(jobs):
  l=jobs[job]
  try:
   point=job.result();out=O/f'full/repeat/storage_limit_{l}';d=json.loads((out/'results.json').read_text());d['points'].append(point);b.write_results(out,d);status['passed']+=1;print('PASS',l,point['read'],flush=True)
  except Exception as e:status['failed'].append({'case':['repeat',128,l],'error':str(e)});print('FAIL',l,e,flush=True)
  f.write_text(json.dumps(status,indent=2)+'\n')
status['state']='completed' if not status['failed'] else 'completed_with_failures';status['elapsed_seconds']=time.time()-status['started_unix'];f.write_text(json.dumps(status,indent=2)+'\n');print(status,flush=True)
