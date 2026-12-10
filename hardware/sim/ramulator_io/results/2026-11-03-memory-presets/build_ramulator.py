#!/usr/bin/env python3
"""Build pinned upstream with a recorded, semantics-neutral Clang portability fix."""
import argparse,subprocess,json,platform
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True);p.add_argument('--jobs',type=int,default=8);p.add_argument('--cmake',default='cmake');a=p.parse_args()
here=Path(__file__).resolve().parent;rev=(here/'UPSTREAM_REVISION').read_text().strip();root=a.root.resolve()
def run(*cmd):subprocess.run(list(map(str,cmd)),check=True)
if not root.exists():run('git','clone','https://github.com/CMU-SAFARI/ramulator2.git',root);run('git','-C',root,'checkout',rev)
actual=subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip()
if actual!=rev:raise ValueError('existing checkout has a different revision')
path=root/'src/ramulator/base/param.h'
raw=path.read_bytes();old=b'config[name].as<T>()';new=b'config[name].template as<T>()'
if old in raw:path.write_bytes(raw.replace(old,new))
elif new not in raw:raise ValueError('unexpected upstream parameter parser')
# Refresh managers may cache addresses before channel numbering is assigned.
# Stamp maintenance requests exactly as ordinary requests are stamped in send().
controller=root/'src/ramulator/controller/controller_base.cpp'
raw=controller.read_text();old='  bool is_success = m_priority_buffer.enqueue(req);';new="  // Maintenance targets may be cached during init(), before channel IDs are\n  // assigned. Like ordinary send(), stamp this controller's current channel.\n  req.addr_vec[0] = m_channel_id;\n  bool is_success = m_priority_buffer.enqueue(req);"
if new not in raw:
 if raw.count(old)!=1:raise ValueError('unexpected upstream priority admission')
 controller.write_text(raw.replace(old,new,1))
run(a.cmake,'-S',root,'-B',root/'build','-DRAMULATOR_PYTHON_BINDINGS=OFF','-DCMAKE_CXX_FLAGS=-DFMT_CONSTEVAL=')
run(a.cmake,'--build',root/'build','-j',a.jobs)
(root/'elasticy-build.json').write_text(json.dumps({'revision':rev,'patches':['dependent template qualifier in param.h','stamp channel identity on maintenance requests'],'cxx_flags':['-DFMT_CONSTEVAL='],'platform':platform.platform()},indent=2)+'\n')
