#!/usr/bin/env python3
"""Build pinned upstream with a recorded, semantics-neutral Clang portability fix."""
import argparse,fcntl,subprocess,json,platform,shutil
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True);p.add_argument('--jobs',type=int,default=8);p.add_argument('--cmake',default='cmake');a=p.parse_args()
here=Path(__file__).resolve().parent;rev=(here/'UPSTREAM_REVISION').read_text().strip();root=a.root.resolve()
def run(*cmd):subprocess.run(list(map(str,cmd)),check=True)
root.parent.mkdir(parents=True,exist_ok=True)
with open(root.parent/f'.{root.name}.lock','w') as lock_fh:
    fcntl.flock(lock_fh.fileno(),fcntl.LOCK_EX)
    if not (root/'.git').exists():
        if root.exists():shutil.rmtree(root)
        run('git','clone','https://github.com/CMU-SAFARI/ramulator2.git',root);run('git','-C',root,'checkout',rev)
    actual=subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip()
    if actual!=rev:raise ValueError('existing checkout has a different revision')
    path=root/'src/ramulator/base/param.h'
    raw=path.read_bytes();old=b'config[name].as<T>()';new=b'config[name].template as<T>()'
    if old in raw:path.write_bytes(raw.replace(old,new))
    elif new not in raw:raise ValueError('unexpected upstream parameter parser')
    run(a.cmake,'-S',root,'-B',root/'build','-DRAMULATOR_PYTHON_BINDINGS=OFF','-DCMAKE_CXX_FLAGS=-DFMT_CONSTEVAL=')
    run(a.cmake,'--build',root/'build','-j',a.jobs)
    (root/'elasticy-build.json').write_text(json.dumps({'revision':rev,'patch':'dependent template qualifier in param.h','cxx_flags':['-DFMT_CONSTEVAL='],'platform':platform.platform()},indent=2)+'\n')
