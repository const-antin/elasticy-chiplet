"""Spatial connectivity and real numerical execution of the GEMM grid."""
import os
from pathlib import Path
import subprocess
import sys

import pytest
import torch
from networkx import MultiDiGraph
from step_py.kernels import linear
from step_py.ops import BinaryMap, BinaryMapAccum, Broadcast, LinearOffChipLoad, OffChipStore


def build(rows=2, cols=2, batch=(), transposed=True, shared=False, asymmetric=False, spatial=False):
    torch.manual_seed(12)
    local_k, local_n = (32, 256) if asymmetric == 2 else ((48, 64) if asymmetric else (32, 32))
    x = torch.randn(*batch, 32, rows * local_k) * .1
    w = torch.randn(cols * local_n, rows * local_k) * .1
    graph = MultiDiGraph()
    fn = getattr(linear, 'Linear_Spatial', None)
    assert callable(fn), 'Linear_Spatial must generate the spatial grid'
    out = fn(graph, x, w if transposed else w.T.contiguous(),
             linear.LinearTileConfig(m=8 if asymmetric else 16, k=16, n=32 if asymmetric else 16), 256, True,
             grid_rows=rows, grid_cols=cols, weight_transposed=transposed,
             share_weight_readers=shared, spatial_activation_reads=spatial)
    return graph, out, x, w


@pytest.mark.parametrize('rows,cols', [(1, 1), (1, 3), (3, 1), (2, 2), (3, 2)])
def test_grid_has_private_weights_horizontal_forwarding_and_vertical_sums(rows, cols):
    graph, out, x, w = build(rows, cols)
    gemms = [n for n in graph if isinstance(n, BinaryMapAccum)]
    loads = [n for n in graph if isinstance(n, LinearOffChipLoad)]
    assert len(gemms) == rows * cols
    assert len(loads) == 1 + rows * cols
    assert len({id(n.in2) for n in gemms}) == rows * cols
    assert all(n.parallel_factor == 1 for n in graph)
    assert sum(isinstance(n, Broadcast) for n in graph) == rows * (cols - 1)
    sums = [n for n in graph if isinstance(n, BinaryMap)]
    assert len(sums) == (rows - 1) * cols
    for r in range(rows):
        for c in range(cols):
            cell = gemms[r * cols + c]
            torch.testing.assert_close(cell.in2.underlying, w[c*32:(c+1)*32, r*32:(r+1)*32])
            if c < cols - 1:
                assert isinstance(cell.in1[0], Broadcast)
                next_input = gemms[r * cols + c + 1].in1
                forwarded = next_input[0].input if c + 1 < cols - 1 else next_input
                assert forwarded == (cell.in1[0], 1)
            if r:
                add = sums[(r-1)*cols+c]
                assert add.in2 is cell
                assert add.in1 is (gemms[c] if r == 1 else sums[(r-2)*cols+c])
    store = OffChipStore(graph, out, par_dispatch=1, store_file_name='output')
    assert store.get_untiled_shape() == tuple(x.shape[:-1]) + (w.shape[0],)


@pytest.mark.parametrize('rows,cols', [(0, 2), (2, -1), (True, 2), (1.5, 2)])
def test_invalid_grid_rejected_before_mutation(rows, cols):
    fn = getattr(linear, 'Linear_Spatial', None)
    assert callable(fn)
    graph = MultiDiGraph()
    with pytest.raises(ValueError):
        fn(graph, torch.zeros(32, 64), torch.zeros(64, 64),
           linear.LinearTileConfig(16, 16, 16), 256, True, grid_rows=rows, grid_cols=cols)
    assert not graph


def test_column_readers_route_disjoint_k_shards_to_all_grid_cells():
    from step_py.ops import Parallelize
    graph, out, x, w = build(3, 2, shared=True)
    assert sum(isinstance(n, LinearOffChipLoad) for n in graph) == 3
    assert sum(isinstance(n, BinaryMapAccum) for n in graph) == 6
    assert sum(isinstance(n, Parallelize) for n in graph) == 3  # X plus two W columns
    assert all(n.parallel_factor == 1 for n in graph)


