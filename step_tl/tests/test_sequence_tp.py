import dataclasses
import os
from pathlib import Path
import subprocess
import sys

import pytest
import torch
from networkx import MultiDiGraph

from end_to_end.attention.sequence_tp import plan_sequence_blocks, build_static_sequence_tp
from end_to_end.model_configs import SmallerQwen1_5b
from step_py.datatype import Float32, Stream, Tile
from step_py.functions import map_fn
from step_py.ops import BinaryMap, BinaryMapAccum, MockStreamOp, RandomOffChipLoad, RandomOffChipStore


def test_blocks_cover_each_request_once_and_last_shard_owns_tail():
    starts, counts = plan_sequence_blocks(torch.tensor([1, 3, 8]), 4)
    assert starts.tolist() == [[0, 0, 0, 0], [0, 0, 1, 2], [0, 2, 4, 6]]
    assert counts.tolist() == [[0, 0, 0, 1], [0, 1, 1, 1], [2, 2, 2, 2]]
    assert torch.equal(starts[:, -1] + counts[:, -1], torch.tensor([1, 3, 8]))


@pytest.mark.parametrize('degree', [0, -1, True, 1.5])
def test_reject_invalid_degree(degree):
    with pytest.raises(ValueError):
        plan_sequence_blocks(torch.tensor([2]), degree)


@pytest.mark.parametrize('lengths', [torch.tensor([0]), torch.tensor([-1]), torch.tensor([1.5])])
def test_reject_invalid_request_lengths(lengths):
    with pytest.raises(ValueError):
        plan_sequence_blocks(lengths, 2)


def inputs():
    graph = MultiDiGraph()
    config = dataclasses.replace(SmallerQwen1_5b(), num_heads=16, num_kv_heads=16,
                                 head_dim=32, hidden_dim=512, dim=512)
    shape = (1, 3, 16)
    return dict(step_graph=graph, model_config=config,
                query=MockStreamOp(Stream(Tile(Float32(), (1, 32)), shape)),
                key=MockStreamOp(Stream(Tile(Float32(), (1, 32)), shape)),
                value=MockStreamOp(Stream(Tile(Float32(), (1, 32)), shape)),
                k_cache=torch.zeros(3 * 8 * 16 * 16, 32), v_cache=torch.zeros(3 * 8 * 16 * 16, 32),
                idx=torch.tensor([0, 1, 2], dtype=torch.uint64),
                seq_len=torch.tensor([1, 3, 8], dtype=torch.uint64),
                offset=torch.tensor([0, 4, 15], dtype=torch.uint64),
                metadata_fifo_depth=1, cache_write_back_fifo_depth=1,
                cache_row_offset_tiled=8, tile_N=16,
                compute_bw={k: 256 for k in ['matmul', 'exp', 'multv', 'tile_wise_rowsum',
                                            'intra_tile_rowsum', 'softmax_div']})


@pytest.mark.parametrize('degree', [1, 2, 4])
def test_graph_loads_each_block_and_reduces_before_single_normalization(degree):
    kwargs = inputs()
    graph = kwargs['step_graph']
    out = build_static_sequence_tp(**kwargs, sequence_tp_degree=degree)
    assert out.stream.shape == (3, 16)
    assert out.stream.stream_dtype.shape == (1, 32)
    loads = [n for n in graph if isinstance(n, RandomOffChipLoad)]
    stores = [n for n in graph if isinstance(n, RandomOffChipStore)]
    assert len(loads) == 2 * degree
    assert all(n.tile_col == 32 and n.parallel_factor == 1 for n in loads)
    assert len(stores) == 2  # Only the last sequence shard appends/writes K and V.
    assert sum(isinstance(n, BinaryMapAccum) for n in graph) == degree
    divisions = [n for n in graph if isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Div)]
    assert divisions == [out]
    if degree > 1:
        assert isinstance(out.in1.fn, map_fn.Add)
        assert isinstance(out.in2.fn, map_fn.Add)


def test_reject_unsupported_modes_before_building_nodes():
    kwargs = inputs()
    with pytest.raises(NotImplementedError):
        build_static_sequence_tp(**kwargs, sequence_tp_degree=2, online_softmax=True)
    assert len(kwargs['step_graph']) == 0


