"""Run prepared tiny_linear_two on explicitly supplied instrumented node models."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
p=argparse.ArgumentParser(); p.add_argument('--models',type=Path,default=Path('/tmp/issue64-traced-models'));p.add_argument('--run-dir',type=Path,default=Path('/tmp/issue64-real-trace'));p.add_argument('--max-cycles',type=int,default=5000);a=p.parse_args()
root=Path(__file__).resolve().parents[2]
sys.path.insert(0,str(root/'designs'));from design import Design
sys.path.insert(0,str(root/'elasticy/sim/dam'));import backend
d=Design.load(root/'designs/monolithic-n4-4x4.json')
trace_root=Path('/tmp/issue64-trace-check')
source_hashes=json.loads(Path('/tmp/issue64-traced-source-hashes.json').read_text())
assert all(backend.digest(trace_root/f)==h for f,h in source_hashes.items()),'trace sources changed during model builds'
config=json.loads(Path('/tmp/issue64-tlt/hwsim/dam/run-y9mivd9s/config.json').read_text())
config['nodes']=[{'model':str((a.models/n.class_key()/'node').resolve()),'class':n.class_key(), 'x':n.x0,'y':n.y0,'width':n.width,'height':n.height} for n in d.nodes()]
config['links']=[list(link) for link in d.links()]
config.update(design=d.name,design_mode=d.mode,run_dir=str(a.run_dir.resolve()),max_cycles=a.max_cycles,opt_level=0)
for node in config['nodes']:
    assert Path(node['model']).is_file(),node['model']
a.run_dir.mkdir(parents=True,exist_ok=True)
config_file=a.run_dir/'runtime-config.json';config_file.write_text(json.dumps(config,indent=2)+'\n')
artifacts={str(f):backend.digest(f) for n in d.node_classes() for f in (a.models/n).glob('*') if f.is_file() and f.name in backend.artifact_names()}
(a.run_dir/'artifact-hashes.json').write_text(json.dumps(artifacts,indent=2)+'\n')
os.environ['DAM_MOCK_TENSOR_READS']='1';os.environ['DAM_MOCK_TENSOR_WRITES']='1'
driver=root/'elasticy/sim/dam/runtime/target/release/elasticy-dam'
rc=backend.run_process([str(driver),'fabric',str(config_file.resolve())],Path(config['data_dir']),a.run_dir/'driver.log',600)
errors=backend.merge_logs(a.run_dir,a.run_dir/'combined.log',16)
assert all(backend.digest(Path(f))==h for f,h in artifacts.items()),'model artifacts changed during run'
print('driver exit',rc,'log errors',errors)
print('run directory',a.run_dir)
