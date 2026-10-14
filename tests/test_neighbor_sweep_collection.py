"""The sweep compares actual traffic and uses each grid's own memory budget."""
import json
from pathlib import Path
import sys
import pytest
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from collect_neighbor_decode_sweep import collect


def point(root, grid=2):
    out=root/f'g{grid}_bw1-1_lat1'
    run=out/'hwsim/dam/run-test';run.mkdir(parents=True)
    (out/'status.json').write_text(json.dumps({'state':'passed','execution_cycles':200}))
    (run/'report.json').write_text(json.dumps({'grid':[grid,grid],'grid_n':4,
        'credits':1,'period':1,'fifo_latency_cycles':1,'bypass':False,
        'execution_cycles':200,'wall_seconds':10}))
    audit={'passed':True,'layer':{'passed':True,'execution_cycles':200,'boundary_transfers':1000,'run':str(run)},
        'kv':{'passed':True,'execution_cycles':200,'kv_reads':400,'duplicate_logical_reads':0,
        'missing_logical_reads':0,'duplicate_physical_reads':0,
        'storage_spill_write_tiles':0,'storage_reload_read_tiles':0,
        'kv_read_window_cycles':100,'useful_bf16_equivalent_bytes':204000,
        'padding_bf16_equivalent_bytes':800}}
    path=out/'hwsim/output-completion-audit.json'
    path.write_text(json.dumps(audit))
    return path,audit


@pytest.mark.parametrize(('grid','fraction'),[(2,1.0),(4,.25),(8,.0625)])
def test_kv_window_uses_grid_specific_budget_and_keeps_padding_separate(tmp_path,grid,fraction):
    point(tmp_path,grid)
    rows=collect([tmp_path],131072)
    passed=[r for r in rows if r['status']=='passed']
    assert len(rows)==13 and len(passed)==1
    assert passed[0]['kv_only_read_window_utilization']==fraction
    assert passed[0]['useful_kv_bf16_bytes']==204000
    assert passed[0]['padding_kv_bf16_bytes']==800
    assert all(r['execution_cycles'] is None for r in rows if r['status']!='passed')


@pytest.mark.parametrize('field',['duplicate_physical_reads','storage_spill_write_tiles','storage_reload_read_tiles'])
def test_collector_rejects_traffic_violations_even_if_pass_flag_is_stale(tmp_path,field):
    path,audit=point(tmp_path);audit['kv'][field]=1;path.write_text(json.dumps(audit))
    with pytest.raises(AssertionError):collect([tmp_path],131072)


@pytest.mark.parametrize('mismatch',['run','kv_cycles','status_cycles'])
def test_collector_rejects_inherited_or_mismatched_audit(tmp_path,mismatch):
    path,audit=point(tmp_path)
    if mismatch=='run':
        audit['layer']['run']='/old-host/another-workload/hwsim/dam/run-old'
    elif mismatch=='kv_cycles':
        audit['kv']['execution_cycles']=199
    else:
        (path.parents[1]/'status.json').write_text(json.dumps({'state':'passed','execution_cycles':199}))
    path.write_text(json.dumps(audit))
    with pytest.raises(AssertionError):collect([tmp_path],131072)


def test_collector_accepts_same_run_copied_from_another_host(tmp_path):
    path,audit=point(tmp_path)
    audit['layer']['run']='/remote-host/checkout/results/hwsim/dam/run-test'
    path.write_text(json.dumps(audit))
    assert sum(row['status']=='passed' for row in collect([tmp_path],131072))==1
