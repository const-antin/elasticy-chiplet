#!/usr/bin/env python3
"""Native per-request memory-service identity regression.

Checks file-ID changes without reconfiguration, ordered responses under
backpressure, real metadata in mock-tensor mode, and exact write destinations.
This is a component test, not a full-fabric completion or MBU measurement.
"""
import argparse,hashlib,json,os,re,subprocess
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
E=ROOT/'elasticy'
TOP='mkMemoryEndpointTest'
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 p=argparse.ArgumentParser(description=__doc__)
 p.add_argument('--build-dir',type=Path,required=True,help='New output directory; existing results are never overwritten')
 p.add_argument('--compiler-bin',type=Path,help='Optional directory containing the qualified bsc wrapper')
 a=p.parse_args();r=a.build_dir.resolve();r.mkdir(parents=True,exist_ok=False)
 fixture=E/'test/SCU/MemoryEndpointTest.bsv'
 sources={str(f.relative_to(E)):sha(f) for base in ['src','res','bsc-contrib/Libraries'] for f in (E/base).rglob('*') if f.is_file() and f.suffix in ('.bsv','.bsvh','.h','.c','.cpp','.cxx','.mk')}
 before=dict(source_sha256=sources,fixture_sha256=sha(fixture),runner_sha256=sha(Path(__file__)))
 for k in range(2):(r/f'file{k}.hex').write_text(''.join(f'{0x11+16*k+i:016x}\n' for i in range(2)))
 (r/'file2.hex').write_text('')
 (r/'PathForId.bsv').write_text('package PathForId;\nInteger numPathIds=3;\nfunction String pathForId(Bit#(2) id);\ncase(id)\n'+''.join(f"2'd{k}: return {json.dumps(str(r/f'file{k}.hex'))};\n" for k in range(3))+'default:return "invalid";\nendcase\nendfunction\nendpackage\n')
 paths=[str(r)]+[str(path) for base in [E/'src',E/'bsc-contrib/Libraries'] for path,ds,fs in os.walk(base)]+[str(E/'res'),'+']
 env=dict(os.environ,LC_ALL='C')
 if a.compiler_bin:env['PATH']=str(a.compiler_bin.resolve())+os.pathsep+env['PATH']
 cmd=['make','b_compile_mono','b_link','TOPFILE='+str(fixture),'TOPMODULE='+TOP,'BUILD_ROOT='+str(r/'build'),'B_SIM_BUILD_DIR='+str(r/'build/cache'),'BIN_DIR='+str(r/'build/bin'),'BSC_PATHS=-p '+':'.join(paths),'BSC_DEFS=-D SIM_SCALAR_BITS=16 -D RAMULATOR_IO','BSC_LINK_FLAGS=-parallel-sim-link 3 -Xc++ -O0','NPROC=3']
 (r/'inputs.json').write_text(json.dumps(dict(inputs=before,command=cmd),indent=2)+'\n')
 with (r/'build.log').open('x') as log:subprocess.run(cmd,cwd=E,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
 assert sources=={n:sha(E/n) for n in sources} and sha(fixture)==before['fixture_sha256'],'sources changed during build'
 binary=r/'build/bin'/f'{TOP}_b_sim';results={}
 for name,flags in [('real',[]),('mock',['+mock-tensor-reads','+mock-tensor-reads-address'])]:
  logpath=r/(name+'.log')
  with logpath.open('x') as log:subprocess.run([str(binary),*flags],cwd=r,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=120,check=True)
  s=logpath.read_text();assert 'PASS MEMORY_ENDPOINT reads=6 writes=2' in s and not re.search(r'(?im)fatal|timeout|corruption|^FAIL',s)
  assert (r/'file2.hex').read_text().splitlines()==['000000000000abc6','000000000000abc7']
  results[name]=dict(passed=True,log_sha256=sha(logpath))
 result=dict(cases=results,binary_sha256=sha(binary.with_suffix('.so')),inputs_sha256=sha(r/'inputs.json'),scope=__doc__)
 (r/'result.json').write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result,indent=2))
if __name__=='__main__':main()
