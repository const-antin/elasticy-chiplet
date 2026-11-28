"""Export native asynchronous IO and per-tile PMU credit qualification.

No full-layer timing, shared-chiplet budget or four-state gap claim is made.
The original seven payload cases, one-grant probe and six reload-path cases
must all pass with the same effective PMU source before this exports anything.
"""
from pathlib import Path
import hashlib, json, re, shutil
from audit_pmu_tile_credits import audit as audit_credits

H=Path(__file__).resolve().parent
def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def read(p):return json.loads(p.read_text())

def verify():
    group=H/'io-demand-policy-v4b-test';paths=H/'reload-path-tests-v4b'
    g=read(group/'state.json');p=read(paths/'state.json')
    assert g['stage']=='qualified_private_candidate',g['stage']
    assert p['stage']=='qualified_native_paths',p['stage']
    names={'fifo','linked','writer','short-same','short-phased','pool2','pool256'}
    assert set(g['cases'])==names and g['single_credit']['passed']
    expected_paths={'PMUNeighborTileCreditTest/'+n for n in ('sparse','fast','registered','fast-registered')}
    expected_paths.update('PMUParallelTileCreditTest/'+n for n in ('sparse','fast'))
    assert set(p['cases'])==expected_paths
    footprint=dict(frames=1024,tagged_bits_per_frame=4105,ports=2,shared_response_pipeline_tiles=4,extra_large_prefetch_sram_bits=0)
    assert g['sram']==footprint
    inputs=read(group/'effective-inputs.json');other=read(paths/'effective-inputs.json')
    assert other['seed']==inputs
    original=read(H/'io-demand-policy-baseline-v2/effective-inputs.json')['source_sha256']
    manifest=read(H/'io-demand-policy-v4b.json')['files']
    assert inputs['source_overrides']==manifest
    assert set(inputs['source_sha256'])==set(original) and len(original)==328
    assert {n for n in original if original[n]!=inputs['source_sha256'][n]}==set(manifest)
    for name,row in manifest.items():
        assert original[name]==row['original_sha256']
        assert sha(Path(row['overlay']))==row['candidate_sha256']==inputs['source_sha256'][name]
    assert sha(H/'IOPmuDemandPolicyCreditTest.bsv')==g['fixture_sha256']==inputs['fixture_sha256']
    assert sha(group/'bin/mkIOPmuDemandPolicyTest_b_sim.so')==g['binary_sha256']
    proofs={}
    for name in sorted(names|{'single-credit'}):
        result=g['single_credit'] if name=='single-credit' else g['cases'][name]
        log=group/(name+'.log');assert result['passed'] and sha(log)==result['log_sha256']
        text=log.read_text();assert not re.search(r'(^|\n)(FAIL|Error|FATAL)',text)
        proof=audit_credits(text)
        assert proof==p['group_credit_event_audits'][name]
        proofs[name]=proof
        if name=='single-credit':
            assert len(proof['pmus'])==1
            assert proof['pmus'][0]['physical_reads']==proof['pmus'][0]['grants']==1
            assert 'PASS_RELOAD_CREDIT_PER_TILE grants=1 old_payload_outputs=1 future_reads=1025' in text
        else:
            assert 'PASS IO_PMU_ASYNC_FULL_PAYLOAD' in text
            if name.startswith('pool'):
                repeats=int(name[4:])
                assert result['future_B_stores_before_A_input']==1024
                assert result['older_input_tiles']==8 and result['older_output_tiles']==8*repeats
                assert result['exact_payload_stops_and_ends_checked']
                assert result['pmu_traffic']['storage_spill_write_tiles']==8
                assert result['pmu_traffic']['storage_reload_read_tiles']==8*repeats
            else:
                assert result['future_B_stores_before_A_ready']==(64 if name.startswith('short') else 1024)
                assert result['future_successor_stores_before_A_ready']==(128 if name.startswith('short') else 1024)
                assert set(result['request_audit']['counts'])<={'issued','no_matching_read_credit'}
    for name,result in p['cases'].items():
        fixture,case=name.split('/');log=paths/fixture/(case+'.log')
        assert result['passed'] and sha(log)==result['log_sha256']
        assert sha(H/(fixture+'.bsv'))==other['fixtures'][fixture]
        assert audit_credits(log.read_text())==result['credit_event_audit']
        assert result['physical_reads']==16 and result['grants']>=16
    return dict(passed=True,scope=__doc__,source_sha256=inputs['source_sha256'],source_changes=manifest,
                sram=footprint,fixture_sha256=g['fixture_sha256'],binary_sha256=g['binary_sha256'],
                cases=g['cases'],single_credit=g['single_credit'],credit_event_audits=proofs,
                reload_path_cases=p['cases'],full_layer_proven=False,all_cycle_four_state_proven=False,
                shared_chiplet_budget_proven=False,neighbor_pending_retry_explicitly_proven=False)

def main():
    proof=verify() # All gates run before creating any export directory.
    out=H/'tile-credit-native-qualification';out.mkdir(exist_ok=False)
    for source,name in [(H/'io-demand-policy-v4b-test','candidate'),(H/'reload-path-tests-v4b','reload-paths')]:
        for rel in ['state.json','effective-inputs.json']:
            dest=out/name/rel;dest.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(source/rel,dest)
    for name in list(proof['cases'])+['single-credit']:
        shutil.copy2(H/'io-demand-policy-v4b-test'/(name+'.log'),out/'candidate'/(name+'.log'))
    for name in proof['reload_path_cases']:
        fixture,case=name.split('/');dest=out/'reload-paths'/fixture/(case+'.log');dest.parent.mkdir(parents=True,exist_ok=True)
        shutil.copy2(H/'reload-path-tests-v4b'/fixture/(case+'.log'),dest)
    for name in ['IOPmuDemandPolicyCreditTest.bsv','PMUNeighborTileCreditTest.bsv','PMUParallelTileCreditTest.bsv','audit_pmu_tile_credits.py','test_pmu_tile_credits.py','run_io_demand_policy_credit.py','run_reload_path_tests_v4b.py','export_tile_credit_qualification.py']:
        shutil.copy2(H/name,out/name)
    for name,row in proof['source_changes'].items():
        dest=out/'source'/name;dest.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(row['overlay'],dest)
    (out/'proof.json').write_text(json.dumps(proof,indent=2)+'\n')
    manifest={str(f.relative_to(out)):sha(f) for f in out.rglob('*') if f.is_file()}
    (out/'manifest.json').write_text(json.dumps(manifest,indent=2)+'\n')
    print(json.dumps(dict(output=str(out),native_pass=True,full_layer_proven=False)))

if __name__=='__main__':main()
