from pathlib import Path
import os,json,time,subprocess,traceback,fcntl
D=Path(__file__).parent;state={'pid':os.getpid(),'stage':'waiting_for_packing'}
def save():
 p=D/'finish512-batch.json';q=p.with_suffix('.tmp');q.write_text(json.dumps(state,indent=2));q.replace(p)
with (D/'finish512-batch.lock').open('a') as f:
 fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/'finish512-batch.json').exists();save()
 try:
  assert json.loads((Path('/tmp/llama-r7-scaling-20261129/whole-tile-ooc-20261202/512')/'prepared.json').read_text())['status']=='delivered'
  while True:
   p=D/'pack512-batch.json'
   if p.exists():
    j=json.loads(p.read_text());assert j['stage']!='failed',j
    if j['stage']=='packed':break
   time.sleep(20)
  state['stage']='final_program_validation_and_delivery';save()
  subprocess.run([str(D/'venv/bin/python'),str(D/'complete_packed_batch.py'),'512'],check=True)
  state['stage']='delivered';save()
 except BaseException:state.update(stage='failed',error=traceback.format_exc());save();raise
