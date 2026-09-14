"""Ownership must cover routing and private helpers as well as GEMMs."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys

import pytest
import torch
from networkx import MultiDiGraph

from step_py.kernels.linear import Linear_Spatial, Linear_TP_Row, LinearTileConfig
from step_py.ops import (BinaryMap, BinaryMapAccum, Bufferize, ChipletPlacement,
                         Flatten, LinearOffChipLoad, OffChipStore, Parallelize,
                         Reshape, Streamify, get_stream)


def build(kind, **kwargs):
    torch.manual_seed(17)
    x, w = torch.randn(4, 16), torch.randn(8, 16)
    graph = MultiDiGraph()
    fn = Linear_TP_Row if kind == 'row' else Linear_Spatial
    options = {'tp_degree': 4} if kind == 'row' else {'spatial_activation_reads': True}
    options.update(kwargs)
    out = fn(graph, x, w, LinearTileConfig(2, 2, 2), 64, True,
             group_id=7, **options)
    return graph, out, x, w


@pytest.mark.parametrize('kind', ['row', 'spatial'])
@pytest.mark.parametrize('domain', [-1, 2**32, True, 1.5, '1'])
def test_invalid_domain_rejected_before_graph_mutation(kind, domain):
    graph = MultiDiGraph()
    fn = Linear_TP_Row if kind == 'row' else Linear_Spatial
    options = {'tp_degree': 4} if kind == 'row' else {}
    with pytest.raises(ValueError, match='uint32'):
        fn(graph, torch.zeros(4, 16), torch.zeros(8, 16),
           LinearTileConfig(2, 2, 2), 64, True, chiplet_domain=domain, **options)
    assert not graph


@pytest.mark.parametrize('kind', ['row', 'spatial'])
def test_default_topology_and_execution_groups_are_preserved(kind):
    plain, _, _, _ = build(kind)
    explicit_none, _, _, _ = build(kind, chiplet_domain=None)
    tagged, _, _, _ = build(kind, chiplet_domain=2**32 - 1)
    def topology(graph):
        nodes = list(graph)
        return ([type(n) for n in nodes],
                sorted((nodes.index(a), nodes.index(b)) for a, b in graph.edges()))
    assert topology(plain) == topology(explicit_none)
    if kind == 'spatial':
        assert topology(plain) == topology(tagged)
    else:
        assert sum(isinstance(n, (Bufferize, Streamify)) for n in plain) == 8
        assert not any(isinstance(n, (Bufferize, Streamify)) for n in tagged)
    assert all(n.chiplet_placement is None for n in plain)
    assert all(n.chiplet_placement is None for n in explicit_none)
    assert all(n.chiplet_placement.domain == 2**32 - 1 for n in tagged)
    assert all(n.group_id == 7 and n.parallel_factor == 1 for n in tagged)


def test_row_tp4_streams_gemms_into_contributing_reducers_without_materialization():
    graph, out, x, w = build('row', chiplet_domain=9)
    gemms = [n for n in graph if isinstance(n, BinaryMapAccum)]
    for shard, gemm in enumerate(gemms):
        owner = ChipletPlacement(9, shard)
        assert gemm.chiplet_placement == gemm.in2.chiplet_placement == owner
        stream = gemm.in1
        assert get_stream(stream).shape == (1, 2, 4, 2)
        while isinstance(stream, Reshape):
            assert stream.chiplet_placement == owner
            stream = stream.input
        assert stream[1] == shard
        assert isinstance(stream[0], Parallelize)
        assert stream[0].parallelize_rank == 0
    assert not any(isinstance(n, (Bufferize, Streamify)) for n in graph)
    source = next(n for n in graph if isinstance(n, LinearOffChipLoad) and n.underlying is x)
    assert source.chiplet_placement == ChipletPlacement(9, 0)
    assert source.stride == (8, 0, 1, 2)
    assert source.out_shape_tiled == (2, 4, 2, 4)
    assert all(n.chiplet_placement == source.chiplet_placement for n in graph
               if isinstance(n, (Flatten, Parallelize)))
    for add in (n for n in graph if isinstance(n, BinaryMap)):
        assert add.chiplet_placement in (add.in1.chiplet_placement, add.in2.chiplet_placement)
    assert out.chiplet_placement == ChipletPlacement(9, 0)
    partials = [shard @ gemm.in2.underlying.T
                for shard, gemm in zip(x.chunk(4, dim=-1), gemms)]
    torch.testing.assert_close(sum(partials), x @ w.T)


def test_spatial_cell_owners_cover_readers_broadcast_sums_and_reassembly():
    graph, out, x, w = build('spatial', chiplet_domain=9)
    gemms = [n for n in graph if isinstance(n, BinaryMapAccum)]
    for shard, gemm in enumerate(gemms):
        assert gemm.chiplet_placement == gemm.in2.chiplet_placement == ChipletPlacement(9, shard)
    for row in range(2):
        taps = gemms[2 * row].in1[0]
        assert taps.chiplet_placement == taps.input.chiplet_placement == ChipletPlacement(9, 2 * row)
        torch.testing.assert_close(taps.input.underlying, x[:, row*8:(row+1)*8])
    for add in (n for n in graph if isinstance(n, BinaryMap)):
        assert add.chiplet_placement == add.in2.chiplet_placement
    assert out.chiplet_placement == ChipletPlacement(9, 2)
    assert all(n.chiplet_placement is not None for n in graph)
    columns = [sum(x[:, r*8:(r+1)*8] @ gemms[2*r+c].in2.underlying.T
                   for r in range(2)) for c in range(2)]
    torch.testing.assert_close(torch.cat(columns, dim=-1), x @ w.T)


def test_row_tp1_adds_no_nodes_and_preserves_existing_graph():
    graph = MultiDiGraph()
    preexisting = LinearOffChipLoad(torch.zeros(2, 2), (1, 1), (1, 1), 2, 2, par_dispatch=1)
    graph.add_node(preexisting)
    out = Linear_TP_Row(graph, torch.zeros(4, 8), torch.zeros(6, 8),
                        LinearTileConfig(2, 2, 3), 64, True,
                        tp_degree=1, chiplet_domain=0)
    assert len(graph) == 4
    assert preexisting.chiplet_placement is None
    assert all(n.chiplet_placement == ChipletPlacement(0, 0) for n in graph if n is not preexisting)
    assert isinstance(out, BinaryMapAccum)


@pytest.mark.parametrize('size,shape,strides', [
    (64, (4, 4), (0, 1)), (1024, (64, 16, 4), (0, 1, 16)),
])
def test_chiplet_reader_omits_singleton_axes_and_restores_m_once_after_reduction(size, shape, strides):
    graph = MultiDiGraph()
    x = torch.zeros(16, size)
    result = Linear_TP_Row(graph, x, torch.zeros(size, size),
                           LinearTileConfig(16, 16, 16), 1024, True,
                           tp_degree=4, chiplet_domain=0)
    source = next(n for n in graph if isinstance(n, LinearOffChipLoad) and n.underlying is x)
    assert source.out_shape_tiled == shape
    assert source.stride == strides
    assert get_stream(result).shape == (1, 1, size // 16)
    assert isinstance(result, Reshape)
    assert isinstance(result.input, BinaryMap)
    for gemm in (n for n in graph if isinstance(n, BinaryMapAccum)):
        assert get_stream(gemm.in1).shape == (1, size // 16, size // 64)
        assert get_stream(gemm.in2).shape == get_stream(gemm.in1).shape


@pytest.mark.parametrize('option', ['load_parallel_factor', 'matmul_parallel_factor'])
def test_chiplet_row_rejects_nonunit_hardware_parallelism(option):
    with pytest.raises(ValueError, match='parallel_factor'):
        build('row', chiplet_domain=0, **{option: 2})


@pytest.mark.parametrize('size', [64, 1024])
def test_paired_examples_share_seeded_inputs_and_colocate_stores(monkeypatch, size):
    for dimension in ('K', 'N'):
        if size == 1024:
            monkeypatch.delenv(f'CHIPLET_LINEAR_{dimension}', raising=False)
        else:
            monkeypatch.setenv(f'CHIPLET_LINEAR_{dimension}', str(size))
    graphs = []
    for kind in ('row', 'spatial'):
        path = Path(__file__).parents[2] / f'example/programs/tiny_linear_chiplet_{kind}.py'
        assert path.exists(), f'missing paired example: {path.name}'
        spec = importlib.util.spec_from_file_location(path.stem, path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        graph = module.build_graph(42)
        graphs.append(graph)
        store = next(n for n in graph if isinstance(n, OffChipStore))
        assert store.get_untiled_shape() == (16, size)
        assert store.chiplet_placement == store.input.chiplet_placement
        assert all(n.chiplet_placement is not None and n.parallel_factor == 1 for n in graph)
        assert module.OUTPUT_STEM == path.stem
        if kind == 'row':
            assert all(n.in2.tile_row == size for n in graph if isinstance(n, BinaryMapAccum))
        else:
            assert all(n.in2.tile_row == size // 2 for n in graph if isinstance(n, BinaryMapAccum))
    rg = [n for n in graphs[0] if isinstance(n, BinaryMapAccum)]
    sg = [n for n in graphs[1] if isinstance(n, BinaryMapAccum)]
    row_w = torch.cat([n.in2.underlying for n in rg], dim=1)
    spatial_w = torch.cat([torch.cat([sg[r*2+c].in2.underlying for r in range(2)], dim=1)
                           for c in range(2)], dim=0)
    torch.testing.assert_close(row_w, spatial_w, rtol=0, atol=0)
    row_x = next(n.underlying for n in graphs[0] if isinstance(n, LinearOffChipLoad)
                 and n.underlying.shape == (16, size))
    spatial_x = torch.cat([sg[r*2].in1[0].input.underlying for r in range(2)], dim=-1)
    torch.testing.assert_close(row_x, spatial_x, rtol=0, atol=0)


@pytest.mark.parametrize('rows,cols', [(1, 1), (1, 3), (3, 1), (2, 2), (3, 2)])
@pytest.mark.parametrize('shared', [False, True])
@pytest.mark.parametrize('spatial', [False, True])
def test_spatial_ownership_covers_alternative_routing(rows, cols, shared, spatial):
    graph = MultiDiGraph()
    result = Linear_Spatial(graph, torch.zeros(4, rows*4), torch.zeros(cols*4, rows*4),
                            LinearTileConfig(2, 2, 2), 64, True,
                            grid_rows=rows, grid_cols=cols, share_weight_readers=shared,
                            spatial_activation_reads=spatial, chiplet_domain=9)
    assert all(n.chiplet_placement is not None for n in graph)
    gemms = [n for n in graph if isinstance(n, BinaryMapAccum)]
    assert [n.chiplet_placement for n in gemms] == [ChipletPlacement(9, s) for s in range(rows*cols)]
    assert result.chiplet_placement == ChipletPlacement(9, (rows-1)*cols)


@pytest.mark.parametrize('kind', ['row', 'spatial', 'row_wide', 'row_default', 'spatial_default',
                                 'row_batched', 'row_batched_untransposed', 'row_batched_singleton'])
def test_chiplet_example_step_perf_matches_torch(tmp_path, kind):
    root = Path(__file__).resolve().parents[1]
    env = dict(os.environ, PYTHONPATH=os.pathsep.join(str(p) for p in
               [root, root/'src', root/'src/step_py', root/'src/proto']),
               CHIPLET_LINEAR_K='64', CHIPLET_LINEAR_N='64', PYTHONUNBUFFERED='1')
    log = tmp_path/'simulation.log'
    with log.open('w') as stream:
        try:
            result = subprocess.run([sys.executable, __file__, str(tmp_path), kind],
                                    env=env, stdout=stream, stderr=subprocess.STDOUT, timeout=45)
        except subprocess.TimeoutExpired:
            pytest.fail('step-perf timed out: ' + log.read_text()[-4000:])
    assert result.returncode == 0, log.read_text()[-6000:]


if __name__ == '__main__':
    import numpy as np
    from sim import simulate, HBMConfig, SimConfig
    os.chdir(sys.argv[1])
    generator = torch.Generator().manual_seed(42)
    k = 1024 if 'default' in sys.argv[2] else (128 if 'batched' in sys.argv[2] else 64)
    n = 256 if 'wide' in sys.argv[2] else k
    m = 16 if 'singleton' in sys.argv[2] else 32
    x = torch.randn((2, 3, m, k) if 'batched' in sys.argv[2] else (16, k), generator=generator)
    w = torch.randn(n, k, generator=generator) * (k ** -0.5)
    if sys.argv[2] not in ('row', 'spatial', 'row_default', 'spatial_default'):
        from rewrite.broadcast import infer_broadcast
        graph = MultiDiGraph()
        transposed = 'untransposed' not in sys.argv[2]
        result = Linear_TP_Row(graph, x, w if transposed else w.T.contiguous(),
                               LinearTileConfig(16, 16, 16), 1024, True,
                               tp_degree=4, chiplet_domain=0, weight_transposed=transposed)
        store = OffChipStore(graph, result, par_dispatch=1, store_file_name='output').on_chiplet(domain=0, shard=0)
        assert store.get_untiled_shape() == tuple(x.shape[:-1]) + (n,)
        graph = infer_broadcast(graph)
    else:
        kind = sys.argv[2]
        if kind.endswith('_default'):
            kind = kind.removesuffix('_default')
            os.environ.pop('CHIPLET_LINEAR_K', None)
            os.environ.pop('CHIPLET_LINEAR_N', None)
        path = Path(__file__).resolve().parents[2] / f'example/programs/tiny_linear_chiplet_{kind}.py'
        spec = importlib.util.spec_from_file_location(path.stem, path)
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        graph = module.build_graph(42)
    simulate(graph, False, HBMConfig(64, 32, 2, 2, 1, 14),
             SimConfig(channel_depth=2, functional_sim=True), 'chiplet.pb')
    actual = torch.from_numpy(np.load('output.npy')).reshape(*x.shape[:-1], n)
    torch.testing.assert_close(actual, x @ w.T, atol=2e-6, rtol=2e-5)
