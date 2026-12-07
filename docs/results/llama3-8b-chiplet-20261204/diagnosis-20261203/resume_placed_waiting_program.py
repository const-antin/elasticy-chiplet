from pathlib import Path
import subprocess,json,os,signal
D=Path(__file__).parent
for f in ['lane-packing-256.json','pack512-batch.json']:
 assert json.loads((D/f).read_text())['stage']!='failed'
code='''from pathlib import Path
import json,os,subprocess
r=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129/whole-tile-placed-20261202')
s=json.loads((r/'bundled-dispatch-state.json').read_text());assert s['stage']=='failed' and not Path('/proc/'+str(s['pid'])).exists()
assert s['completed']==[16,32,64,128] and s['current']==256 and s['run_started']==False
archive=r/'controller-before-active-repair-wait-20261204';archive.mkdir()
for n in [256,512]:
 case=r/str(n);assert not (case/'audit/summary.json').exists();assert not (case/'program-ready.json').exists()
 a=archive/str(n);a.mkdir()
 for name in ['preparation-failure.json','program-ready-bundled.json']:
  p=case/name
  if p.exists():p.rename(a/name)
 (case/'active-preparation-repair.json').write_text(json.dumps({'stage':'awaiting_new_validated_program','reason':'Nested partition inversion repair; old readiness and failure archived','archive':str(a)}))
for name in ['bundled-dispatch-state.json','bundled-dispatch.log']:
 p=r/name
 if p.exists():p.rename(archive/name)
with (r/'bundled-dispatch.log').open('x') as f:
 p=subprocess.Popen(['python3',str(r/'bundled_dispatch.py'),'--arm'],stdin=subprocess.DEVNULL,stdout=f,stderr=subprocess.STDOUT,cwd=r,start_new_session=True)
print(p.pid)
'''
p=subprocess.run(['ssh','-S','/tmp/codex-lagos-isca-padded.sock','-o','BatchMode=yes','-o','ConnectTimeout=8','hossfeld@lagos.stanford.edu','python3 -'],input=code,text=True,capture_output=True,check=True,timeout=40)
remote_pid=int(p.stdout.strip());pid=99455
cmd=subprocess.check_output(['ps','-p',str(pid),'-o','args='],text=True);assert 'restart_placed_when_ready_v2.py' in cmd;os.kill(pid,signal.SIGTERM)
j={'stage':'remote_dispatcher_waiting_for_program','remote_pid':remote_pid,'superseded_local_waiter':pid,'old_readiness_and_failures_archived':True};(D/'placed-restart-v3-state.json').write_text(json.dumps(j,indent=2));print(j)
