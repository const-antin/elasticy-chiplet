import importlib.util
from pathlib import Path
import pytest


@pytest.mark.parametrize('length', [1, 8])
def test_single_layer_phase_cut_sizes(tmp_path, length):
    assert importlib.util.find_spec('mamba_layer') is not None, 'Single-layer phased builder is missing'
    from mamba_layer import run
    result = run(tmp_path, length=length, seed=42)
    assert result['passed']
    phases = result['phase_boundaries']
    assert phases['phases'] == {1: 'input_conv_delta', 2: 'selective_recurrence', 3: 'output_residual'}
    assert [cut['live_bytes'] for cut in phases['cuts']] == [length * (768+3*1536)*4, length * (768+1536)*4]
    assert len(phases['crossings']) == 6
    assert all(x['producer_type'] == 'Bufferize' for x in phases['crossings'])
    assert result['checks']['output']['shape'] == [length, 768]

    from proto import graph_pb2
    g = graph_pb2.ProgramGraph()
    g.ParseFromString((tmp_path/'mamba_layer.pb').read_bytes())
    assert [x.group_id for x in g.phases] == [1, 2, 3]
    assert {x.group_id for x in g.operators} == {1, 2, 3}
