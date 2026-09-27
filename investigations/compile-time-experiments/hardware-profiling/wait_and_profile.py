"""Never pause production. Start the isolated sequence only in an idle, memory-safe window."""
from pathlib import Path
import subprocess,time,json,re,sys,os
base=Path('/tmp/pmu-worktree-profile')
def snapshot():
 rows=subprocess.run(['ps','-axo','pid=,args='],capture_output=True,text=True).stdout.splitlines();busy=[]
 for line in rows:
  fields=line.strip().split(None,1)
  if len(fields)!=2:continue
  pid,args=fields
  comm=args.split(None,1)[0]
  if comm.endswith('/bsc') or ('Python' in comm or 'python' in comm) and '/build/build_node.py ' in args:
   busy.append({'pid':int(pid),'comm':comm,'kind':'bsc' if comm.endswith('/bsc') else 'node-build'})
 mem=subprocess.run(['memory_pressure','-Q'],capture_output=True,text=True).stdout
 m=re.search(r'free percentage: (\d+)%',mem)
 return {'epoch':time.time(),'busy':busy,'memory_free_percent':int(m[1]) if m else None}
def status(phase,**extra):
 data={'phase':phase,'epoch':time.time(),'pid':os.getpid(),**extra};(base/'fullcore-status.json').write_text(json.dumps(data,indent=2));return data
stable=0;deadline=time.monotonic()+6*3600
while time.monotonic()<deadline:
 s=snapshot();safe=not s['busy'] and s['memory_free_percent'] is not None and s['memory_free_percent']>=70
 stable=stable+1 if safe else 0
 status('waiting',snapshot=s,consecutive_safe_checks=stable)
 if stable>=3:break
 time.sleep(30)
else:
 status('deferred',reason='No naturally idle window with70%memoryheadroom within6hours');sys.exit(0)
print('Production build processes idle and memory headroom stable; start controlled sequence.',flush=True)
for variant in ('combined-pure','baseline','packed-noinline'):
 # Recheck before each expensive phase. Do not compete with a newly started build.
 while True:
  s=snapshot()
  if not s['busy'] and s['memory_free_percent'] is not None and s['memory_free_percent']>=70:break
  status('waiting-between-core-runs',next_variant=variant,snapshot=s);time.sleep(30)
 status('core-build',variant=variant,snapshot=s)
 p=subprocess.run([sys.executable,str(base/'benchmark_core.py'),variant])
 path=base/variant/'core-result.json'
 if p.returncode or not path.exists() or json.loads(path.read_text())['exit']:
  status('failed',variant=variant,stage='core-build');sys.exit(1)
 print('CORE RESULT '+path.read_text(),flush=True)
for variant in ('combined-pure','baseline','packed-noinline'):
 while True:
  s=snapshot()
  if not s['busy'] and s['memory_free_percent'] is not None and s['memory_free_percent']>=70:break
  status('waiting-before-functional',next_variant=variant,snapshot=s);time.sleep(30)
 status('functional-tests',variant=variant,snapshot=s)
 p=subprocess.run([sys.executable,str(base/'functional.py'),variant])
 if p.returncode:status('failed',variant=variant,stage='functional-tests');sys.exit(1)
comparisons=[]
for variant in ('combined-pure','packed-noinline'):
 for fixture in ('MMUSpillEndpointTest','MMUEmbeddedLargeSpillTest'):
  logs=[]
  for name in ('baseline',variant):
   text=(base/name/fixture/'run.log').read_text().replace(str(base/name),'ISOLATED_VARIANT');logs.append(text)
  comparisons.append({'variant':variant,'test':fixture,'runtime_log_equal_after_path_normalization':logs[0]==logs[1]})
(base/'functional-comparison.json').write_text(json.dumps(comparisons,indent=2))
status('complete',runtime_log_comparisons=comparisons)
print('PROFILE AND FUNCTIONAL SEQUENCE COMPLETE',flush=True)
