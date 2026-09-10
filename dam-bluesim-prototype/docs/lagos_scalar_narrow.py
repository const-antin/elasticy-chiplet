#!/usr/bin/env python3
"""Isolated 1-bit scalar speed experiment; run from the retained Lagos snapshot."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

root = Path.cwd()
session = Path(tempfile.mkdtemp(prefix='scalar1-n2-', dir=root/'results'))
print(f'EXPERIMENT {session}', flush=True)
for name in ['src', 'res', 'bsc-contrib']:
    shutil.copytree(root/'elasticy'/name, session/'elasticy'/name)
chip = session/'dam-bluesim-prototype/chiplets'
shutil.copytree(root/'dam-bluesim-prototype/chiplets', chip)

def replace(path, old, new):
    s=path.read_text()
    assert old in s, (path,old)
    path.write_text(s.replace(old,new))

replace(session/'elasticy/src/Parameters.bsv', '#define SCALAR_C      4', '#define SCALAR_C      1')
replace(session/'elasticy/src/Types.bsv', 'typedef 4 SCALAR_W;', 'typedef SizeOf#(Scalar) SCALAR_W;')
# Preserve the existing DAM transport envelope so the experiment isolates
# Bluesim internal widths and reuses the identical driver and bridge.
replace(chip/'NodeWorker.bsv', 'valueOf(SizeOf#(VCDataFlit)) != valueOf(WireBits)', 'valueOf(SizeOf#(VCDataFlit)) > valueOf(WireBits)')
replace(chip/'NodeWorker.bsv', 'valueOf(SizeOf#(AnyGroupConfig)) != valueOf(ConfigBits)', 'valueOf(SizeOf#(AnyGroupConfig)) > valueOf(ConfigBits)')
replace(chip/'NodeWorker.bsv', 'sys.write_config(unpack(cfg));', 'sys.write_config(unpack(truncate(cfg)));')
wrapper=session/'elasticy/res/bsc_cxx_wrapper.sh'
replace(wrapper, 'c++ ', 'clang++ -fbracket-depth=4096 ')
# Retain the existing split count, but limit concurrent compilations.
replace(wrapper, 'xargs -P"$NPROC"', 'xargs -P72')
model=session/'model'
env=dict(os.environ, CXX='clang++', CC='clang')
command=['python3',str(chip/'build_node.py'),'--grid-n','2','--build-dir',str(model),'--opt-level','2','--jobs','72']
(session/'experiment.json').write_text(json.dumps(dict(scalar_bits=1, grid_n=2, transport='unchanged padded 1086/1438-bit envelope',command=command),indent=2))
with (session/'build.log').open('w') as log:
    rc=subprocess.run(command,env=env,stdout=log,stderr=subprocess.STDOUT).returncode
print(f'BUILD EXIT {rc}: {session}/build.log',flush=True)
raise SystemExit(rc)
