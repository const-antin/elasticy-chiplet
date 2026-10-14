"""Reject timing measurements whose expert reads bypass live selection."""
import json
import pytest
from audit_live_topk import audit


def fixture(tmp_path, *, read_cycle=106, result_cycle=105, missing=False):
    out=tmp_path/'workload'; step=out/'step';step.mkdir(parents=True)
    run=tmp_path/'run';run.mkdir()
    cfg=dict(k=4,width=128,mock_file=511)
    (step/'gpt_oss_layer_manifest.json').write_text(json.dumps(dict(live_topk=cfg,streams=[
        dict(node_id=12,dispatch='runtime expert index'),
        dict(node_id=13,dispatch='runtime expert index')])))
    (step/'511.hex').write_text('f\n')
    text=f'[TOPK_TRACE CC:100 event:start k:4 width:128 override:1]\n[TOPK_TRACE CC:{result_cycle} event:result mask:f]\n'
    text+=f'[AR_TRACE CC:{read_cycle} file_path_id:12]\n'
    if not missing:text+=f'[AR_TRACE CC:{read_cycle+1} file_path_id:13]\n'
    (run/'chip_0.log').write_text(text)
    return out,run


def test_selection_before_all_expert_readers(tmp_path):
    result=audit(*fixture(tmp_path))
    assert result['passed'] and result['selection_to_result_cycles']==5
    assert result['selected_experts']==[0,1,2,3]


@pytest.mark.parametrize('kwargs,reason',[
    ({'read_cycle':104},'preceded'),
    ({'result_cycle':104},'selection latency'),
    ({'missing':True},'never issued'),
])
def test_invalid_timing_is_not_publishable(tmp_path,kwargs,reason):
    with pytest.raises(AssertionError,match=reason):audit(*fixture(tmp_path,**kwargs))
