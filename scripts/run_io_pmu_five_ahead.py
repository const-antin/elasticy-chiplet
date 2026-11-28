#!/usr/bin/env python3
from pathlib import Path
import sys,json,re,hashlib,argparse
M=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser(description='Native IO/PMU proof: five ready future configurations load before old A starts.')
p.add_argument('--build-dir',type=Path,default=M/'elasticy/build/io-pmu-five-ahead')
p.add_argument('--skip-build',action='store_true',help='Reuse only a matching source/fixture/shared-library proof')
a=p.parse_args();R=a.build_dir.resolve();R.mkdir(parents=True,exist_ok=True)
FIXTURE=M/'elasticy/test/SCU/Groups/IOPmuFiveAheadTest.bsv'
sys.path.insert(0,str(M/'scripts'))
import run_io_pmu_shared_storage as hw
from audit_io_prefetch_issue import audit
from run_io_pmu_async_phased import inputs,footprint
hw.BUILD=R;hw.DEFS+=' -D DAM_PHASED_READS -D DAM_PHASED_CONFIG -D DAM_SPLIT_LOWER -D RAMULATOR_IO -D IO_ASYNC_DIAGNOSTICS'
fixture_before=hashlib.sha256(FIXTURE.read_bytes()).hexdigest()
before=inputs()
if a.skip_build:
 old=json.loads((R/'results.json').read_text())
 assert old['passed'] and old['inputs']==before and old['fixture_sha256']==fixture_before,'stale five-context sources'
 assert old['binary_sha256']==hashlib.sha256((R/'bin/mkIOPmuFiveAheadTest_b_sim.so').read_bytes()).hexdigest(),'stale five-context binary'
else:
 hw.build('mkIOPmuFiveAheadTest',str(FIXTURE))
assert inputs()==before and hashlib.sha256(FIXTURE.read_bytes()).hexdigest()==fixture_before
s=hw.run('mkIOPmuFiveAheadTest','five-ahead',['+same-phase','+trace-memory-addresses'])
assert 'PASS IO_PMU_ASYNC_FULL_PAYLOAD' in s and 'configs=6 reads=320' in s
issued=[int(t) for t in re.findall(r'\[AR_TRACE CC:(\d+)',s)]
assert len(issued)==320 and issued==list(range(issued[0],issued[0]+320)),issued
stored=[(int(t),int(k)) for t,k in re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=\d+ end=0 occupied=\d+',s) if int(t)<2000]
assert len(stored)==320
for k in range(1,6):assert sum(c==k for _,c in stored)==64
result=audit(s);assert set(result['counts'])<= {'issued','no_matching_read_credit'}
traffic=[json.loads(x) for x in re.findall(r'^MEMORY_TRAFFIC (.*)$',s,re.M)];assert len(traffic)==1
assert traffic[0]['storage_spill_write_tiles']==traffic[0]['storage_reload_read_tiles']==0
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
proof={'passed':True,'scope':'Actual integrated IO/PMU hardware, five future read configs before A readiness; not full Llama proof.','configs':6,'future_configs':5,'future_tiles':320,'first_request_cycle':issued[0],'last_request_cycle':issued[-1],'request_ii':1,'all_future_stored_before_A_ready':True,'per_future_tiles':64,'request_audit':result,'sram':footprint(R),'pmu_traffic':traffic[0],'fixture_sha256':sha(FIXTURE),'log_sha256':sha(R/'five-ahead.log'),'binary_sha256':sha(R/'bin/mkIOPmuFiveAheadTest_b_sim.so'),'inputs':before}
(R/'results.json').write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps({k:v for k,v in proof.items() if k not in ['inputs','request_audit','pmu_traffic']},indent=2))
