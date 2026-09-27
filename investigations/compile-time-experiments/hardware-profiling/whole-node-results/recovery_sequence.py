from pathlib import Path
import json,subprocess,sys,time,traceback
base=Path('/tmp/pmu-whole-node-profile');scripts=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/pmu-compile-experiments/investigations/compile-time-experiments/hardware-profiling')
def status(phase,**extra): (base/'sequence-status.json').write_text(json.dumps({'phase':phase,'epoch':time.time(),'worker':'recovery_sequence.py',**extra},indent=2))
try:
 status('waiting-combined-build')
 while not (base/'combined/result.json').exists(): time.sleep(30)
 gates={}
 for variant in ['baseline','combined']:
  status('abi-recovery',variant=variant)
  with (base/variant/'abi-recovery-launch.log').open('w') as log: abi=subprocess.run([sys.executable,str(base/'recover_abi.py'),variant],stdout=log,stderr=subprocess.STDOUT)
  status('functional',variant=variant)
  with (base/variant/'functional-launch.log').open('w') as log: run=subprocess.run([sys.executable,str(scripts/'whole_node_functional.py'),variant],stdout=log,stderr=subprocess.STDOUT)
  gates[variant]={'abi_exit':abi.returncode,'functional_exit':run.returncode}
 status('finished',gates=gates)
except BaseException as error:
 status('failed',error=repr(error));traceback.print_exc();raise