@pytest.mark.parametrize('k_degree,v_degree', [(2, 2), (2, 1), (1, 2)])
def test_combined_reductions_and_explicit_loads(k_degree, v_degree):
    from step_py.ops import UnaryMap, StaticReassemble
    kwargs = inputs()
    graph = kwargs['step_graph']
    build_static_sequence_tp(**kwargs, sequence_tp_degree=2,
                             k_cache_tp_degree=k_degree, v_cache_tp_degree=v_degree)
    loads = [n for n in graph if isinstance(n, RandomOffChipLoad)]
    assert len(loads) == 2 * (k_degree + v_degree)
    assert all(n.parallel_factor == 1 for n in loads)
    assert sum(isinstance(n, RandomOffChipStore) for n in graph) == k_degree + v_degree
    assert sum(isinstance(n, BinaryMapAccum) for n in graph) == 2 * v_degree
    divisions = [n for n in graph if isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Div)]
    assert len(divisions) == v_degree
    assert all(n.in2 is divisions[0].in2 for n in divisions)
    assert all(isinstance(n.in1.fn, map_fn.Add) for n in divisions)
    exps = [n for n in graph if isinstance(n, UnaryMap) and isinstance(n.fn, map_fn.Exp)]
    assert len(exps) == 2
    if k_degree > 1:
        assert all(isinstance(n.input.fn, map_fn.Add) for n in exps)
    assert sum(isinstance(n, StaticReassemble) for n in graph) == int(v_degree > 1)


@pytest.mark.parametrize('name', ['k_cache_tp_degree', 'v_cache_tp_degree'])
def test_invalid_column_degree_adds_no_nodes(name):
    kwargs = inputs()
    with pytest.raises(ValueError):
        build_static_sequence_tp(**kwargs, **{name: 3})
    assert not kwargs['step_graph']


def _functional_case(directory, degree, heads=1, query_per_head=1, k_degree=1, v_degree=1, chiplet_domain=None):
    """Real STeP execution, not a second Python implementation of the builder."""
    import numpy as np
    from end_to_end.attention.kv_cache_tp import infer_broadcast_with_ownership as infer_broadcast
    from sim import HBMConfig, SimConfig, simulate
    from step_py.ops import LinearOffChipLoad, OffChipStore, PromoteOuter

    os.chdir(directory)
    torch.manual_seed(7)
    kwargs = inputs()
    width = 16 * max(k_degree, v_degree)
    cfg = dataclasses.replace(kwargs['model_config'], num_heads=heads * query_per_head,
                              num_kv_heads=heads, query_per_kvhead=query_per_head,
                              head_dim=width, hidden_dim=width * heads * query_per_head,
                              dim=width * heads * query_per_head)
    graph = MultiDiGraph()
    qs = torch.randn(3, heads, query_per_head, width) * 0.1
    ks, vs = [torch.randn(3, heads, width) * 0.1 for _ in range(2)]
    # Legacy baseline writes at base + count rather than base + count - 1;
    # retain a guard tile so that independent baseline comparison can finish.
    guard = 1 if degree == 0 else 0
    cache_k, cache_v = [torch.randn((3 * 8 + guard) * 16 * heads, width) * 0.1 for _ in range(2)]
    # Length 1 exercises empty lanes; length 3 is uneven for both TP=2 and 4.
    lengths = torch.tensor([1, 3, 8], dtype=torch.uint64)
    offsets = torch.tensor([0, 4, 15], dtype=torch.uint64)
    request_ids = torch.tensor([2, 0, 1] if heads > 1 else [0, 1, 2], dtype=torch.uint64)
    def load(tensor, rows=1):
        return LinearOffChipLoad(tensor.reshape(-1, width), stride=(heads, 1), out_shape_tiled=(3, heads),
                                 tile_row=rows, tile_col=width, par_dispatch=1)
    kwargs.update(step_graph=graph, model_config=cfg, query=load(qs, query_per_head), key=load(ks), value=load(vs),
                  k_cache=cache_k, v_cache=cache_v, seq_len=lengths, offset=offsets, idx=request_ids)
    if degree == 0:
        from end_to_end.attention.static_parallel import build_static
        output = build_static(**kwargs)
    else:
        output = build_static_sequence_tp(**kwargs, sequence_tp_degree=degree,
                                          k_cache_tp_degree=k_degree, v_cache_tp_degree=v_degree, chiplet_domain=chiplet_domain)
    OffChipStore(graph=graph, input=PromoteOuter(graph, output), par_dispatch=1, store_file_name='attention')
    simulate(infer_broadcast(graph), False, HBMConfig(64, 32, 2, 2, 1, 14),
             SimConfig(channel_depth=2, functional_sim=True), 'attention.pb')
    # OffChipStore assembles head tiles horizontally and query rows vertically.
    actual = torch.from_numpy(np.load('attention.npy')).reshape(
        3, query_per_head, heads, width).permute(0, 2, 1, 3)
    expected = []
    for b, (length, offset) in enumerate(zip(lengths.tolist(), offsets.tolist())):
        request = int(request_ids[b])
        per_head = []
        for h in range(heads):
            kb = cache_k.reshape(-1, heads, width)[request * 8 * 16:request * 8 * 16 + length * 16, h].clone()
            vb = cache_v.reshape(-1, heads, width)[request * 8 * 16:request * 8 * 16 + length * 16, h].clone()
            kb[(length - 1) * 16 + offset] = ks[b, h]
            vb[(length - 1) * 16 + offset] = vs[b, h]
            per_head.append(torch.softmax(qs[b, h] @ kb.T, dim=-1) @ vb)
        expected.append(torch.stack(per_head))
    torch.testing.assert_close(actual, torch.stack(expected), atol=2e-6, rtol=2e-5)
    if degree > 0:
        stores = [n for n in graph if isinstance(n, RandomOffChipStore)]
        assert len(stores) == k_degree + v_degree
        shard_indices = {False: 0, True: 0}
        for store in stores:
            before, live = (cache_v, vs) if store.transposed else (cache_k, ks)
            wanted = before.reshape(3, 8 * 16, heads, width).clone()
            for b, (length, offset) in enumerate(zip(lengths.tolist(), offsets.tolist())):
                wanted[int(request_ids[b]), (length - 1) * 16 + offset] = live[b]
            wanted = wanted.permute(0, 2, 1, 3).contiguous().reshape(-1, width)
            count = v_degree if store.transposed else k_degree
            wanted = wanted.chunk(count, dim=-1)[shard_indices[store.transposed]].contiguous()
            shard_indices[store.transposed] += 1
            # step-perf appends .npy to the serialized input-sidecar path.
            written = torch.from_numpy(np.load(store.store_file_name + '.npy')).reshape_as(wanted)
            torch.testing.assert_close(written, wanted)


