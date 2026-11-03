#!/usr/bin/env python3
"""Equal-byte, 1/2/4/8/16-reader real Bluesim technology sweep, with native-byte accounting."""
import argparse, concurrent.futures, csv, json, os, re, subprocess, sys, time
from pathlib import Path
from contract import fingerprint, sha256
PRESETS=('hbm1','hbm2','hbm3','hbm4','ddr3','ddr4','ddr5','gddr6','gddr7','lpddr5','lpddr6')
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--ramulator',type=Path,required=True);p.add_argument('--build',type=Path,required=True);p.add_argument('--out',type=Path,required=True)
p.add_argument('--presets',nargs='+',choices=PRESETS,default=list(PRESETS));p.add_argument('--readers',type=int,nargs='+',choices=[1,2,4,8,16],default=[1,2,4,8,16]);p.add_argument('--mib',type=int,default=256);p.add_argument('--jobs',type=int,default=4);p.add_argument('--period-fs',type=int,default=1000000)
a=p.parse_args();here=Path(__file__).resolve().parent;build=a.build.resolve();root=a.ramulator.resolve();out=a.out.resolve();out.mkdir(parents=True,exist_ok=True)
assert a.mib>0 and a.jobs>0 and a.period_fs>0
stamp=json.loads((build/'build.json').read_text());assert stamp['sources']==fingerprint(here.parents[1]), 'stale benchmark sources'
assert all(sha256(build/k)==v for k,v in stamp['binaries'].items()), 'stale benchmark binary'
assert subprocess.check_output(['git','-C',str(root),'rev-parse','HEAD'],text=True).strip()==stamp['ramulator_revision']
assert sha256(root/('libramulator.dylib' if (root/'libramulator.dylib').exists() else 'libramulator.so'))==stamp['ramulator_library_sha256'], 'upstream library changed'
(out/'build.json').write_text(json.dumps(stamp,indent=2)+'\n')
env=dict(os.environ,PYTHONPATH=str(root/'python'),RAMULATOR_FABRIC_PERIOD_FS=str(a.period_fs));env.pop('RAMIO_TRACE_DIR',None)
def run(cmd,path,e):
 with path.open('w') as f:
  cp=subprocess.run(list(map(str,cmd)),env=e,cwd=out,stdout=f,stderr=subprocess.STDOUT)
 if cp.returncode: raise RuntimeError(f'{path}: exit {cp.returncode}')
 return path.read_text()
meta={};configs={}
for name in a.presets:
 d=out/name;d.mkdir(exist_ok=True);config=d/'memory.json'
 run([sys.executable,here/'memory_config.py','--preset',name,'--out',config],d/'config.log',env)
 configs[name]=config;meta[name]=json.loads(config.with_suffix('.meta.json').read_text())
 e=dict(env,ELASTICY_RAMULATOR_CONFIG=str(config))
 for exe,marker in [('backend-test','RAMIO_BACKEND_PASS'),('native-test','RAMIO_NATIVE_PASS')]:
  assert marker in run([build/exe],d/(exe+'.log'),e)

