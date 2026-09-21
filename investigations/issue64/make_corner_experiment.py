"""Build an isolated one-chip-only counterfactual; not a production fix.

Keep the traced RTL identical except that the credit-exempt scheduler corner
is global(0,0), rather than each DAM node's origin. Reuse prepared instructions.
Run only after inspecting the baseline real-workload trace.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json,shutil,subprocess,sys
original=Path('/tmp/issue64-trace-check');fixed=Path('/tmp/issue64-corner-source')
models=Path('/tmp/issue64-corner-models');baseline=Path('/tmp/issue64-traced-models')
assert (baseline/'complete.json').is_file(),'finish baseline models first'
assert not fixed.exists() and not models.exists(),'experiment directories already exist'
for sub in ['elasticy/src','elasticy/sim/dam/build','elasticy/sim/dam/node']:
    shutil.copytree(original/sub,fixed/sub,copy_function=shutil.copy2)
for sub in ['designs','elasticy/res','elasticy/bsc-contrib']:
    (fixed/sub).symlink_to((original/sub).resolve(),target_is_directory=True)
p=fixed/'elasticy/src/Interconnect/VCInterconnect.bsv'
s=p.read_text();old='input_units[iy][ix][ip].set_location(absolute_x, absolute_y, x, y, x, y);'
assert s.count(old)==1
p.write_text(s.replace(old,'input_units[iy][ix][ip].set_location(absolute_x, absolute_y, x, y, 0, 0);'))
sys.path.insert(0,str(fixed/'designs'));from design import Design
path=fixed/'designs/monolithic-n4-4x4.json';d=Design.load(path)
models.mkdir()
for key in d.node_classes():
    shutil.copytree(baseline/key,models/key,copy_function=shutil.copy2)
runner=Path(__file__).with_name('rebuild_existing_model.py')
def build(key):
    print('BUILD global-corner class',key,flush=True)
    with (models/f'{key}.log').open('w') as log:
        subprocess.run([sys.executable,str(runner),str(fixed/'elasticy/sim/dam/build/build_node.py'),
            '--design',str(path),'--node-class',key,'--build-dir',str(models/key),
            '--scalar-bits','4','--opt-level','0','--jobs','3'],stdout=log,stderr=subprocess.STDOUT,check=True)
    print('DONE global-corner class',key,flush=True)
with ThreadPoolExecutor(max_workers=2) as pool:list(pool.map(build,d.node_classes()))
(models/'complete.json').write_text(json.dumps({key:str(models/key/'node') for key in d.node_classes()},indent=2)+'\n')