@pytest.mark.parametrize('degree,heads,query_per_head,k_degree,v_degree',
                         [(0, 1, 1, 1, 1), (1, 1, 1, 1, 1), (2, 1, 1, 1, 1),
                          (4, 1, 1, 1, 1), (2, 3, 1, 1, 1), (4, 3, 1, 1, 1), (2, 2, 2, 1, 1),
                          (2, 3, 1, 2, 2), (4, 2, 1, 2, 1), (2, 2, 1, 1, 2),
                          (2, 2, 2, 2, 4), (1, 2, 1, 4, 2), (3, 2, 1, 3, 3)])
def test_functional_attention_matches_torch_with_uneven_and_empty_blocks(tmp_path, degree, heads, query_per_head, k_degree, v_degree):
    # Isolate Rust panics/deadlocks and keep serialization sidecars out of the repo.
    env = dict(os.environ)
    root = Path(__file__).resolve().parents[1]
    env['PYTHONPATH'] = os.pathsep.join(str(p) for p in
        [root, root / 'src', root / 'src/step_py', root / 'src/proto'])
    log = tmp_path / 'simulation.log'
    env['PYTHONUNBUFFERED'] = '1'
    with log.open('w') as stream:
        try:
            result = subprocess.run([sys.executable, str(Path(__file__).resolve()), str(tmp_path),
                                     str(degree), str(heads), str(query_per_head), str(k_degree), str(v_degree)],
                                    env=env, text=True, stdout=stream, stderr=subprocess.STDOUT, timeout=15)
        except subprocess.TimeoutExpired:
            pytest.fail('functional simulator timed out:\n' + log.read_text()[-6000:])
    assert result.returncode == 0, log.read_text()[-6000:]


