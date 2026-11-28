"""Qualify neighbor and parallel per-tile credits after the existing group build.

Waits on the prerequisite's ownership lock; never restarts its build.
All artifacts and hardware overlays remain private.
"""
from pathlib import Path
import datetime, fcntl, hashlib, json, os, re, shutil, subprocess, traceback
from audit_pmu_tile_credits import audit as audit_credits

H = Path(__file__).resolve().parent
REPO = Path('/Users/hossfeld/git/kunle/elasticy-chiplet/elasticy')
SEED = H / 'io-demand-policy-v4b-test'
OUT = H / 'reload-path-tests-v4b'

def sha(p): return hashlib.sha256(p.read_bytes()).hexdigest()
def read(p): return json.loads(p.read_text())

def main():
    OUT.mkdir(exist_ok=False)
    state = dict(pid=os.getpid(), stage='waiting_for_existing_group_qualification', cases={})
    def save():
        state['updated'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
        (OUT/'state.json').write_text(json.dumps(state,indent=2)+'\n')
    with (OUT/'owner.lock').open('x') as owner:
        fcntl.flock(owner,fcntl.LOCK_EX|fcntl.LOCK_NB)
        save()
        try:
            with (SEED/'owner.lock').open() as prerequisite:
                fcntl.flock(prerequisite,fcntl.LOCK_SH)
                seed = read(SEED/'state.json')
                assert seed['stage']=='qualified_private_candidate', seed['stage']
                assert seed['single_credit']['passed'] and len(seed['cases'])==7
                assert all(c['passed'] for c in seed['cases'].values())
                assert sha(SEED/'bin/mkIOPmuDemandPolicyTest_b_sim.so')==seed['binary_sha256']
                state['group_credit_event_audits']={}
                for case in ['single-credit']+list(seed['cases']):
                    state['group_credit_event_audits'][case]=audit_credits((SEED/(case+'.log')).read_text())
                save()
                inputs=read(SEED/'effective-inputs.json')
                fixtures={n:sha(H/(n+'.bsv')) for n in ('PMUNeighborTileCreditTest','PMUParallelTileCreditTest')}
                def verify():
                    for name,digest in inputs['source_sha256'].items():
                        source=Path(inputs['source_overrides'][name]['overlay']) if name in inputs['source_overrides'] else REPO/name
                        assert sha(source)==digest,('source drift',name)
                    for name,digest in fixtures.items(): assert sha(H/(name+'.bsv'))==digest
                verify()
                (OUT/'effective-inputs.json').write_text(json.dumps(dict(seed=inputs,fixtures=fixtures,runner_sha256=sha(Path(__file__))),indent=2)+'\n')
                for name,modes in (
                    ('PMUNeighborTileCreditTest',[[],['fast'],['registered'],['fast','registered']]),
                    ('PMUParallelTileCreditTest',[[],['fast']]),
                ):
                    target=OUT/name
                    target.mkdir()
                    shutil.copytree(SEED/'cache',target/'cache')
                    replacements=dict(TOPFILE=str(H/(name+'.bsv')),TOPMODULE='mk'+name,BUILD_ROOT=str(target),B_SIM_BUILD_DIR=str(target/'cache'),BIN_DIR=str(target/'bin'))
                    command=[part.split('=',1)[0]+'='+replacements[part.split('=',1)[0]] if part.split('=',1)[0] in replacements else part for part in seed['command']]
                    state.update(stage='building',fixture=name,command=command);save()
                    env=dict(os.environ,LC_ALL='C',LANG='C')
                    env['PATH']=str(REPO.parent/'example/out/gpt_oss_8k_memory_latency_20261103/compiler/bin')+':'+env['PATH']
                    with (target/'build.log').open('x') as log:
                        child=subprocess.Popen(command,cwd=REPO,env=env,stdout=log,stderr=subprocess.STDOUT)
                        state['child_pid']=child.pid;save()
                        assert child.wait()==0,'native build failed'
                    verify()
                    assert not re.search(r'can\s+never\s+fire',(target/'build.log').read_text())
                    binary=target/'bin'/('mk'+name+'_b_sim')
                    state.update(stage='running',binary_sha256=sha(Path(str(binary)+'.so')));save()
                    for flags in modes:
                        case='-'.join(flags) or 'sparse'
                        logpath=target/(case+'.log')
                        with logpath.open('x') as log:
                            subprocess.run([str(binary)]+['+'+f for f in flags],cwd=REPO,stdout=log,stderr=subprocess.STDOUT,check=True,timeout=180)
                        text=logpath.read_text()
                        assert not re.search(r'FAIL|FATAL|MISMATCH|Error:',text),str(logpath)
                        credit_proof=audit_credits(text)
                        metrics=re.search(r'^OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+) eviction_writes=(\d+)$',text,re.M)
                        assert metrics,('missing physical counters',str(logpath))
                        stores,reads,evictions=map(int,metrics.groups())
                        if name=='PMUNeighborTileCreditTest':
                            m=re.search(r'^PASS eviction credits local=(\d+) remote=(\d+) grants=(\d+)/(\d+) period=(\d+) cycles=(\d+)$',text,re.M)
                            assert m
                            local,remote,writes,grants,period,cycles=map(int,m.groups())
                            assert reads==evictions==remote==2*(local-1)
                            assert grants>=reads and writes>=stores+evictions
                        else:
                            m=re.search(r'^PARALLEL_TILE_CREDITS grants=(\d+) outputs=(\d+)$',text,re.M);assert m
                            grants,outputs=map(int,m.groups())
                            assert re.search(r'^PASSED$',text,re.M)
                            assert reads==outputs==16 and grants>=reads
                        state['cases'][name+'/'+case]=dict(passed=True,credit_event_audit=credit_proof,physical_reads=reads,grants=grants,stores=stores,eviction_writes=evictions,log_sha256=sha(logpath))
                        save()
                verify();state.update(stage='qualified_native_paths',full_layer_proven=False);save()
        except BaseException:
            state.update(stage='failed',traceback=traceback.format_exc());save();raise

if __name__=='__main__': main()