def measure(pair):
 name,n=pair;d=out/name;e=dict(env,ELASTICY_RAMULATOR_CONFIG=str(configs[name]),RAMIO_TEST_READERS=str(n),RAMIO_TEST_TILES=str(a.mib*2048//n),RAMIO_TEST_STALL='0')
 started=time.monotonic();log=run([build/'sim'],d/f'bsv-{n}.log',e)
 m=re.search(r'RAMIO_BSV_PASS readers=(\d+) tiles=(\d+) cycles=(\d+)',log)
 stats=re.search(r'RAMIO_STATS cycles=(\d+) bursts=(\d+) returns=(\d+)',log)
 physical=re.search(r'RAMIO_PHYSICAL transactions=(\d+) bytes=(\d+) native_bytes=(\d+) joined_bursts=(\d+)',log)
 count=a.mib*2048;useful=a.mib*2**20
 assert m and stats and physical and int(m[1])==n and int(m[2])==count
 assert int(stats[2])==int(stats[3])==count*16
 assert int(physical[2])==useful, 'duplicate physical reads or transfer padding in aligned benchmark'
 cycles=int(m[3])-256;gbps=useful/cycles*1e6/a.period_fs
 row=dict(preset=name,readers=n,mib=a.mib,cycles=cycles,initialization_cycles=256,gbps=gbps,
          attainment=gbps/meta[name]['payload_peak_gbps'],raw_attainment=gbps/meta[name]['raw_peak_gbps'],
          physical_transactions=int(physical[1]),physical_bytes=int(physical[2]),useful_bytes=useful,
          padding_bytes=int(physical[2])-useful,native_transaction_bytes=int(physical[3]),wall_seconds=time.monotonic()-started)
 (d/f'result-{n}.json').write_text(json.dumps(row,indent=2)+'\n');print(json.dumps(row),flush=True);return row
rows=[];errors=[]
with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:
 futures={pool.submit(measure,(name,n)):(name,n) for name in a.presets for n in a.readers}
 for future in concurrent.futures.as_completed(futures):
  try: rows.append(future.result())
  except Exception as ex: errors.append(dict(case=futures[future],error=str(ex)));print('FAILED',errors[-1],flush=True)
  (out/'results.json').write_text(json.dumps(dict(configurations=meta,measurements=rows,errors=errors),indent=2)+'\n')

def validate(name):
 d=out/name;e=dict(env,ELASTICY_RAMULATOR_CONFIG=str(configs[name]),RAMIO_TEST_READERS='16',RAMIO_TEST_TILES='512',RAMIO_TEST_STALL='2000000')
 assert 'RAMIO_BSV_PASS' in run([build/'sim'],d/'backpressure.log',e)
 # Exact address coverage of a 1 MiB two-reader stream, including native coalescing.
 trace=d/'trace';trace.mkdir(exist_ok=True)
 e.update(RAMIO_TEST_READERS='2',RAMIO_TEST_TILES='1024',RAMIO_TEST_STALL='0',RAMIO_TRACE_DIR=str(trace))
 assert 'RAMIO_BSV_PASS' in run([build/'sim'],d/'address-trace.log',e)
 addresses={k:[] for k in ('burst','native')}
 with (trace/'chiplet-0.csv').open() as f:
  for row in csv.DictReader(f):
   if row['event'] in addresses: addresses[row['event']].append(int(row['address']))
 checks={}
 for event,step in [('burst',32),('native',meta[name]['transaction_bytes'])]:
  actual=addresses[event];expected=set(range(0,2**20,step))
  assert len(actual)==len(set(actual)) and set(actual)==expected,(name,event,'address coverage failed')
  checks[event]=dict(unique=len(actual),duplicates=0,missing=0)
 report=dict(backpressure_pass=True,address_coverage=checks,trace_sha256=sha256(trace/'chiplet-0.csv'))
 (d/'validation.json').write_text(json.dumps(report,indent=2)+'\n');print('VALIDATED',name,flush=True)
 return name,report
validation={}
with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:
 for name,report in pool.map(validate,a.presets):validation[name]=report
report=dict(scope='real 16-reader BSV fabric + isolated Ramulator; IO read microbenchmark, not full-layer or synthesized adapter',
            fabric_period_fs=a.period_fs,configurations=meta,measurements=sorted(rows,key=lambda r:(a.presets.index(r['preset']),r['readers'])),validation=validation,errors=errors)
(out/'results.json').write_text(json.dumps(report,indent=2)+'\n')
with (out/'results.csv').open('w') as f:
 w=csv.DictWriter(f,fieldnames=list(rows[0]));w.writeheader();w.writerows(report['measurements'])
if errors:sys.exit(1)
print('PRESET_SWEEP_PASS',out,flush=True)
