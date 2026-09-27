from pathlib import Path
import json,subprocess,sys,time
base=Path('/tmp/model-stall-diagnostics');runtime=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/new-models-main-integration/artifacts/hierarchical-models/hardware-debug/mamba-output8-rows-fixed/norm2-pnr/dam/run-nkx5agc9/runtime-config.json');config=json.loads(runtime.read_text());mapping={n['class']:str(Path(n['model']).parent) for n in config['nodes']}
for cls,source in mapping.items():
 dest=base/cls
 if (dest/'instrumentation.json').exists() and json.loads((dest/'instrumentation.json').read_text()).get('ABI_passed'):continue
 (base/'status.json').write_text(json.dumps({'phase':'instrumenting','class':cls,'epoch':time.time()}))
 for script,args in [('instrument_one.py',[source,str(dest)]),('groups_one.py',[str(dest)]),('abi.py',[str(dest)])]:subprocess.run([sys.executable,str(base/script),*args],check=True)
for node in config['nodes']:node['model']=str(base/node['class']/'node')
(base/'runtime-config.json').write_text(json.dumps(config,indent=2));(base/'model-map.json').write_text(json.dumps({cls:str(base/cls/'node') for cls in mapping},indent=2));(base/'status.json').write_text(json.dumps({'phase':'ready','classes':list(mapping),'epoch':time.time()}));print('ALL SIX READY')
