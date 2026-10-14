import json
import importlib.util
from pathlib import Path
import pytest

spec = importlib.util.spec_from_file_location('attainment', Path(__file__).parents[1]/'scripts/audit_read_attainment.py')
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def fixture(tmp_path, grants=1, burst=False, grid=8):
    count=grid*grid
    def save(path, data):
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(json.dumps(data))
    out=tmp_path/'out';run=tmp_path/'run';model=tmp_path/'model';plot=tmp_path/'plot.json'
    save(model/'model.json', {'local_memory_read_tiles_per_cycle':1})
    save(run/'runtime-config.json', {'nodes':[{'model':str(model/'node')}]*count})
    save(run/'report.json', {'execution_cycles':100,'start_cycle':10,'wall_seconds':1,'grid':[grid,grid]})
    save(out/'hwsim/output-completion-audit.json', {
        'passed':True,'layer':{'passed':True,'run':str(run)},
        'kv':{'passed':True,'kv_reads':0,'duplicate_logical_reads':0,'missing_logical_reads':0,
              'storage_spill_write_tiles':0,'storage_reload_read_tiles':0}})
    save(plot, {'execution_cycles':100,'total_tensor_read_tiles':count+int(burst),'target_tiles_per_cycle':count,
                'excluded_scalar_metadata_requests':0,'peak_bin_mbu_percent':1,'phases':[]})
    for i in range(count):
        text='[OC_CREDIT] cc=0 rd_grants=0\n[AR_TRACE CC:20 file_path_id:1 address:0 bits:256]\n'
        if i==0 and burst:text+='[AR_TRACE CC:20 file_path_id:2 address:0 bits:256]\n'
        text+=f'[OC_CREDIT] cc=100 rd_grants={grants if i==0 else 1}\n'
        (run/f'chip_{i}.log').write_text(text)
    return out,plot


@pytest.mark.parametrize('grid',[2,4,8])
def test_attainment_distinguishes_prepaid_request_bursts(tmp_path,grid):
    count=grid*grid
    result=module.audit(*fixture(tmp_path,grants=2,burst=True,grid=grid))
    assert result['passed']
    assert result['tensor_read_tiles']==count+1
    assert result['peak_single_chip_requests']==2
    assert result['attainment_percent']==pytest.approx((count+1)/count)
    assert result['verified_credit_sample_intervals']==count


def test_attainment_rejects_credit_rate_violation(tmp_path):
    with pytest.raises(AssertionError):
        module.audit(*fixture(tmp_path,grants=101))
