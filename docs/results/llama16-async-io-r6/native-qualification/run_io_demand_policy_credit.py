"""Matched real IO-group tests for demand allocation and the IO-only pool policy.

Baseline mode diagnoses reservation pressure. Candidate mode requires full1024
prefetch before old inputs, exact payload/Stop/End completion, unchanged SRAM,
and explicit traffic accounting. Neither mode is a full-layer performance test.
"""
from pathlib import Path
import argparse, datetime, fcntl, hashlib, json, os, re, shutil, subprocess, sys, traceback

ROOT = Path(__file__).resolve().parent
REPO = Path('/Users/hossfeld/git/kunle/elasticy-chiplet')
QUALIFIED = Path('/tmp/llama-prefetch-credit-reservations/full-group')
sys.path.insert(0, str(REPO / 'scripts'))
import run_io_pmu_async_phased as phase

def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('name')
    ap.add_argument('--overlay-manifest', type=Path)
    ap.add_argument('--seed', type=Path, required=True)
    args = ap.parse_args()
    assert re.fullmatch('[a-z0-9-]+', args.name)
    candidate = args.overlay_manifest is not None
    overrides = json.loads(args.overlay_manifest.read_text())['files'] if candidate else {}
    if candidate:
        seed = json.loads((args.seed / 'state.json').read_text())
        assert args.seed.resolve() == (ROOT/'io-demand-policy-v3-test').resolve()
        assert seed['stage']=='qualified_private_candidate'
        assert set(seed['cases'])=={'fifo','linked','writer','short-same','short-phased','pool2','pool256'}
        assert all(c['passed'] for c in seed['cases'].values())
        seed_inputs=json.loads((args.seed/'effective-inputs.json').read_text())
        old_overrides=seed_inputs['source_overrides']
        assert set(overrides)==set(old_overrides)
        delta={n for n in overrides if overrides[n]['candidate_sha256'] != old_overrides[n]['candidate_sha256']}
        assert delta=={'src/SMU/BSV_PMU.bsv'},delta
        for n,row in old_overrides.items():
            assert sha(Path(row['overlay']))==row['candidate_sha256']
        assert sha(args.seed/'bin/mkIOPmuDemandPolicyTest_b_sim.so')==seed['binary_sha256']
    else:
        assert args.seed.resolve() == QUALIFIED.resolve()
        report = json.loads((QUALIFIED / 'phase-results.json').read_text())
        assert len(report['cases']) == 5 and all(x['passed'] for x in report['cases'].values())
    baseline_stamp = json.loads((QUALIFIED / 'phase-build-inputs.json').read_text())
    original = baseline_stamp['inputs']['source_sha256']
    fixture = ROOT / 'IOPmuDemandPolicyCreditTest.bsv'
    fixture_hash = sha(fixture)
    def verify_inputs():
        for name, digest in original.items():
            assert sha(REPO / 'elasticy' / name) == digest, ('source drift', name)
        for name, row in overrides.items():
            assert row['original_sha256'] == original[name]
            assert sha(Path(row['overlay'])) == row['candidate_sha256']
        assert sha(fixture) == fixture_hash
    verify_inputs()
    target = ROOT / args.name
    target.mkdir(exist_ok=False)
    with (target / 'owner.lock').open('x') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        state = dict(pid=os.getpid(), stage='preparing', candidate=candidate,
                     source_tree_modified=False, cases={}, scope=__doc__)
        def checkpoint():
            state['updated'] = datetime.datetime.now(datetime.timezone.utc).isoformat()
            (target / 'state.json').write_text(json.dumps(state,indent=2)+'\n')
        checkpoint()
        try:
            shutil.copytree(args.seed / 'cache', target / 'cache')
            top = 'mkIOPmuDemandPolicyTest'
            definitions = baseline_stamp['inputs']['definitions']
            cmd = ['make','b_compile_mono','b_link',f'TOPFILE={fixture}',f'TOPMODULE={top}',
                   f'BUILD_ROOT={target}',f'B_SIM_BUILD_DIR={target}/cache',f'BIN_DIR={target}/bin',
                   f'BSC_DEFS={definitions}','NPROC=3','BSC_LINK_FLAGS=-parallel-sim-link 3 -Xc++ -O0']
            if candidate:
                directories = sorted({str(Path(row['overlay']).parent.resolve()) for row in overrides.values()})
                assert len(directories) == 1
                paths = directories[:]
                for tree in ('src','test','bsc-contrib/Libraries'):
                    paths.extend(str(Path(d).relative_to(REPO/'elasticy')) for d,_,_ in os.walk(REPO/'elasticy'/tree))
                cmd.append('BSC_PATHS=-p '+':'.join(paths+['./res','+']))
                for name in ['BSV_PMU.bo','ReconfigurableMemoryUnit.bo','Reconfigurable_IO_3META_PMU.bo','mkReconfigurableIO_3META_PMU.ba']:
                    (target/'cache'/name).unlink(missing_ok=True)
            effective = dict(original)
            for name,row in overrides.items():
                effective[name] = row['candidate_sha256']
            state.update(stage='building', fixture_sha256=fixture_hash, command=cmd)
            (target/'effective-inputs.json').write_text(json.dumps(dict(source_sha256=effective,
                source_overrides=overrides,fixture_sha256=fixture_hash,definitions=definitions,
                seed=str(args.seed.resolve()),runner_sha256=sha(Path(__file__))),indent=2)+'\n')
            checkpoint()
            env = dict(os.environ,LC_ALL='C',LANG='C')
            env['PATH'] = str(REPO/'example/out/gpt_oss_8k_memory_latency_20261103/compiler/bin')+':'+env['PATH']
            with (target/'build.log').open('x') as log:
                child = subprocess.Popen(cmd,cwd=REPO/'elasticy',env=env,stdout=log,stderr=subprocess.STDOUT)
                state['child_pid'] = child.pid
                checkpoint()
                assert child.wait() == 0, 'native IO-group build failed'
            assert not re.search(r'can\s+never\s+fire',(target/'build.log').read_text())
            verify_inputs()
            state.update(stage='running',binary_sha256=sha(target/'bin'/f'{top}_b_sim.so'),sram=phase.footprint(target))
            checkpoint()
            phase.hw.BUILD = target
            modes = [('pool2',['+pool2'],2),('pool256',['+pool256'],256)]
            if candidate:
                modes = [('fifo',[],None),('linked',['+linked'],None),
                         ('writer',['+writer','+mock-tensor-writes'],None),
                         ('short-same',['+short','+same-phase'],None),('short-phased',['+short'],None)] + modes
            with (target/'single-credit.log').open('x') as log:
                subprocess.run([str(target/'bin'/f'{top}_b_sim'),'+pool2','+single-credit','+trace-memory-addresses'],cwd=REPO/'elasticy',stdout=log,stderr=subprocess.STDOUT,check=True,timeout=120)
            text=(target/'single-credit.log').read_text()
            assert not re.search(r'(?im)^FAIL|^Error:|fatal|timeout|mismatch',text)
            m=re.search(r'PASS_RELOAD_CREDIT_PER_TILE grants=(\d+) old_payload_outputs=(\d+) future_reads=(\d+)',text);assert m
            assert tuple(map(int,m.groups()))==(1,1,1025),m.groups()
            rows=[json.loads(x) for x in re.findall(r'^MEMORY_TRAFFIC (.*)$',text,re.M)];assert len(rows)==1
            assert rows[0]['offchip_read_grants']==rows[0]['storage_reload_read_tiles']==rows[0]['offchip_reads']==1,rows
            state['single_credit']=dict(passed=True,pmu_traffic=rows[0],log_sha256=sha(target/'single-credit.log'))
            checkpoint()
            for name,flags,repeats in modes:
                text = phase.hw.run(top,name,flags+['+trace-memory-addresses'])
                if repeats is None:
                    result = phase.verify(name,text)
                else:
                    assert f'pooled=1 repeats={repeats}' in text
                    stores = [int(o) for t,o in re.findall(r'DB_STORE cycle=(\d+) config=1 port=\d+ end=0 occupied=(\d+)',text) if int(t)<2000]
                    traffic = [json.loads(row) for row in re.findall(r'^MEMORY_TRAFFIC (.*)$',text,re.M)]
                    assert len(traffic)==1
                    actual = (traffic[0]['storage_spill_write_tiles'],traffic[0]['storage_reload_read_tiles'])
                    expected = (8,8*repeats) if candidate else (0,0)
                    assert actual == expected,(name,'unexpected amplification',actual,expected)
                    if candidate:
                        assert len(stores)==1024,(name,'prefetch blocked before SRAM filled',len(stores))
                        assert not re.search(r'^ASYNC_ALLOC .*small_requested=1',text,re.M),'IO pool still enabled'
                    else:
                        assert len(stores)<1024 and re.search(r'^ASYNC_ALLOC .*small_reserved_sets=7',text,re.M)
                    result = dict(passed=True,future_B_stores_before_A_input=len(stores),
                        older_input_tiles=8,older_output_tiles=8*repeats,repeats=repeats,
                        pmu_traffic=traffic[0],exact_payload_stops_and_ends_checked=True,
                        scope='Early-ready A, delayed network input, shared B1024/C1; no full-layer claim.')
                result['log_sha256'] = sha(target/f'{name}.log')
                state['cases'][name] = result
                checkpoint()
            verify_inputs()
            state['stage'] = 'qualified_private_candidate' if candidate else 'baseline_observed'
            checkpoint()
        except BaseException:
            state.update(stage='failed',traceback=traceback.format_exc())
            checkpoint()
            raise

if __name__=='__main__':
    main()
