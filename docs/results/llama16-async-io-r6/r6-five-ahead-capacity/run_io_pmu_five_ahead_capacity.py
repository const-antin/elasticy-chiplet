#!/usr/bin/env python3
"""Five future configurations exceed the existing PMU capacity: native regression.

The PMU stores1024 of1280 future tiles before old A becomes ready. The remaining
256 stores wait for capacity. The existing IO response window is retained.
This checks native payload/End completion and capacity, not full-layer MBU.
"""
import argparse
import collections
import hashlib
import json
import re
import subprocess
from pathlib import Path

import run_io_pmu_async_phased as phase
from audit_io_prefetch_issue import audit as audit_issue
from audit_pmu_tile_credits import audit as audit_credits

TOP='mkIOPmuFiveAheadCapacityTest'
FIXTURE='test/SCU/Groups/IOPmuFiveAheadCapacityTest.bsv'
CASES={'same-phase':['+same-phase'], 'different-phases':[]}

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def verify(text):
    assert not re.search(r'(?im)^FAIL(?:ED)?\b|^Error:|fatal|timeout|mismatch',text)
    assert 'PASS IO_PMU_ASYNC_FULL_PAYLOAD' in text and 'configs=6 reads=1280' in text
    requests=[tuple(map(int,row)) for row in re.findall(
        r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]',text)]
    assert len(requests)==1280 and len({r[0] for r in requests})==1280
    assert [r[2] for r in requests]==[72+k*4096+i*8 for k in range(1,6) for i in range(256)]
    assert all(r[3]==64 for r in requests)
    stores=[tuple(map(int,row)) for row in re.findall(
        r'DB_STORE cycle=(\d+) config=(\d+) port=(\d+) end=(\d+) occupied=(\d+)',text)]
    assert stores and max(r[4] for r in stores)==1024
    assert all(0<=r[4]<=1024 and r[2]==0 for r in stores)
    payload=[r for r in stores if r[3]==0]
    assert collections.Counter(r[1] for r in payload)==collections.Counter({k:256 for k in range(1,6)})
    assert collections.Counter(r[1] for r in stores if r[3]==1)==collections.Counter({k:1 for k in range(1,6)})
    assert collections.Counter(r[1] for r in payload if r[0]<2000)==collections.Counter({k:256 for k in range(1,5)})
    retired=[tuple(map(int,row)) for row in re.findall(r'DB_STATE cycle=(\d+) config=(\d+) event=output_retired',text)]
    assert [k for _,k in retired]==list(range(6))
    first_f=min(r[0] for r in payload if r[1]==5)
    assert first_f>retired[0][0]
    sent=[int(i) for i in re.findall(r'INPUT_CLOSE_SENT cycle=\d+ index=(\d+)',text)]
    assert sent==list(range(65))
    traffic=[json.loads(row) for row in re.findall(r'^MEMORY_TRAFFIC (.*)$',text,re.M)]
    assert len(traffic)==1
    assert traffic[0]['storage_spill_write_tiles']==traffic[0]['storage_reload_read_tiles']==0
    issue=audit_issue(text)
    assert set(issue['counts'])<={'issued','no_matching_read_credit'},issue['counts']
    credits=audit_credits(text)
    return dict(passed=True,future_configs=5,future_tiles=1280,early_stored_tiles=1024,
                pmu_capacity_tiles=1024,fifth_first_store_cycle=first_f,
                old_A_output_retired_cycle=retired[0][0],pmu_traffic=traffic[0],
                request_audit=issue,credit_event_audit=credits,
                full_layer_proven=False,four_state_complete_layer_proven=False)

def inputs():
    result=phase.inputs()
    result['source_sha256'][FIXTURE]=sha(phase.hw.E/FIXTURE)
    result['verifier_sha256']={name:sha(Path(__file__).parent/name) for name in
        ('run_io_pmu_five_ahead_capacity.py','run_io_pmu_async_phased.py',
         'run_io_pmu_shared_storage.py','audit_io_prefetch_issue.py','audit_pmu_tile_credits.py')}
    return result

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir',type=Path,default=Path('build/io-pmu-five-ahead-capacity'))
    parser.add_argument('--skip-build',action='store_true')
    parser.add_argument('--audit-run',type=Path,help='Recheck archived native logs; does not verify current repository hardware')
    parser.add_argument('--report',type=Path)
    args=parser.parse_args();hw=phase.hw
    if args.audit_run:
        assert not args.skip_build
        root=args.audit_run.resolve();state=json.loads((root/'state.json').read_text())
        assert state['stage']=='qualified' and set(state['cases'])==set(CASES)
        assert sha(root/'IOPmuFiveAheadCapacityTest.bsv')==state['fixture_sha256']
        for name in CASES:assert sha(root/(name+'.log'))==state['cases'][name]['log_sha256']
        provenance=dict(archived_state_sha256=sha(root/'state.json'),current_repository_sources_verified=False)
    else:
        root=(hw.E/args.build_dir).resolve();root.mkdir(parents=True,exist_ok=True)
        hw.BUILD=root;hw.DEFS+=phase.DEFINES;before=inputs()
        stamp=root/'five-ahead-capacity-build.json';binary=root/'bin'/(TOP+'_b_sim.so')
        if args.skip_build:
            previous=json.loads(stamp.read_text())
            assert previous['inputs']==before and previous['binary_sha256']==sha(binary),'stale build'
        else:
            hw.build(TOP,FIXTURE)
            assert inputs()==before,'sources changed during build'
            stamp.write_text(json.dumps(dict(inputs=before,binary_sha256=sha(binary)),indent=2)+'\n')
        for name,flags in CASES.items():
            with (root/(name+'.log')).open('w') as stream:
                subprocess.run([str(root/'bin'/(TOP+'_b_sim')),*flags,'+trace-memory-addresses'],
                               cwd=hw.E,stdout=stream,stderr=subprocess.STDOUT,check=True,timeout=180)
        assert inputs()==before,'sources changed during tests'
        provenance=dict(build_stamp_sha256=sha(stamp),sram=phase.footprint(root),current_repository_sources_verified=True)
    cases={name:dict(verify((root/(name+'.log')).read_text()),log_sha256=sha(root/(name+'.log'))) for name in CASES}
    result=dict(scope=__doc__,cases=cases,provenance=provenance,full_layer_proven=False)
    dest=args.report or (None if args.audit_run else root/'five-ahead-capacity-results.json')
    if dest:dest.write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(dict(passed=len(cases),report=str(dest) if dest else None,
                         current_repository_sources_verified=provenance['current_repository_sources_verified'])))

if __name__=='__main__':
    main()
