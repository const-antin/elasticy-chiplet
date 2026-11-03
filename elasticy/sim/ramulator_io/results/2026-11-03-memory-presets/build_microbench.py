#!/usr/bin/env python3
"""Build the unchanged 16-reader fabric with technology-neutral timing adapter."""
import argparse, json, os, subprocess
from pathlib import Path
from contract import fingerprint, sha256
p=argparse.ArgumentParser();p.add_argument('--ramulator',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
here=Path(__file__).resolve().parent;elasticy=here.parents[1];root=a.ramulator.resolve();out=a.out.resolve();out.mkdir(parents=True,exist_ok=True)
actual=subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip()
assert actual==(here/'UPSTREAM_REVISION').read_text().strip()
env=dict(os.environ,GHCRTS=os.environ.get('GHCRTS','-M8G -K3G -A16M -c0'),LC_ALL='C',LANG='C')
def run(args,name):
 print(name,flush=True)
 with (out/(name+'.log')).open('w') as f:subprocess.run(list(map(str,args)),env=env,cwd=out,stdout=f,stderr=subprocess.STDOUT,check=True)
flags=['-std=c++20','-O2','-fPIC','-DFMT_CONSTEVAL=','-I'+str(root/'src'),'-I'+str(root/'ext/fmt/include')]
run(['c++',*flags,'-c',here/'ramulator_io.cpp','-o',out/'ramulator_io.o'],'bridge-build')
libs=[out/'ramulator_io.o','-L'+str(root),'-Wl,-rpath,'+str(root),'-lramulator']
for name,source in [('backend-test','backend_test.cpp'),('reference','throughput_reference.cpp'),('native-test','native_transaction_test.cpp')]:
 run(['c++',*flags,here/source,*libs,'-o',out/name],name+'-build')
run(['c++',*flags,'-DRAMIO_BSV_LINK','-c',here/'backend_test.cpp','-o',out/'test-support.o'],'support-build')
paths=sorted({str(p.parent) for tree in ('src','res','bsc-contrib/Libraries') for p in (elasticy/tree).rglob('*.bsv')})
common=['-sim','-p',':'.join([str(here),*paths,'+']),'-bdir',out,'-simdir',out,'-info-dir',out]
bsc=os.environ.get('BSC','bsc')
run([bsc,'-u',*common,'-g','mkReadFabricTest',here/'ReadFabricTest.bsv'],'bsv-build')
assert 'G0021' not in (out/'bsv-build.log').read_text(), 'never-firing BSV rule'
run([bsc,*common,'-e','mkReadFabricTest','-Xc++','-O1','-L',root,'-l','ramulator','-Xl','-Wl,-rpath,'+str(root),'-o',out/'sim',out/'ramulator_io.o',out/'test-support.o'],'bsv-link')
(out/'build.json').write_text(json.dumps(dict(sources=fingerprint(elasticy),ramulator_revision=actual,ramulator_library_sha256=sha256(root/('libramulator.dylib' if (root/'libramulator.dylib').exists() else 'libramulator.so')),binaries={k:sha256(out/k) for k in ('sim','sim.so','reference','backend-test','native-test')},scope='16-reader real BSV timing microbenchmark; not a full-layer gate'),indent=2)+'\n')
print('BUILD_PASS',flush=True)
