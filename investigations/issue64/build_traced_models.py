"""Build independently instrumented node models while preserving baseline sources."""
from pathlib import Path
import json
import os
import subprocess
import sys
source=Path('/tmp/issue64-trace-check')
out=Path('/tmp/issue64-traced-models'); out.mkdir(exist_ok=True)
sys.path.insert(0,str(source/'designs'))
from design import Design
design_path=source/'designs/monolithic-n4-4x4.json'
design=Design.load(design_path)
for key in design.node_classes():
    print('BUILD traced node class',key,flush=True)
    model=out/key
    with (out/f'{key}.log').open('w') as log:
        subprocess.run([sys.executable,str(source/'elasticy/sim/dam/build/build_node.py'),
            '--design',str(design_path),'--node-class',key,'--build-dir',str(model),
            '--scalar-bits','4','--opt-level','0','--jobs','3'],
            stdout=log,stderr=subprocess.STDOUT,check=True)
    print('DONE traced node class',key,flush=True)
(out/'complete.json').write_text(json.dumps({key:str(out/key/'node') for key in design.node_classes()},indent=2)+'\n')
