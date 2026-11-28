"""Reuse qualified R6 components to test five future IO configurations."""
import collections, datetime, fcntl, hashlib, json, os, re, shutil, subprocess, sys, traceback
from pathlib import Path

REPO=Path('/Users/hossfeld/git/kunle/elasticy-chiplet')
ROOT=Path('/tmp/llama-credit-hardware-v4')
SEED=ROOT/'io-demand-policy-v4b-test'
OUT=ROOT/'r6-five-ahead-capacity'
FIXTURE=ROOT/'IOPmuFiveAheadCapacityTest.bsv'
TOP='mkIOPmuFiveAheadCapacityTest'
sys.path.insert(0,str(REPO/'scripts'))
from audit_io_prefetch_issue import audit
from run_io_pmu_async_phased import footprint

def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def read(p):return json.loads(p.read_text())
def save(p,d):p.write_text(json.dumps(d,indent=2)+'\n')

def main():
    seed=read(SEED/'state.json');effective=read(SEED/'effective-inputs.json')
    assert seed['stage']=='qualified_private_candidate'
    assert sha(SEED/'bin/mkIOPmuDemandPolicyTest_b_sim.so')==seed['binary_sha256']
    fixture_sha=sha(FIXTURE)
    def verify_sources():
        for name,digest in effective['source_sha256'].items():
            row=effective['source_overrides'].get(name)
            path=Path(row['overlay']) if row else REPO/'elasticy'/name
            assert sha(path)==digest,('source drift',name)
        assert sha(FIXTURE)==fixture_sha
    verify_sources()
    OUT.mkdir(exist_ok=False)
    with (OUT/'owner.lock').open('x') as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        state=dict(pid=os.getpid(),stage='preparing',cases={},scope=__doc__,
                   fixture_sha256=fixture_sha,source_manifest_sha256=sha(SEED/'effective-inputs.json'))
        def checkpoint():
            state['updated_utc']=datetime.datetime.now(datetime.timezone.utc).isoformat()
            save(OUT/'state.json',state)
        checkpoint()
        try:
            shutil.copytree(SEED/'cache',OUT/'cache')
            save(OUT/'effective-inputs.json',effective)
            shutil.copyfile(FIXTURE,OUT/FIXTURE.name)
            replace={'TOPFILE':str(OUT/FIXTURE.name),'TOPMODULE':TOP,'BUILD_ROOT':str(OUT),
                     'B_SIM_BUILD_DIR':str(OUT/'cache'),'BIN_DIR':str(OUT/'bin')}
            cmd=[(a.split('=',1)[0]+'='+replace[a.split('=',1)[0]])
                 if '=' in a and a.split('=',1)[0] in replace else a for a in seed['command']]
            state.update(stage='building',command=cmd);checkpoint()
            env=dict(os.environ,LC_ALL='C',LANG='C')
            env['PATH']=str(REPO/'example/out/gpt_oss_8k_memory_latency_20261103/compiler/bin')+':'+env['PATH']
            with (OUT/'build.log').open('x') as log:
                child=subprocess.Popen(cmd,cwd=REPO/'elasticy',env=env,stdout=log,stderr=subprocess.STDOUT)
                state['child_pid']=child.pid;checkpoint()
                assert child.wait()==0,'native build failed'
            assert not re.search(r'can\s+never\s+fire',(OUT/'build.log').read_text())
            verify_sources()
            state.update(stage='running',sram=footprint(OUT),binary_sha256=sha(OUT/'bin'/f'{TOP}_b_sim.so'));checkpoint()
            for name,flags in [('same-phase',['+same-phase']),('different-phases',[])]:
                with (OUT/(name+'.log')).open('x') as log:
                    subprocess.run([str(OUT/'bin'/f'{TOP}_b_sim'),*flags,'+trace-memory-addresses'],
                                   cwd=REPO/'elasticy',stdout=log,stderr=subprocess.STDOUT,check=True,timeout=120)
                text=(OUT/(name+'.log')).read_text()
                assert 'PASS IO_PMU_ASYNC_FULL_PAYLOAD' in text and 'configs=6 reads=1280' in text
                assert not re.search(r'(?im)^FAIL|^Error:|fatal|timeout|mismatch',text)
                cycles=[int(t) for t in re.findall(r'\[AR_TRACE CC:(\d+)',text)]
                assert len(cycles)==1280
                # Full request-rate behavior is recorded below; capacity may legitimately backpressure.
                stored=[int(k) for t,k in re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=\d+ end=0 occupied=\d+',text) if int(t)<2000]
                assert collections.Counter(stored)==collections.Counter({k:256 for k in range(1,5)}), collections.Counter(stored)
                occupancy=[int(o) for o in re.findall(r'DB_STORE cycle=\d+ config=\d+ port=\d+ end=\d+ occupied=(\d+)',text)]
                assert max(occupancy)==1024, max(occupancy)
                all_stored=collections.Counter(int(k) for k in re.findall(r'DB_STORE cycle=\d+ config=(\d+) port=\d+ end=0 occupied=\d+',text))
                assert all_stored==collections.Counter({k:256 for k in range(1,6)})
                request=audit(text);assert not request['counts'].get('unexplained_ready_permitted_gap',0),request['counts']
                traffic=[json.loads(x) for x in re.findall(r'^MEMORY_TRAFFIC (.*)$',text,re.M)]
                assert len(traffic)==1
                # Record actual spill/reload costs; a full FIFO may force old linked input off-chip.
                state['cases'][name]=dict(passed=True,future_configs=5,future_tiles=1280,pmu_capacity_tiles=1024,early_stored_tiles=1024,
                    four_future_configs_fill_pmu_before_old_A_ready=True,fifth_future_stores_backpressured=True,first_request_cycle=cycles[0],last_request_cycle=cycles[-1],
                    request_gap_histogram=dict(collections.Counter(b-a for a,b in zip(cycles,cycles[1:]))),
                    request_audit=request,pmu_traffic=traffic[0],log_sha256=sha(OUT/(name+'.log')))
                checkpoint()
            verify_sources();state['stage']='qualified';checkpoint()
        except BaseException:
            state.update(stage='failed',traceback=traceback.format_exc());checkpoint();raise

if __name__=='__main__':main()
