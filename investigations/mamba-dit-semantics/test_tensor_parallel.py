"""Explicit tensor-parallel graph connectivity and numerical reduction."""
import numpy as np
import torch
from phase_support import PhasedStep
from probe import mf, serialize, infer_broadcast, step_perf, HBMConfig, SimConfig


def test_sixteen_runtime_gemm_shards_match_reference(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    torch.manual_seed(91)
    a, b = torch.randn(16, 512)*.1, torch.randn(64, 512)*.1
    s = PhasedStep(tensor_parallel=16)
    s.begin(1, 'gemm')
    out = s.mm(s.scale(s.load(a), 2), s.load(b), True)
    s.store('output', out)
    graph = infer_broadcast(s.g)
    gemms = [n for n in graph if isinstance(getattr(n, 'fn', None), mf.Matmul)]
    assert len(gemms) == 16
    assert all(n.parallel_factor == 1 for n in graph)
    assert {n.stream.stream_dtype.shape for n in gemms} == {(16, 64)}
    assert all(n.group_id == 1 for n in graph)
    serialize(graph, 'parallel.pb', True, phases=graph.graph['phases'])
    result = step_perf.run_graph('parallel.pb', False, HBMConfig(8192,48,1,1,256,1),
                                SimConfig(2,True,False), None)
    assert result[0]
    np.testing.assert_allclose(np.load('output.npy').reshape(16,64),
                               ((2*a)@b.T).numpy(), atol=2e-5, rtol=2e-4)
