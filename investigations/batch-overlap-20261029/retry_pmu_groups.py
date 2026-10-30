import json,os,subprocess,time
from pathlib import Path
root=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029')
src=root/'example/out/compact_b2_overlap0'
out=root/'example/out/compact_b2_overlap0_pmu_groups'
out.mkdir(exist_ok=False)
(out/'step').symlink_to(src/'step',target_is_directory=True)
hw=out/'hwsim';hw.mkdir()
config=json.loads((src/'hwsim/reproduction-config.json').read_text())
env=dict(os.environ,**config['environment'])
env.update(HWSIM_REUSE_BOUNDARY_PMU_SLOTS='0',HWSIM_PACK_REPLAY_SNAPSHOT=str(src/'hwsim/packing-snapshot.json'),HWSIM_PACK_SOURCE_PB=str(src/'step/gpt_oss_layer.pb'),HWSIM_PACK_SNAPSHOT_OUT=str(hw/'packing-snapshot.json'))
config['environment'].update({k:v for k,v in env.items() if k.startswith('HWSIM_')})
(hw/'reproduction-config.json').write_text(json.dumps(config,indent=2))
state={'state':'running','started':time.time(),'output':str(out),'change':'Keep boundary buffers in standalone PMU groups; disable absorption into MMU groups','grid_n':4}
path=out/'status.json'
path.write_text(json.dumps(state,indent=2))
with (out/'place.log').open('w') as log:
 p=subprocess.Popen(['/home/hossfeld/codex-runs/chiplet-live-topk-20261014/hwsim/target/release/pnr','--pb',str(src/'step/gpt_oss_layer.pb'),'--out-dir',str(hw)],cwd=root,env=env,stdout=log,stderr=subprocess.STDOUT)
 state['pid']=p.pid;path.write_text(json.dumps(state,indent=2));rc=p.wait()
state.update(state='placement_passed' if rc==0 else 'failed',returncode=rc,finished=time.time());path.write_text(json.dumps(state,indent=2))
