#!/usr/bin/env python3
"""Build separate line-table objects; verify identical text before attribution."""
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
import subprocess
import re
import sys
root=Path.cwd(); model=Path(sys.argv[2]).resolve() if len(sys.argv)>2 else root/'results/single-lane-n2-1l3xfyrm/model'; cxx=model/'cxx'
out=Path(sys.argv[1]).resolve()/'debug'; out.mkdir(exist_ok=True)
runtime=Path('/home/hossfeld/bsc-2025.01.1-debian-12.9/lib/Bluesim')
flags=['-O2','-fPIC','-fbracket-depth=4096','-D_FILE_OFFSET_BITS=64','-I'+str(runtime),'-I'+str(cxx),'-Wno-unused','-Wno-uninitialized']
def compile_one(p):
    target=out/p.with_suffix('.o').name
    if not target.exists():
      with target.with_suffix('.log').open('w') as log:
        subprocess.run(['clang++',*flags,'-gline-tables-only','-c',str(p),'-o',str(target)],stdout=log,stderr=subprocess.STDOUT,check=True)
    # Compare every disassembled instruction and relocation. Ignore path/header.
    def assembly(obj):
        text=subprocess.check_output(['objdump','-dr',str(obj)],text=True)
        return '\n'.join(text.splitlines()[3:])
    original=p.with_suffix('.o')
    if original.exists():
        assert assembly(target)==assembly(original),p
    else:
        # The automatic wrapper removes part objects after ld -r. Verify each
        # function against that retained relocatable combined object instead.
        name=p.stem
        mangled='_Z'+str(len(name))+name+'P9tSimStateR13MOD_mkDamNodeR14ScheduleLocals'
        def code(obj):
            text=subprocess.check_output(['objdump','-d','--disassemble='+mangled,str(obj)],text=True,stderr=subprocess.DEVNULL)
            chunks=[]
            for line in text.splitlines():
                m=re.match(r'\s*[0-9a-f]+:\s+((?:[0-9a-f]{2}\s+)+)',line)
                if m:chunks.append(bytes.fromhex(m[1]))
            assert chunks,(obj,mangled)
            return b''.join(chunks)
        assert code(target)==code(cxx/'model_mkDamNode.o'),p
    return p.name
with ThreadPoolExecutor(max_workers=72) as pool:
    for f in as_completed([pool.submit(compile_one,p) for p in cxx.glob('schedule_part_*.cxx')]):
        print('IDENTICAL '+f.result(),flush=True)
print('ALL PASS',flush=True)
