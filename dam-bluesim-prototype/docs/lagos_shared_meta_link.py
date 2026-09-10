#!/usr/bin/env python3
"""Match the measured legacy model's ordinary shared-library link flags."""
import hashlib,json,shutil,subprocess,sys
from pathlib import Path
session=Path(sys.argv[1]).resolve(); model=session/'model';cxx=model/'cxx'
archive=session/'bsc-symbolic-link';archive.mkdir()
for n in ['node','node.so','stackfix.so','model.json']:shutil.copy2(model/n,archive/n)
for n in ['benchmark','samples.json','summary.json']:
 if (session/n).exists():shutil.move(str(session/n),str(archive/n))
runtime=Path('/home/hossfeld/bsc-2025.01.1-debian-12.9/lib/Bluesim')
objects=sorted(cxx.glob('*.o'))
assert not list(cxx.glob('schedule_part_*.o')),'combined object already contains all parts'
command=['clang++','-shared','-Wl,-z,defs','-o',str(model/'node.so'),*map(str,objects),str(model/'node_bridge.o'),'-Wl,--start-group',str(runtime/'libbskernel.a'),str(runtime/'libbsprim.a'),'-Wl,--end-group','-lpthread','-ldl','-lm']
subprocess.run(command,check=True)
assert 'SYMBOLIC' not in subprocess.check_output(['readelf','-d',str(model/'node.so')],text=True)
m=json.loads((model/'model.json').read_text());m['link_mode']='ordinary shared library, matching legacy baseline'
m['artifact_sha256']={n:hashlib.sha256((model/n).read_bytes()).hexdigest() for n in ['node','node.so','stackfix.so']}
(model/'model.json').write_text(json.dumps(m,indent=2))
(session/'matched-link.json').write_text(json.dumps(dict(command=command,model=m),indent=2))
print('MATCHED LINK PASS',flush=True)
