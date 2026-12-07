from pathlib import Path
import os,json,time,subprocess,shlex,traceback,fcntl
D=Path(__file__).parent;state={'pid':os.getpid(),'stage':'waiting_for_256_program'}
def save():
 p=D/'placed-restart-v2-state.json';q=p.with_suffix('.tmp');q.write_text(json.dumps(state,indent=2));q.replace(p)
with (D/'placed-restart-v2.lock').open('a') as f:
 fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/'placed-restart-v2-state.json').exists();save()
 try:
  while True:
   p=D/'lane-packing-256.json';s=json.loads(p.read_text());assert s['stage']!='failed',s
   if s['stage']=='delivered':break
   time.sleep(30)
  code='''from pathlib import Path
import json,os,subprocess
r=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129/whole-tile-placed-20261202')
p=r/'bundled-dispatch-state.json';s=json.loads(p.read_text());assert s['stage']=='failed',s
assert not Path('/proc/'+str(s['pid'])).exists(),'dispatcher still exists'
assert (r/'256/program-ready-bundled.json').exists() and not (r/'256/preparation-failure.json').exists()
a=r/'controller-before-migrated-packing-20261204';a.mkdir()
for name in ['bundled-dispatch-state.json','bundled-dispatch.log']:
 f=r/name
 if f.exists():f.rename(a/name)
with (r/'bundled-dispatch.log').open('x') as log:
 p=subprocess.Popen(['python3',str(r/'bundled_dispatch.py'),'--arm'],stdout=log,stderr=subprocess.STDOUT,start_new_session=True,cwd=r)
print(p.pid)
'''
  cmd=['ssh','-S','/tmp/codex-lagos-isca-padded.sock','-o','BatchMode=yes','-o','ConnectTimeout=8','hossfeld@lagos.stanford.edu','python3 -c '+shlex.quote(code)]
  p=subprocess.run(cmd,capture_output=True,text=True,timeout=60,check=True);state.update(stage='restarted',remote_pid=int(p.stdout.strip()));save()
 except BaseException:state.update(stage='failed',error=traceback.format_exc());save();raise
