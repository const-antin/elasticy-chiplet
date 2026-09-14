"""Full-size spatial GEMM examples; opt in to expensive numerical simulation."""
import importlib
import os
from pathlib import Path
import subprocess
import sys

import pytest
import torch
from step_py.ops import BinaryMapAccum, LinearOffChipLoad, OffChipStore

ROOT = Path(__file__).resolve().parents[2]
PROGRAMS = ['gemm_t_1024_b2_spatial', 'gemm_t_1024_b2_spatial_column_readers']


def example(name):
    sys.path.insert(0, str(ROOT / 'example'))
    return importlib.import_module('programs.' + name)


@pytest.mark.parametrize('name,readers', zip(PROGRAMS, [5, 3]))
def test_large_example_preserves_batch_and_grid(name, readers):
    graph = example(name).build_graph()
    assert sum(isinstance(n, BinaryMapAccum) for n in graph) == 4
    assert sum(isinstance(n, LinearOffChipLoad) for n in graph) == readers
    assert all(n.parallel_factor == 1 for n in graph)
    stores = [n for n in graph if isinstance(n, OffChipStore)]
    assert len(stores) == 1
    assert stores[0].get_untiled_shape() == (2, 1024, 1024)


def functional(name, directory):
    import numpy as np
    from sim import simulate, HBMConfig, SimConfig
    mod = example(name)
    os.chdir(directory)
    graph = mod.build_graph(seed=42)
    simulate(graph, False, HBMConfig(64, 48, 2, 2, 1, 14),
             SimConfig(channel_depth=2, functional_sim=True), name + '.pb')
    # Independent reference reproduces the public example's seeded inputs.
    torch.manual_seed(42)
    model = torch.nn.Linear(1024, 1024, bias=False)
    x = torch.randn(2, 1024, 1024)
    expected = x @ model.weight.detach().T
    actual = torch.from_numpy(np.load('output.npy')).reshape(2, 1024, 1024)
    torch.testing.assert_close(actual, expected, atol=1e-5, rtol=2e-5)
    print(f'{name}: full output matches PyTorch; max_abs_error={(actual-expected).abs().max().item()}')


@pytest.mark.skipif(os.environ.get('RUN_LARGE_SPATIAL') != '1', reason='set RUN_LARGE_SPATIAL=1 for full simulation')
@pytest.mark.parametrize('name', PROGRAMS)
def test_full_size_step_perf_matches_torch(name, tmp_path):
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(str(p) for p in
        [ROOT/'step_tl', ROOT/'step_tl/src', ROOT/'step_tl/src/step_py', ROOT/'step_tl/src/proto']),
        PYTHONUNBUFFERED='1')
    log = tmp_path / 'simulation.log'
    with log.open('w') as stream:
        try:
            result = subprocess.run([sys.executable, __file__, name, str(tmp_path)],
                                    env=env, stdout=stream, stderr=subprocess.STDOUT, timeout=240)
        except subprocess.TimeoutExpired:
            pytest.fail('full simulation timed out:\n' + log.read_text()[-6000:])
    assert result.returncode == 0, log.read_text()[-6000:]


if __name__ == '__main__':
    functional(sys.argv[1], sys.argv[2])
