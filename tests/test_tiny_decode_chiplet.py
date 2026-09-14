"""Standalone decode pilot: ownership, actual numerical output and writeback."""
import numpy as np
import pytest
import torch

from programs.tiny_decode_chiplet import build_graph, make_inputs, reference
from sim import HBMConfig, SimConfig, simulate
from step_py.ops import (BinaryMap, BinaryMapAccum, RandomOffChipStore,
                         LinearOffChipLoad, OffChipStore, StaticReassemble)
from step_py.functions import map_fn


def test_decode_preserves_original_execution_contexts_separately_from_owners():
    from step_py.ops import RandomOffChipLoad
    graph = build_graph()
    assert {n.group_id for n in graph} == {7, 8, 9, 12}
    sources = [n for n in graph if isinstance(n, LinearOffChipLoad)]
    assert len(sources) == 3
    assert all(n.group_id == 7 and n.chiplet_placement.domain == 0 for n in sources)
    # Verified frontend e7ebd6aa places Q at owner zero and live K/V beside
    # their final-lane writeback. Execution groups remain independent.
    assert [n.chiplet_placement.shard for n in sources] == [0, 2, 2]
    shard_ops = [n for n in graph if isinstance(n, (RandomOffChipLoad, RandomOffChipStore, BinaryMapAccum))
                 or isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Matmul)]
    assert shard_ops and all(n.group_id == 8 for n in shard_ops)
    assert {n.chiplet_placement.shard for n in shard_ops} == {0, 1, 2, 3}
    divisions = [n for n in graph if isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Div)]
    assert len(divisions) == 2
    assert all(n.group_id == 12 and n.chiplet_placement.domain == 0 for n in divisions)
    assert [n.chiplet_placement.shard for n in divisions] == [0, 1]
    stores = [n for n in graph if isinstance(n, OffChipStore)]
    assert len(stores) == 1
    assert stores[0].group_id == stores[0].input.group_id == 9


@pytest.mark.parametrize('batch,sequence_length', [(2, 64), (16, 2048)])
def test_batched_decode_keeps_requests_and_cache_updates_separate(tmp_path, monkeypatch, batch, sequence_length):
    monkeypatch.chdir(tmp_path)
    sizes = dict(batch=batch, sequence_length=sequence_length, head_dim=128)
    graph = build_graph(**sizes)
    simulate(graph, False, HBMConfig(64, 32, 2, 2, 1, 14),
             SimConfig(channel_depth=2, functional_sim=True), 'decode.pb')
    q, k, v, kc, vc = make_inputs(**sizes)
    kc, vc = kc.reshape(batch, sequence_length, 128), vc.reshape(batch, sequence_length, 128)
    kc[:, -1], vc[:, -1] = k, v
    expected = torch.softmax(torch.einsum('bd,bsd->bs', q, kc), -1)
    expected = torch.einsum('bs,bsd->bd', expected, vc)
    torch.testing.assert_close(torch.from_numpy(np.load('output.npy')).reshape(batch, 128),
                               expected, atol=2e-6, rtol=2e-5)
    for store in (n for n in graph if isinstance(n, RandomOffChipStore)):
        cache = vc if store.transposed else kc
        column = store.chiplet_placement.shard - 2
        expected_cache = cache[:, :, column * 64:(column + 1) * 64]
        actual = torch.from_numpy(np.load(store.store_file_name + '.npy'))
        torch.testing.assert_close(actual.reshape_as(expected_cache), expected_cache)


def test_tiny_decode_numerics_and_ownership(tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    graph = build_graph()
    owned = [n for n in graph if n.chiplet_placement is not None]
    assert len(owned) < len(graph)
    assert {n.chiplet_placement.domain for n in owned} == {0}
    assert {n.chiplet_placement.shard for n in owned} == {0, 1, 2, 3}
    sources = [n for n in graph if isinstance(n, LinearOffChipLoad)]
    assert [n.chiplet_placement.shard for n in sources] == [0, 2, 2]
    reassembly = [n for n in graph if isinstance(n, StaticReassemble)]
    assert reassembly and all(n.chiplet_placement.shard == 0 for n in reassembly)
    stores = [n for n in graph if isinstance(n, OffChipStore)]
    assert stores and all(n.chiplet_placement is None for n in stores)
    assert all(n.parallel_factor == 1 for n in graph)
    mmus = [n for n in graph if isinstance(n, BinaryMapAccum) or
            (isinstance(n, BinaryMap) and isinstance(n.fn, map_fn.Matmul))]
    assert len(mmus) == 8
    assert [sum(n.chiplet_placement.shard == s for n in mmus) for s in range(4)] == [2, 2, 2, 2]
    simulate(graph, False, HBMConfig(64, 32, 2, 2, 1, 14),
             SimConfig(channel_depth=2, functional_sim=True), 'decode.pb')
    torch.testing.assert_close(torch.from_numpy(np.load('output.npy')).reshape(1, 32),
                               reference(), atol=2e-6, rtol=2e-5)
    _, k, v, kc, vc = make_inputs()
    kc[-1], vc[-1] = k[0], v[0]
    stores = [n for n in graph if isinstance(n, RandomOffChipStore)]
    assert len(stores) == 4
    for store in stores:
        cache = vc if store.transposed else kc
        column = store.chiplet_placement.shard - 2
        expected = cache[:, column * 16:(column + 1) * 16]
        actual = torch.from_numpy(np.load(store.store_file_name + '.npy')).reshape_as(expected)
        torch.testing.assert_close(actual, expected)
