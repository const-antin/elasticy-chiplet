from pathlib import Path
import os,json,time,subprocess,traceback,fcntl
D=Path(__file__).parent;py=str(D/'venv/bin/python');state={'pid':os.getpid(),'stage':'waiting_for_encoded_512'}
def save():
 p=D/'repair512-parallel-delivery.json';q=p.with_suffix('.tmp');q.write_text(json.dumps(state,indent=2));q.replace(p)
with (D/'repair512-parallel-delivery.lock').open('a') as f:
 fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (D/'repair512-parallel-delivery.json').exists();save()
 try:
  while True:
   ex=json.loads((D/'lane-export-512.json').read_text());s=json.loads((D/'repair512-pipeline.json').read_text())
   assert ex['stage']!='failed',ex
   if s['stage']=='failed':
    assert ex['stage']=='encoded',s
    assert 'deliver_nested_ooc.py' in s['error'],s
    break
   time.sleep(15)
  assert json.loads((D/'lane-bound-regression.json').read_text())['status']=='passed'
  assert (D/'512-migrated.snapshot.proof.json').exists()
  state['stage']='delivering_ooc';save();subprocess.run([py,D/'deliver_nested_ooc.py','512'],check=True)
  p=D/'placement-baseline-512/options.json';j=json.loads(p.read_text());j['HWSIM_PACK_REPLAY_SNAPSHOT']=str(D/'512-migrated.snapshot.json');p.write_text(json.dumps(j,indent=2))
  state['stage']='waiting_for_packing';save()
  while True:
   packing=json.loads((D/'pack512-ahead.json').read_text());assert packing['stage']!='failed',packing
   if packing['stage']=='packed':break
   time.sleep(30)
  state['stage']='final_program_validation_and_delivery';save();subprocess.run([py,D/'complete_packed.py','512'],check=True)
  state['stage']='delivered';save()
 except BaseException:state.update(stage='failed',error=traceback.format_exc());save();raise
