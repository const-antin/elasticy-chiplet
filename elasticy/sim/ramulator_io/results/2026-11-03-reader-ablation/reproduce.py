#!/usr/bin/env python3
"""Rebuild each BSV ablation against the same pinned Ramulator and HBM config."""
import argparse,json,os,shutil,subprocess,sys
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--ramulator',type=Path,required=True);p.add_argument('--out',type=Path,required=True);p.add_argument('--stages',nargs='+',choices=['baseline','endpoint','both'],default=['baseline','endpoint','both']);p.add_argument('--mib',nargs='+',type=int,default=[64,256]);p.add_argument('--readers',nargs='+',type=int,default=[2,4]);a=p.parse_args()
here=Path(__file__).resolve().parent;io=here.parents[1];root=a.ramulator.resolve();out=a.out.resolve();out.mkdir(parents=True,exist_ok=True)
assert subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip()==(io/'UPSTREAM_REVISION').read_text().strip()
env=dict(os.environ,LC_ALL='C',LANG='C',GHCRTS=os.environ.get('GHCRTS', '-M4G -K3G -A16M -c0'));env.pop('RAMIO_TRACE_DIR',None)
def run(cmd,log):
 print(log,flush=True)
 with log.open('w') as f:subprocess.run(list(map(str,cmd)),env=env,stdout=f,stderr=subprocess.STDOUT,check=True,cwd=out)
flags=['-std=c++20','-O2','-fPIC','-DFMT_CONSTEVAL=','-I'+str(root/'src'),'-I'+str(root/'ext/fmt/include'),'-I'+str(here/'sources')]
run(['c++',*flags,'-c',here/'sources/ramulator_io.cpp','-o',out/'bridge.o'],out/'bridge-build.log')
run(['c++',*flags,'-DRAMIO_BSV_LINK','-c',here/'sources/backend_test.cpp','-o',out/'support.o'],out/'support-build.log')
for stage in a.stages:
 d=out/stage;d.mkdir(exist_ok=True);b=d/'build';b.mkdir(exist_ok=True)
 shutil.copy2(here/'sources/ReadFabricTest.bsv',d)
 shutil.copy2(here/'sources'/('final' if stage=='both' else 'baseline')/'ChipletReadFabric.bsv',d)
 shutil.copy2(here/'sources'/('baseline' if stage=='baseline' else 'final')/'RamulatorEndpoint.bsv',d)
 common=['-sim','-p',str(d)+':+','-bdir',b,'-simdir',b,'-info-dir',b]
 run(['bsc','-u',*common,'-g','mkReadFabricTest',d/'ReadFabricTest.bsv'],d/'build.log')
 run(['bsc',*common,'-e','mkReadFabricTest','-Xc++','-O1','-L',root,'-l','ramulator','-Xl','-Wl,-rpath,'+str(root),'-o',d/'sim',out/'bridge.o',out/'support.o'],d/'link.log')
 subprocess.run([sys.executable,str(here/'measure.py'),'--sim',str(d/'sim'),'--config',str(here/'hbm3.json'),'--out',str(d/'measurements'),'--mib',*map(str,a.mib),'--readers',*map(str,a.readers)],env=env,check=True)