@pytest.mark.parametrize('rows,cols', [(1, 1), (1, 3), (3, 1), (2, 2), (3, 2)])
@pytest.mark.parametrize('shared', [False, True])
def test_spatial_activation_readers_bypass_routing_and_load_disjoint_shards(rows, cols, shared):
    from step_py.ops import Parallelize, get_stream
    graph, out, x, w = build(rows, cols, batch=(2, 3), shared=shared, spatial=True)
    gemms = [n for n in graph if isinstance(n, BinaryMapAccum)]
    readers = []
    for row in range(rows):
        first_input = gemms[row * cols].in1
        reader = first_input[0].input if cols > 1 else first_input
        assert isinstance(reader, LinearOffChipLoad)  # No flatten/split/restore path.
        torch.testing.assert_close(reader.underlying, x[..., row*32:(row+1)*32])
        assert reader.underlying.is_contiguous()
        assert get_stream(reader).shape == (1, 2, 3, 2, 2, 2)
        readers.append(reader)
    assert len({id(reader) for reader in readers}) == rows
    weight_readers = cols if shared else rows * cols
    assert sum(isinstance(n, LinearOffChipLoad) for n in graph) == rows + weight_readers
    assert sum(isinstance(n, Parallelize) for n in graph) == (cols if shared and rows > 1 else 0)
    assert all(n.parallel_factor == 1 for n in graph)


@pytest.mark.parametrize('x_shape,w_shape,tile', [
    ((32, 63), (64, 63), (16,16,16)), ((32,64), (63,64), (16,16,16)),
    ((31,64), (64,64), (16,16,16)), ((32,64), (64,32), (16,16,16)),
    ((64,), (64,64), (16,16,16)), ((32,64), (1,64,64), (16,16,16)),
    ((32,64), (64,64), (0,16,16)), ((0,64), (64,64), (16,16,16)),
])
def test_invalid_geometry_does_not_modify_graph(x_shape, w_shape, tile):
    graph = MultiDiGraph()
    with pytest.raises(ValueError):
        linear.Linear_Spatial(graph, torch.zeros(x_shape), torch.zeros(w_shape),
                              linear.LinearTileConfig(*tile), 256, True)
    assert not graph


def functional(directory, rows, cols, batched, transposed, shared=0, asymmetric=0, spatial=0):
    import numpy as np
    from rewrite.broadcast import infer_broadcast
    from sim import simulate, HBMConfig, SimConfig
    os.chdir(directory)
    graph, out, x, w = build(rows, cols, (2, 3) if batched else (), bool(transposed), bool(shared), asymmetric, bool(spatial))
    OffChipStore(graph, out, par_dispatch=1, store_file_name='output')
    simulate(infer_broadcast(graph), False, HBMConfig(64, 32, 2, 2, 1, 14),
             SimConfig(channel_depth=2, functional_sim=True), 'spatial.pb')
    actual = torch.from_numpy(np.load('output.npy')).reshape(*x.shape[:-1], w.shape[0])
    torch.testing.assert_close(actual, x @ w.T, atol=2e-6, rtol=2e-5)


@pytest.mark.parametrize('rows,cols,batched,transposed,asymmetric',
                         [(1,1,0,1,0), (2,2,0,1,0), (2,3,0,0,0), (3,2,1,1,0),
                          (1,3,1,0,0), (3,1,0,1,0), (2,3,1,0,1), (3,2,0,1,1), (2,2,0,1,2)])
@pytest.mark.parametrize('shared', [0, 1])
@pytest.mark.parametrize('spatial', [0, 1])
def test_step_perf_matches_torch(tmp_path, rows, cols, batched, transposed, asymmetric, shared, spatial):
    root = Path(__file__).resolve().parents[1]
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(str(p) for p in
               [root, root/'src', root/'src/step_py', root/'src/proto']), PYTHONUNBUFFERED='1')
    log = tmp_path/'simulation.log'
    with log.open('w') as stream:
        try:
            result = subprocess.run([sys.executable, __file__, str(tmp_path),
                                     *map(str, (rows, cols, batched, transposed, shared, asymmetric, spatial))],
                                    env=env, stdout=stream, stderr=subprocess.STDOUT, timeout=30)
        except subprocess.TimeoutExpired:
            pytest.fail('step-perf timed out: ' + log.read_text()[-4000:])
    assert result.returncode == 0, log.read_text()[-6000:]


if __name__ == '__main__':
    functional(sys.argv[1], *map(int, sys.argv[2:]))
