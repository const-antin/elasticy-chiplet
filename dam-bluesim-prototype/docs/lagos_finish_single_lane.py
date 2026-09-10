#!/usr/bin/env python3
"""Finish retained objects with a 144-part schedule, matching the baseline build."""
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import re
from pathlib import Path
import shutil
import subprocess
import sys

session=Path(sys.argv[1]).resolve(); root=Path.cwd()
model=session/'model'; cxx=model/'cxx'
source=cxx/'model_mkDamNode.cxx'
if not list(cxx.glob('schedule_part_*.cxx')):
    shutil.copy2(source,cxx/'model_mkDamNode.unsplit.txt')
    splitter=session/'elasticy/res/split_schedule.py'
    text=splitter.read_text()
    assert 'MIN_LINES_TO_SPLIT = 500000' in text or 'MIN_LINES_TO_SPLIT = 0' in text
    splitter.write_text(text.replace('MIN_LINES_TO_SPLIT = 500000','MIN_LINES_TO_SPLIT = 0'))
    subprocess.run(['python3',str(splitter),str(source),'144'],check=True)
runtime=Path('/home/hossfeld/bsc-2025.01.1-debian-12.9/lib/Bluesim')
flags=['-O2','-fPIC','-fbracket-depth=4096','-D_FILE_OFFSET_BITS=64','-I'+str(runtime),'-I'+str(cxx),'-Wno-unused','-Wno-uninitialized']
sources=[source,*sorted(cxx.glob('schedule_part_*.cxx'))]
assert 2 <= len(sources)-1 <= 144,len(sources)
def compile_one(p):
    with p.with_suffix('.compile.log').open('w') as log:
        rc=subprocess.run(['clang++',*flags,'-c',str(p),'-o',str(p.with_suffix('.o'))],stdout=log,stderr=subprocess.STDOUT).returncode
    return p.name,rc
with ThreadPoolExecutor(max_workers=72) as pool:
    for future in as_completed([pool.submit(compile_one,p) for p in sources]):
        name,rc=future.result(); assert rc==0,(name,rc)
        print('COMPILED '+name,flush=True)
objects=[p.with_suffix('.o') for p in cxx.glob('*.cxx')]
assert all(p.is_file() for p in objects)
command=['clang++','-shared','-Wl,-z,defs','-o',str(model/'node.so'),*map(str,objects),str(model/'node_bridge.o'),'-Wl,--start-group',str(runtime/'libbskernel.a'),str(runtime/'libbsprim.a'),'-Wl,--end-group','-lpthread','-ldl','-lm']
with (session/'split-link.log').open('w') as log: subprocess.run(command,stdout=log,stderr=subprocess.STDOUT,check=True)
shutil.copy2(root/'results/scalar1-n2-pzrgahc9/model/node',model/'node')
creation=re.search(r'get_creation_time\(\).*?return (\d+)llu',source.read_text(),re.S).group(1)
launcher=model/'node'
launcher.write_text(re.sub(r'--creation_time \d+', '--creation_time '+creation, launcher.read_text()))
def digest(p):return hashlib.sha256(p.read_bytes()).hexdigest()
meta=json.loads((model/'build_inputs.json').read_text())
meta.update(width=5,height=6,lanes=44,data_words=34,config_words=45,data_bits=1086,config_bits=1438,scalar_bits=1,mesh_lanes=1,schedule_parts=len(sources)-1,artifact_sha256={name:digest(model/name) for name in ['node','node.so','stackfix.so']})
(model/'model.json').write_text(json.dumps(meta,indent=2))
(session/'split-build.json').write_text(json.dumps(dict(flags=flags,link=command,requested_schedule_parts=144,schedule_parts=len(sources)-1,source_sha256={p.name:digest(p) for p in sources}),indent=2))
print('BUILD PASS '+str(model),flush=True)
