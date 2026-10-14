"""Fail-closed checks for the address-trace auditor, including missing/spilled data."""
import importlib.util
import json
from pathlib import Path
import pytest
P=Path(__file__).resolve().parents[1]/'scripts/audit_bounded_attention.py'
spec=importlib.util.spec_from_file_location('audit_bounded_attention',P)
module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)


def fixture(tmp_path):
    out=tmp_path/'out';step=out/'step';step.mkdir(parents=True)
    run=tmp_path/'run';run.mkdir()
    engines=[dict(rank=r,token_range=[a,b],steps=1,kv_head_range=[0,1])
             for r,(a,b) in enumerate([(0,9),(9,18)])]
    readers=[dict(category="kv_read",node_id=r*2+i,rank=r,name=f'flash.{r}.{k}',elements=1024,
        token_range=[a,min(b,17)],kv_head_range=[0,1])
        for r,(a,b) in enumerate([(0,9),(9,18)]) for i,k in enumerate(('k','v'))]
    (step/'bounded_spatial_attention_manifest.json').write_text(json.dumps(dict(
        attention=dict(tile_tokens=16,engines=engines,query_position=17),readers=readers)))
    lines=[f'[AR_TRACE CC:{10+fid*4+t} file_path_id:{fid} address:{t*32} bits:256]\n'
        for fid in range(4) for t in range(4)]
    for fid in range(100,164):
        lines.extend([f'[AW_TRACE CC:100 file_path_id:{fid}]\n']*4)
        lines.append(f'[AW_END CC:101 file_path_id:{fid}]\n')
    lines.append('MEMORY_TRAFFIC '+json.dumps(dict(x=0,y=0,storage_spill_write_tiles=0,storage_reload_read_tiles=0))+'\n')
    log=run/'chip_0.log';log.write_text(''.join(lines))
    (run/'report.json').write_text(json.dumps(dict(execution_cycles=100,global_done_cycle=101,
        simulated_cycles=122,wall_seconds=1,transport_mode=1,channel_depth=1)))
    return out,run,log


def test_trace_checks_every_logical_element_and_padding(tmp_path):
    out,run,_=fixture(tmp_path)
    result=module.audit(out,run)
    assert result['kv_reads']==16
    assert result['required_logical_kv_elements']==17*64*2
    assert result['padding_elements']==15*64*2
    assert result['physical_bf16_equivalent_bytes']==16*512
    assert result['other_data_beat_overhead_bf16_bytes']==0


@pytest.mark.parametrize('fault',['duplicate','missing','spill','logical_gap'])
def test_trace_audit_rejects_incomplete_guarantees(tmp_path,fault):
    out,run,log=fixture(tmp_path);s=log.read_text()
    if fault=='duplicate':s=s.splitlines(True)[0]+s
    elif fault=='missing':s=''.join(s.splitlines(True)[1:])
    elif fault=='spill':s=s.replace('"storage_spill_write_tiles": 0','"storage_spill_write_tiles": 1')
    else:
        p=out/'step/bounded_spatial_attention_manifest.json';data=json.loads(p.read_text())
        for entry in data['readers']:
            if entry['rank']==1:entry['token_range'][0]=10
        p.write_text(json.dumps(data))
    log.write_text(s)
    with pytest.raises(AssertionError):module.audit(out,run)


@pytest.mark.parametrize('stride,passes',[(1,True),(0,False),(16,False)])
def test_generated_walk_rejects_aliases_and_gaps(tmp_path,stride,passes):
    out,_,_=fixture(tmp_path)
    graph=out/'hwsim/graph';graph.mkdir(parents=True)
    lines=[f'Tag_AddressStream shape: Cons(0, Cons(4, Nil)), stride: Cons(0, Cons(({stride} * fromInteger(32)), Nil)), base: 0, file_path_id: {fid},'
           for fid in range(4)]
    (graph/'PackedConfigs.bsv').write_text('\n'.join(lines))
    if passes:
        assert module.audit_generated(out)['physical_tiles']==16
    else:
        with pytest.raises(AssertionError):module.audit_generated(out)


def test_full_layer_manifest_and_output_counts(tmp_path, monkeypatch):
    import check_gpt_oss_bluesim
    out, run, _ = fixture(tmp_path)
    path = out / 'step/bounded_spatial_attention_manifest.json'
    data = json.loads(path.read_text())
    (out / 'step/gpt_oss_layer_manifest.json').write_text(json.dumps(
        dict(flashdecode=data['attention'], streams=data['readers'])))
    path.unlink()
    expected = {fid: {'tiles': 4} for fid in range(100, 164)}
    monkeypatch.setattr(check_gpt_oss_bluesim, 'expected_writers', lambda *_: expected)
    assert module.audit(out, run)['passed']
    expected[100]['tiles'] = 5
    with pytest.raises(AssertionError, match='full-layer output counts'):
        module.audit(out, run)
