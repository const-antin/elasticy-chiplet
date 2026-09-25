import importlib.util
from pathlib import Path
import pytest


def test_tiny_hardware_aligned_scan(tmp_path):
    from mamba_layer import run
    result = run(tmp_path, length=16, schedule='scan', hidden_size=16,
                 inner_size=32, state_size=16, dt_rank=16)
    assert result['passed']
    assert not result['published_dimensions']
    assert result['checks']['states']['shape'] == [16, 32, 16]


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


def test_all_gemms_use_explicit_transposed_rhs():
    from mamba_layer import make_inputs, build
    from probe import mf
    graph = build(*make_inputs(8, 42))
    gemms = [n for n in graph if isinstance(getattr(n, 'fn', None), mf.Matmul)]
    assert gemms
    assert all(n.fn.weight_transposed for n in gemms)


def test_token_schedule_preserves_recurrence_and_bounds_compute(tmp_path):
    from mamba_layer import run, build, make_inputs
    from probe import mf
    result = run(tmp_path, length=3, schedule='token')
    assert result['passed']
    assert len(result['phase_boundaries']['phases']) == 7
    graph = build(*make_inputs(3, 42), schedule='token')
    from collections import Counter
    counts = Counter(n.group_id for n in graph if isinstance(getattr(n, 'fn', None), mf.Matmul))
    assert max(counts.values()) <= 16
    assert len(result['phase_boundaries']['crossings']) == 24


@pytest.mark.parametrize('length', [1, 3, 16])
def test_scan_schedule_is_constant_size_and_numerically_correct(tmp_path, length):
    from mamba_layer import run, build, make_inputs
    from step_py.ops import Scan
    graphs = [build(*make_inputs(length, 42), schedule='scan') for length in (3, 16)]
    assert len(graphs[0]) == len(graphs[1])
    assert all(sum(isinstance(n, Scan) for n in graph) == 1 for graph in graphs)
    result = run(tmp_path, length=length, schedule='scan')
    assert result['passed']
    assert len(result['phase_boundaries']['phases']) == 5
    assert result['checks']['states']['shape'] == [length, 1536, 16]