@pytest.mark.parametrize('domain', [None, 9])
def test_chiplet_ownership_is_independent_of_execution_groups(domain):
    from step_py.ops import UnaryMap
    kwargs = inputs()
    kwargs.update(group_id_load=10, group_id_kcache=11, group_id_vcache=12,
                  group_id_attn=13, group_id_merge=14)
    graph = kwargs['step_graph']
    build_static_sequence_tp(**kwargs, sequence_tp_degree=2,
                             k_cache_tp_degree=2, v_cache_tp_degree=2,
                             chiplet_domain=domain)
    if domain is None:
        assert all(n.chiplet_placement is None for n in graph)
        return
    assert all(n.chiplet_placement is not None for n in graph)
    assert {n.chiplet_placement.domain for n in graph} == {9}
    # Shared live K/V belong beside the last lane's append/writeback. Q remains
    # on lane zero, and formatting must not pull live K/V back onto that owner.
    assert kwargs['query'].chiplet_placement.shard == 0
    for source in (kwargs['key'], kwargs['value']):
        assert source.chiplet_placement.shard == 2
        assert all(n.chiplet_placement.shard == 2 for n in graph.successors(source))
    def owners(nodes):
        return [n.chiplet_placement.shard for n in nodes]
    assert owners([n for n in graph if isinstance(n, RandomOffChipLoad)]) == [0, 1, 0, 1, 2, 3, 2, 3]
    assert owners([n for n in graph if isinstance(n, RandomOffChipStore)]) == [2, 3, 2, 3]
    assert owners([n for n in graph if isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Matmul)]) == [0, 1, 2, 3]
    assert owners([n for n in graph if isinstance(n, BinaryMapAccum)]) == [0, 1, 2, 3]
    assert owners([n for n in graph if isinstance(n, UnaryMap) and isinstance(n.fn, map_fn.Exp)]) == [0, 2]
    divisions = [n for n in graph if isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Div)]
    assert owners(divisions) == [0, 1]
    assert divisions[0].in2 is divisions[1].in2
    assert divisions[0].in2.chiplet_placement.shard == 0
    for n in graph:
        if isinstance(n, (RandomOffChipLoad, RandomOffChipStore)):
            addr = n.raddr if isinstance(n, RandomOffChipLoad) else n.waddr
            assert addr.chiplet_placement == n.chiplet_placement
            if isinstance(n, RandomOffChipStore):
                # Compiler contraction requires this address/append chain to
                # remain colocated with the physical shard's write endpoint.
                assert isinstance(addr.input.fn, map_fn.CacheWriteAddrGen)
                assert addr.input.chiplet_placement == n.chiplet_placement
                taps = n.wdata[0]
                appended = taps.input
                positioned = appended.in1
                partition = positioned.in1[0]
                assert all(op.chiplet_placement == n.chiplet_placement
                           for op in (taps, appended, positioned, partition))

def test_chiplet_functional_attention_and_cache_writeback(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    _functional_case(tmp_path, 2, heads=2, query_per_head=2,
                     k_degree=2, v_degree=2, chiplet_domain=9)

def test_inferred_broadcasts_keep_their_producer_owner():
    from end_to_end.attention.kv_cache_tp import infer_broadcast_with_ownership
    from step_py.ops import Broadcast
    kwargs = inputs()
    graph = kwargs['step_graph']
    build_static_sequence_tp(**kwargs, sequence_tp_degree=2,
                             k_cache_tp_degree=2, v_cache_tp_degree=2,
                             chiplet_domain=9)
    original_owners = {n: n.chiplet_placement for n in graph}
    graph = infer_broadcast_with_ownership(graph)
    assert all(n.chiplet_placement == owner for n, owner in original_owners.items())
    assert all(n.chiplet_placement is not None for n in graph)
    for node in graph:
        if isinstance(node, Broadcast):
            producer = node.input[0] if isinstance(node.input, tuple) else node.input
            assert node.chiplet_placement == producer.chiplet_placement

def test_reduction_helper_can_assign_owner_without_changing_inputs():
    from end_to_end.attention.kv_cache_tp import balanced_add
    graph = MultiDiGraph()
    values = [MockStreamOp(Stream(Tile(Float32(), (1, 16)), (1,))) for _ in range(3)]
    result = balanced_add(graph, values, 16, 7, chiplet_domain=8, chiplet_shard=2)
    assert result.chiplet_placement.domain == 8
    assert result.chiplet_placement.shard == 2
    assert all(n.chiplet_placement is None for n in values)
    assert all(n.chiplet_placement == result.chiplet_placement
               for n in graph if isinstance(n, BinaryMap))

def test_none_ownership_preserves_default_graph_and_group_contract():
    def signature(explicit_none):
        kwargs = inputs()
        graph = kwargs['step_graph']
        build_static_sequence_tp(**kwargs, sequence_tp_degree=2,
                                 k_cache_tp_degree=2, v_cache_tp_degree=2,
                                 **({'chiplet_domain': None} if explicit_none else {}))
        indices = {n: i for i, n in enumerate(graph)}
        assert all(n.chiplet_placement is None for n in graph)
        return ([(type(n), n.group_id, type(getattr(n, 'fn', None))) for n in graph],
                [(indices[a], indices[b]) for a, b in graph.edges()])
    assert signature(True) == signature(False)

if __name__ == '__main__':
    _functional_case(sys.argv[1], *(int(arg) for arg in sys.argv[2:]))
