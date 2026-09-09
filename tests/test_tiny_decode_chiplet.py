"""Standalone decode pilot: ownership, actual numerical output and writeback."""
import numpy as np
import pytest
import torch

from programs.tiny_decode_chiplet import build_graph, make_inputs, reference
from sim import HBMConfig, SimConfig, simulate
from step_py.ops import BinaryMap, BinaryMapAccum, RandomOffChipStore
from step_py.functions import map_fn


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
    assert all(n.chiplet_placement is not None for n in graph)
    assert {n.chiplet_placement.domain for n in graph} == {0}
    assert {n.chiplet_placement.shard for n in graph} == {0, 1, 2, 3}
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
