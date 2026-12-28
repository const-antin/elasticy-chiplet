import numpy as np
import pytest
import torch

from programs.masked_flash_decode import build_graph, reference, inputs
from sim import serialize, HBMConfig, SimConfig


def run(graph):
    import step_perf
    serialize(graph, "graph.pb", True)
    passed, *_ = step_perf.run_graph("graph.pb", False, HBMConfig(64, 32, 2, 2, 1, 14),
                                    SimConfig(channel_depth=2, functional_sim=True), None)
    assert passed


@pytest.mark.parametrize("lengths", [(1, 17, 33), (16, 32, 48), (2, 15, 63)])
def test_compiled_masked_decode_matches_valid_tokens(tmp_path, monkeypatch, lengths):
    monkeypatch.chdir(tmp_path)
    graph = build_graph(lengths=lengths)
    run(graph)
    expected = reference(lengths=lengths)
    actual = torch.from_numpy(np.load("output.npy")).reshape_as(expected)
    torch.testing.assert_close(actual, expected, atol=2e-6, rtol=2e-5)
    # Check cache mutation too: chunk padding must not relocate the new token.
    from step_py.ops import RandomOffChipStore
    _, k, v, kc, vc = inputs(lengths=lengths)
    for row, length in enumerate(lengths):
        kc[row, :, length - 1] = k[row]
        vc[row, :, length - 1] = v[row]
    for store in (n for n in graph if isinstance(n, RandomOffChipStore)):
        expected_cache = vc if store.transposed else kc
        actual_cache = torch.from_numpy(np.load(store.store_file_name + ".npy"))
        torch.testing.assert_close(actual_cache.reshape_as(expected_cache), expected_cache)


def test_mask_address_order_and_whole_padding_tiles():
    from end_to_end.attention.padding_mask import decode_padding_bias
    mask = decode_padding_bias([1, 17], capacity_tiles=4, tile_n=16, num_kv_heads=2)
    mask = mask.reshape(2, 2, 64)
    for row, valid in enumerate((1, 17)):
        assert bool((mask[row, :, :valid] == 0).all())
        assert bool(torch.isneginf(mask[row, :, valid:]).all())


@pytest.mark.parametrize("counts", [[0], [65], [-1], [1.5]])
def test_mask_rejects_invalid_counts(counts):
    from end_to_end.attention.padding_mask import decode_padding_bias
    with pytest.raises(ValueError):
        decode_padding_bias(counts, capacity_tiles=4, tile_n=16, num_kv_heads=1)


def test_negative_scores_and_empty_chunks(tmp_path, monkeypatch):
    import programs.masked_flash_decode as program
    original = program.inputs
    def negative_inputs(*args, **kwargs):
        q, k, v, kc, vc = original(*args, **kwargs)
        q.fill_(1)
        k.fill_(-20)
        kc.fill_(-20)
        return q, k, v, kc, vc
    monkeypatch.setattr(program, "inputs", negative_inputs)
    monkeypatch.chdir(tmp_path)
    run(program.build_graph())
    expected = program.reference()
    actual = torch.from_numpy(np.load("output.npy")).reshape_as(expected)
    torch.testing.assert_close(actual, expected, atol=2e-6, rtol=2e-5)


@pytest.mark.parametrize("tile_n,width", [(32, 16), (16, 128), (32, 128)])
def test_folded_shapes_match_reference(tmp_path, monkeypatch, tile_n, width):
    monkeypatch.chdir(tmp_path)
    lengths = (1, 31, 65)
    capacity = 512
    run(build_graph(lengths=lengths, tile_n=tile_n, width=width, capacity=capacity))
    expected = reference(lengths=lengths, width=width, capacity=capacity)
    actual = torch.from_numpy(np.load("output.npy")).reshape_as(expected)
    torch.testing.assert_close(actual, expected, atol=2e-6, rtol=2e-5)


def test_complete_chunked_layer_matches_eager_reference(tmp_path, monkeypatch):
    from end_to_end.dynamic_combined_elasticy import run_dynamic_layer
    from end_to_end.qwen_weights import tiny_layer_weights
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("ELASTICY_BATCH", "16")
    monkeypatch.delenv("ELASTICY_UNIFORM_TOKENS", raising=False)
    original_load = np.load
    def load_trace(path, *args, **kwargs):
        if "conv_stdev" in str(path):
            return np.array([0, 1, 15, 16, 19, 31, 32, 47] * 2)
        return original_load(path, *args, **kwargs)
    monkeypatch.setattr(np, "load", load_trace)
    graph, _ = run_dynamic_layer(model_name="qwen1_5b", is_small=True,
        online_softmax=True, tile_seq_len=16, layer_weights=tiny_layer_weights(7),
        seed=7, run_simulation=False)
    run(graph)
    expected = np.load("qwen_inner_expected.npy")
    actual = np.load("qwen_inner_output.npy").reshape(expected.shape)
    np.testing.assert_allclose(actual, expected, atol=2e-5, rtol=2e-4)
