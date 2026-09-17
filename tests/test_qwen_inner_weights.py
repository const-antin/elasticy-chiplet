import json
import struct

import torch
import pytest


def test_load_only_requested_inner_layer(tmp_path):
    from end_to_end.qwen_weights import load_layer_weights

    tensors = {
        "model.layers.1.mlp.gate.weight": torch.arange(12).reshape(3, 4).to(torch.bfloat16),
        "model.layers.0.mlp.gate.weight": torch.zeros(3, 4, dtype=torch.bfloat16),
    }
    header, payload = {}, bytearray()
    for name, value in tensors.items():
        raw = value.view(torch.uint16).numpy().tobytes()
        header[name] = {"dtype": "BF16", "shape": list(value.shape),
                        "data_offsets": [len(payload), len(payload) + len(raw)]}
        payload.extend(raw)
    encoded = json.dumps(header).encode()
    (tmp_path / "weights.safetensors").write_bytes(struct.pack("<Q", len(encoded)) + encoded + payload)
    (tmp_path / "model.safetensors.index.json").write_text(json.dumps({
        "weight_map": {name: "weights.safetensors" for name in tensors}}))
    (tmp_path / "config.json").write_text(json.dumps({"model_type": "qwen2_moe"}))
    weights = load_layer_weights(checkpoint_dir=tmp_path, layer_index=1)
    assert set(weights.state) == {"mlp.gate.weight"}
    torch.testing.assert_close(weights.state["mlp.gate.weight"], tensors["model.layers.1.mlp.gate.weight"].float())


def test_qwen_routing_keeps_original_softmax_mass():
    from end_to_end.qwen_weights import routing

    x = torch.tensor([[1., 0.]])
    gate = torch.tensor([[1., 0.], [2., 0.], [3., 0.]])
    indices, probabilities = routing(x, gate, 2)
    assert indices.tolist() == [[2, 1]]
    torch.testing.assert_close(probabilities, torch.softmax(torch.tensor([[1., 2., 3.]]), -1)[:, [2, 1]])
    assert probabilities.sum() < 1


def test_inner_layer_rejects_duplicate_padding_correction(monkeypatch):
    from programs._qwen_inner_common import build_inner_layer
    monkeypatch.setenv("ELASTICY_LMASK", "1")
    with pytest.raises(ValueError, match="double correction"):
        build_inner_layer(is_tiny=True, online_softmax=True)


def test_inner_moe_graph_matches_torch_with_shared_expert(tmp_path, monkeypatch):
    import numpy as np
    import step_perf
    from networkx import MultiDiGraph
    from end_to_end.qwen_weights import tiny_layer_weights, routing
    from end_to_end.qwen_moe import build_moe, reference_moe
    from rewrite.broadcast import infer_broadcast
    from step_py.ops import LinearOffChipLoad, Flatten, OffChipStore, RepeatStatic, Shuffle
    from sim import serialize, HBMConfig, SimConfig
    from utils.gold_checking import reconstruct_numpy

    monkeypatch.chdir(tmp_path)
    weights = tiny_layer_weights(7)
    x = torch.randn(16, 128) * .1
    indices, probabilities = routing(x, weights.state["mlp.gate.weight"], 4)
    graph = MultiDiGraph()
    rows = Flatten(graph, LinearOffChipLoad(x, (1, 1), (16, 1), 1, 128, 4), 0, 1)
    out = build_moe(graph, rows, x, indices, probabilities, weights)
    OffChipStore(graph, RepeatStatic(graph, out, 1), 4, store_file_name="moe")
    assert sum(isinstance(n, Shuffle) for n in graph) == 3
    serialize(infer_broadcast(graph), "graph.pb", True)
    passed, *_ = step_perf.run_graph("graph.pb", False, HBMConfig(64, 32, 2, 2, 1, 14), SimConfig(channel_depth=2), None)
    assert passed
    actual = torch.from_numpy(reconstruct_numpy("moe"))
    expected = reference_moe(x, indices, probabilities, weights)
    torch.testing.assert_close(actual.reshape_as(expected), expected, atol=2e-5, rtol=2e-4)


@pytest.mark.parametrize("online_softmax", [False, True])
@pytest.mark.parametrize("large_scores", [False, True, "negative"])
def test_complete_inner_layer_matches_eager_oracle(tmp_path, monkeypatch, online_softmax, large_scores):
    import numpy as np
    import step_perf
    from programs._qwen_inner_common import build_inner_layer
    from sim import serialize, HBMConfig, SimConfig

    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("ELASTICY_BATCH", "16")
    if large_scores:
        monkeypatch.setenv("ELASTICY_UNIFORM_TOKENS", "0" if large_scores == "negative" else "19")
    else:
        # Exercise different cache tile counts, partial tiles, and empty past.
        monkeypatch.delenv("ELASTICY_UNIFORM_TOKENS", raising=False)
        original_load = np.load
        def load_trace(path, *args, **kwargs):
            if "conv_stdev" in str(path):
                return np.array([0, 1, 15, 16, 19, 31, 32, 47] * 2)
            return original_load(path, *args, **kwargs)
        monkeypatch.setattr(np, "load", load_trace)
    if large_scores:
        from end_to_end.qwen_weights import tiny_layer_weights
        weights = tiny_layer_weights(7)
        for projection in ("q", "k"):
            weights.state[f"self_attn.{projection}_proj.weight"] *= 100
        if large_scores == "negative":
            for projection, sign in (("q", 1), ("k", -1)):
                weights.state[f"self_attn.{projection}_proj.weight"].zero_()
                weights.state[f"self_attn.{projection}_proj.bias"].fill_(sign * 20)
        monkeypatch.setattr("programs._qwen_inner_common.tiny_layer_weights", lambda seed: weights)
    graph = build_inner_layer(seed=7, online_softmax=online_softmax, is_tiny=True)
    serialize(graph, "graph.pb", True)
    passed, *_ = step_perf.run_graph("graph.pb", False, HBMConfig(64, 32, 2, 2, 1, 14), SimConfig(channel_depth=2), None)
    assert passed
    expected = np.load("qwen_inner_expected.npy")
    actual = np.load("qwen_inner_output.npy").reshape(expected.shape)
    np.testing.assert_allclose(actual, expected, atol=2e-5, rtol=2e-4)
