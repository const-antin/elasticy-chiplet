#!/usr/bin/env python3
"""Native declared invocation-rank regression; not a full-fabric measurement."""
from pathlib import Path
import argparse,os,subprocess,json,hashlib
ROOT=Path(__file__).resolve().parents[1]
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--build-dir',type=Path,required=True);p.add_argument('--compiler-bin',type=Path);a=p.parse_args()
 r=a.build_dir.resolve();r.mkdir(parents=True,exist_ok=False);e=ROOT/'elasticy'
 fixture=e/'test/SCU/elements/AddressStreamDeclaredRankTest.bsv';top='mkAddressStreamDeclaredRankTest'
 paths=[str(d) for b in [e/'src',e/'bsc-contrib/Libraries'] for d,ds,fs in os.walk(b)]+[str(e/'res'),'+']
 env=dict(os.environ,LC_ALL='C')
 if a.compiler_bin:env['PATH']=str(a.compiler_bin.resolve())+os.pathsep+env['PATH']
 cmd=['make','b_compile_mono','b_link','TOPFILE='+str(fixture),'TOPMODULE='+top,'BUILD_ROOT='+str(r/'build'),'B_SIM_BUILD_DIR='+str(r/'build/cache'),'BIN_DIR='+str(r/'build/bin'),'BSC_PATHS=-p '+':'.join(paths),'BSC_DEFS=-D SIM_SCALAR_BITS=16','BSC_LINK_FLAGS=-parallel-sim-link 3 -Xc++ -O0','NPROC=3']
 proof=dict(command=cmd,fixture_sha256=sha(fixture),address_stream_sha256=sha(e/'src/SCU/elements/AddressStream.bsv'))
 (r/'inputs.json').write_text(json.dumps(proof,indent=2)+'\n')
 with (r/'build.log').open('x') as log:subprocess.run(cmd,cwd=e,env=env,stdout=log,stderr=subprocess.STDOUT,check=True)
 binary=r/'build/bin'/(top+'_b_sim')
 with (r/'run.log').open('x') as log:subprocess.run([str(binary)],cwd=r,env=env,stdout=log,stderr=subprocess.STDOUT,timeout=60,check=True)
 text=(r/'run.log').read_text();assert 'PASS declared invocation rank: two configs, 256 exact addresses/data, stops 3 then 4, two Ends' in text
 assert not any(word in text for word in ['FAIL','ERROR','MISMATCH'])
 assert proof['fixture_sha256']==sha(fixture) and proof['address_stream_sha256']==sha(e/'src/SCU/elements/AddressStream.bsv')
 proof.update(passed=True,log_sha256=sha(r/'run.log'),binary_sha256=sha(binary.with_suffix('.so')))
 (r/'result.json').write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps(proof,indent=2))
if __name__=='__main__':main()
