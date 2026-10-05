#!/usr/bin/env python3
"""Qualify both selected backends using shared builds and runtime variants."""
from pathlib import Path
import subprocess,os,itertools,re,json,argparse,hashlib
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,required=True)
args=parser.parse_args()
root=Path(__file__).resolve().parents[1];out=args.out.resolve();out.mkdir(parents=True,exist_ok=True)
inputs=sorted([*root.joinpath('elasticy/src').rglob('*.bsv'),*root.joinpath('elasticy/test/Cache').glob('*.bsv'),*root.joinpath('elasticy/res').glob('*.py'),root/'elasticy/res/Include_Makefile.mk'])
before={str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
obj=out/'portable-cache/ring-stimulus.o';obj.parent.mkdir(parents=True,exist_ok=True)
subprocess.run(['c++','-fPIC','-c',str(root/'scripts/fixtures/cache_passthrough_ring/ring_stimulus.cpp'),'-o',str(obj)],check=True)
records=[]
for backend in ['pmu','cache']:
 family=out/('pmu-throughput' if backend=='pmu' else 'portable-cache/hints-on')
 flags='-D SIM_SCALAR_BITS=4'+(' -D CACHE_L1_TILES=512 -D CACHE_L2_TILES=512 -D CACHE_NO_FETCH_WA' if backend=='cache' else '')
 comp='-aggressive-conditions -no-warn-action-shadowing -steps 400000000 -steps-max-intervals 80 +RTS -K3G -RTS -cpp'
 tops=[('test/PMUPassthroughThroughputTest.bsv','mkPMUPassthroughThroughputTest'), ('test/PMUParallel256HeadsTest.bsv','mkPMUParallel256HeadsTest') if backend=='pmu' else ('test/Cache/CacheParallel256HeadsTest.bsv','mkCacheParallel256HeadsTest')]
 if backend=='cache':tops += [('test/Cache/CachePMUShuffleCloseTest.bsv','mkCachePMUShuffleCloseTest'),('test/Cache/CacheParallelEndRetirementTest.bsv','mkCacheParallelEndRetirementTest')]
 else:tops += [('test/PMUParallelEndRetirementTest.bsv','mkPMUParallelEndRetirementTest')]
 tests=[(src,top,False) for src,top in tops]
 if backend=='cache':tests.append(('test/Cache/CachePMUShuffleCloseTest.bsv','mkCachePMUShuffleCloseTest',True))
 for src,top,wrapper in tests:
  label=top+('-wrapper' if wrapper else '')
  test_flags=flags+(' -D SHUFFLE_SYNTH_WRAPPER' if wrapper else '')
  # This define affects only the test package. Re-elaborate its top while
  # retaining the shared production backend build.
  if 'Shuffle' in top:
   for suffix in ['bo','ba']:(family/'bsv'/f'CachePMUShuffleCloseTest.{suffix}').unlink(missing_ok=True)
  cmd=['make','-C',str(root/'elasticy'),'b_compile_mono','b_link',f'TOPFILE={src}',f'TOPMODULE={top}',f'MEMORY_BACKEND={backend}',f'BSC_DEFS={test_flags}',f'B_SIM_BUILD_DIR={family}/bsv',f'BIN_DIR={family}/bin',f'BSC_COMP_FLAGS={comp}',f'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0 -Xl {out}/portable-cache/ring-stimulus.o']
  with (out/f'{backend}-{label}-build.log').open('w') as log:subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True)
  variants=[([],dict(os.environ))]
  if 'Shuffle' in top:variants=[([],dict(os.environ,CACHE_RING_TEST_MODE=str(k))) for k in range(3)]
  if 'EndRetirement' in top:variants=[([v for v,b in zip(['+linear','+two','+repeat2','+stall'],bits) if b],dict(os.environ)) for bits in itertools.product([False,True],repeat=4)]
  for k,(args,env) in enumerate(variants):
   path=out/f'{backend}-{label}-{k}.log'
   with path.open('w') as log:r=subprocess.run([str(family/'bin'/f'{top}_b_sim'),*args],env=env,cwd=root/'elasticy',stdout=log,stderr=subprocess.STDOUT)
   text=path.read_text();passed=r.returncode==0 and not re.search(r'(?im)^(FAIL(?:ED)?\b|ERROR:|FATAL\b|HARD TIMEOUT)',text) and bool(re.search(r'(?m)^PASS(?:ED|[ :])|^SHUFFLE_CLOSE_PASS',text))
   records.append(dict(backend=backend,top=top,wrapper=wrapper,variant=k,exit=r.returncode,passed=passed,log=str(path)))
   print(backend,label,k,'PASS' if passed else 'FAIL',flush=True)
   if not passed:raise RuntimeError(str(path))
after={str(p.relative_to(root)):hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
if before!=after:raise RuntimeError('Hardware inputs changed during qualification')
(out/'shared-build-qualification.json').write_text(json.dumps(dict(status='PASS',source_before=before,source_after=after,cases=records),indent=2)+'\n')
subprocess.run(['python3',str(root/'scripts/run_cache_main_regressions.py'),'--out',str(out/'portable-cache')],check=True)

