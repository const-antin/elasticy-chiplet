#!/usr/bin/env python3
"""Real IO data, metadata, backpressure and reconfiguration for every preset."""
import argparse, concurrent.futures, json, os, subprocess
from pathlib import Path
from contract import sha256
p=argparse.ArgumentParser();p.add_argument('--ramulator',type=Path,required=True);p.add_argument('--build',type=Path,required=True);p.add_argument('--configs',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args()
here=Path(__file__).resolve().parent;elasticy=here.parents[1];root=a.ramulator.resolve();build=a.build.resolve();out=a.out.resolve();out.mkdir(parents=True,exist_ok=True)
env=dict(os.environ,GHCRTS=os.environ.get('GHCRTS','-M8G -K3G -A16M -c0'),LC_ALL='C',LANG='C')
paths=sorted({str(p.parent) for tree in ('src','res','bsc-contrib/Libraries') for p in (elasticy/tree).rglob('*.bsv')})
common=['-sim','-p',':'.join([str(here),*paths,'+']),'-bdir',out,'-simdir',out,'-info-dir',out]
def run(args,path,e=env):
 with path.open('w') as f:subprocess.run(list(map(str,args)),env=e,cwd=out,stdout=f,stderr=subprocess.STDOUT,check=True)
 return path.read_text()
top='mkTechnologyIOReadMemoryTest';bsc=os.environ.get('BSC','bsc')
s=run([bsc,'-u',*common,'-cpp','-Xcpp','-Wno-invalid-pp-token','-D','RAMULATOR_IO','-D','SIM_SCALAR_BITS=1','-g',top,here/'TechnologyIOReadMemoryTest.bsv'],out/'build.log');assert 'G0021' not in s
run([bsc,*common,'-e',top,'-Xc++','-O1','-L',root,'-l','ramulator','-Xl','-Wl,-rpath,'+str(root),'-o',out/'sim',build/'ramulator_io.o'],out/'link.log')
regions=[]
for fid,metadata in ((7,True),(8,False)):
 bits=32 if metadata else 256;path=out/f'{fid}.hex';path.write_text(''.join(f'{(4096 if metadata else 8192)+i:0{bits//4}x}\n' for i in range(200)))
 regions.append(dict(chiplet=0,file_id=fid,base=0 if metadata else 4096,size=4096 if metadata else 200*512,simulation_scalar_bits=1,metadata=metadata,synthetic=False,path=str(path)))
layout=out/'layout.json';layout.write_text(json.dumps(dict(regions=regions)))
def test(config):
 name=config.parent.name;e=dict(env,ELASTICY_RAMULATOR_CONFIG=str(config),ELASTICY_IO_LAYOUT=str(layout))
 log=run([out/'sim'],out/(name+'.log'),e);assert 'RAMIO_IO_ADAPTER_PASS' in log,name
 print('IO_PASS',name,flush=True);return name,dict(pass_=True,config_sha256=sha256(config),log_sha256=sha256(out/(name+'.log')))
with concurrent.futures.ThreadPoolExecutor(3) as pool:results=dict(pool.map(test,sorted(a.configs.resolve().glob('*/memory.json'))))
(out/'results.json').write_text(json.dumps(dict(results=results,source_sha256=sha256(here/'TechnologyIOReadMemoryTest.bsv'),bridge_sha256=sha256(build/'ramulator_io.o'),sim_sha256=sha256(out/'sim.so')),indent=2)+'\n')
