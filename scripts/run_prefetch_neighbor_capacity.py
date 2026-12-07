#!/usr/bin/env python3
"""Build real IO-PSG tests against the candidate hardware; no payload RAM added."""
import argparse,hashlib,json,os,re,subprocess,time,shutil,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
def main():
 ap=argparse.ArgumentParser();ap.add_argument('--top',default='IOPrefetchNeighborCapacityTest');ap.add_argument('--name');ap.add_argument('--skip-build',action='store_true');ap.add_argument('--grid2',action='store_true');ap.add_argument('flags',nargs='*');a=ap.parse_args()
 # BSC's final linker output path must not contain spaces.
 alias=Path(os.environ.get('IO_PREFETCH_BUILD_ALIAS','/tmp/io-prefetch-neighbor'))
 assert alias.resolve()==ROOT
 b=alias/('build-grid2' if a.grid2 else 'build');c=b/'cache';e=alias/'elasticy';top='mk'+a.top;name=a.name or a.top;binary=b/(top+'_sim')
 b.mkdir(parents=True,exist_ok=True);c.mkdir(exist_ok=True)
 env=dict(os.environ,LC_ALL='C',LANG='C')
 if a.grid2:
  native_bin=b/'native-bin';native_bin.mkdir(exist_ok=True);wrapper=native_bin/'c++'
  if not wrapper.exists():wrapper.symlink_to(ROOT/'scripts/prefetch_native_cxx.py')
  env['IO_PREFETCH_REAL_CXX']=shutil.which('c++');env['PATH']=str(native_bin)+':'+env['PATH']
 paths=['+']+[str(p) for p in (e/'src').rglob('*') if p.is_dir()]+[str(e/'src'),str(e/'test/SCU/Groups'),str(e/'test/SMU'),str(e/'test')]
 fixture=e/'test/SCU/Groups'/(a.top+'.bsv')
 if not fixture.exists():fixture=e/'test/SMU'/(a.top+'.bsv')
 if not fixture.exists():fixture=e/'test'/(a.top+'.bsv')
 hashes={str(p.relative_to(e)):hashlib.sha256(p.read_bytes()).hexdigest() for p in (e/'src').rglob('*') if p.is_file()}
 build_stamp=b/(top+'-build-stamp.json')
 expected={'sources':hashes,'fixture_sha256':hashlib.sha256(fixture.read_bytes()).hexdigest()}
 if a.skip_build:
  previous=json.loads(build_stamp.read_text())
  assert all(previous[k]==v for k,v in expected.items()),'sources changed since build'
  assert previous['binary_sha256']==hashlib.sha256(Path(str(binary)+'.so').read_bytes()).hexdigest()
 definitions=[]
 if a.grid2:
  for d in ['CHIPLET_SYSTEM','CHIPLET_GRID_N=2','CHIPLET_GRID_X=1','CHIPLET_GRID_Y=1','CHIPLET_IO_PMU','PMU_FIFO_PAGE_SLOTS=4096']:definitions+=['-D',d]
 if not a.skip_build:
  with (b/(name+'-build.log')).open('w') as f:
   for cmd in [ ['bsc','+RTS','-K3G','-RTS','-aggressive-conditions','-keep-fires','-Xcpp','-Wno-invalid-pp-token','-cpp','-u','-sim','-g',top,'-bdir',str(c),'-simdir',str(c),'-info-dir',str(c),'-p',':'.join(paths),'-D','ADDRESS_STREAM_EXTERNAL_MEMORY','-D','SIM_SCALAR_BITS=16','-D','IO_PMU_TRACE',*definitions,'-steps-max-intervals','10000000',str(fixture)], ['bsc','+RTS','-K3G','-RTS','-sim','-e',top,'-bdir',str(c),'-simdir',str(c),'-p',str(c)+':+','-parallel-sim-link','3','-Xc++','-O1' if a.grid2 else '-O0','-o',str(binary)] ]:
    subprocess.run(cmd,cwd=e,env=env,stdout=f,stderr=subprocess.STDOUT,check=True)
  log=(b/(name+'-build.log')).read_text();assert 'can never fire' not in log
 stamp={'sources':hashes,'fixture':str(fixture),'fixture_sha256':hashlib.sha256(fixture.read_bytes()).hexdigest(),'binary_sha256':hashlib.sha256(Path(str(binary)+'.so').read_bytes()).hexdigest(),'flags':a.flags,'defines':definitions,'grid_n':2 if a.grid2 else None}
 if not a.skip_build:build_stamp.write_text(json.dumps(stamp,indent=2)+'\n')
 command=[str(binary),*a.flags]
 if a.grid2 and sys.platform=='darwin':
  lib=Path(subprocess.check_output(['bluetcl'],input='puts $env(BLUESPECDIR)\n',text=True,env=env).strip())
  shim=b/'bluesim-large-stack.dylib'
  subprocess.run(['clang','-dynamiclib','-O2',str(ROOT/'scripts/bluesim_large_stack.c'),'-o',str(shim)],check=True)
  env['BLUESPECDIR']=str(lib);env['DYLD_INSERT_LIBRARIES']=str(shim);env['DYLD_LIBRARY_PATH']=str(lib/'SAT')
  command=[str(lib.parent/'bin/core/bluetcl'),str(lib/'tcllib/bluespec/bluesim.tcl'),'-quiet','--',str(binary)+'.so',top,*a.flags]
  stamp['host_worker_stack_bytes']=16777216;stamp['host_stack_shim_sha256']=hashlib.sha256(shim.read_bytes()).hexdigest()
 start=time.monotonic()
 with (b/(name+'.log')).open('w') as f:subprocess.run(command,cwd=e,env=env,stdout=f,stderr=subprocess.STDOUT,timeout=2400 if a.grid2 else 180,check=True)
 s=(b/(name+'.log')).read_text();assert re.search(r'(?m)^PASS',s) and not re.search(r'(?im)fatal|^FAIL|^Error:',s)
 if a.top=='PMUFifoSaturatedReplayTest':
  check=b/(name+'-accounting.log')
  with check.open('w') as f:subprocess.run([str(binary),'-f',str(ROOT/'scripts/check_prefetch_replay_capacity.tcl')],cwd=e,env=env,stdout=f,stderr=subprocess.STDOUT,timeout=180,check=True)
  accounting=check.read_text()
  assert 'PASS FIFO_REPLAY' in accounting and 'PASS CAPACITY_ACCOUNTING' in accounting and not re.search(r'(?im)^Error:|violated|fatal',accounting)
  stamp['accounting_log_sha256']=hashlib.sha256(check.read_bytes()).hexdigest()
 stamp['native_overrides']=[json.loads(p.read_text()) for p in c.glob('*-native-flags.json')]
 stamp['wall_seconds']=time.monotonic()-start;stamp['log_sha256']=hashlib.sha256(s.encode()).hexdigest()
 assert hashes=={str(p.relative_to(e)):hashlib.sha256(p.read_bytes()).hexdigest() for p in (e/'src').rglob('*') if p.is_file()}
 (b/(name+'-provenance.json')).write_text(json.dumps(stamp,indent=2)+'\n');print(name,'PASS',stamp['wall_seconds'])
if __name__=='__main__':main()
