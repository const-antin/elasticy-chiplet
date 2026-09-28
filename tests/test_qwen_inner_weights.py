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


@pytest.mark.parametrize("tensor_parallel", [1, 2])
@pytest.mark.parametrize("hot_experts", [False, True])
@pytest.mark.parametrize("batch", [1, 7, 16, 33])
def test_inner_moe_graph_matches_torch_with_shared_expert(tmp_path, monkeypatch, capfd, tensor_parallel, hot_experts, batch):
    import numpy as np
    import step_perf
    from networkx import MultiDiGraph
    from end_to_end.qwen_weights import tiny_layer_weights, routing
    from end_to_end.qwen_moe import build_moe, reference_moe
    from rewrite.broadcast import infer_broadcast
    from step_py.ops import LinearOffChipLoad, RandomOffChipLoad, Flatten, OffChipStore, RepeatStatic, Shuffle
    from sim import serialize, HBMConfig, SimConfig
    from utils.gold_checking import reconstruct_numpy

    monkeypatch.chdir(tmp_path)
    weights = tiny_layer_weights(7)
    x = torch.randn(batch, 128) * .1
    indices, probabilities = routing(x, weights.state["mlp.gate.weight"], 4)
    if hot_experts:
        indices = torch.arange(4).expand(batch, -1)
        probabilities = torch.tensor([.1, .2, .15, .05]).expand(batch, -1)
    graph = MultiDiGraph()
    rows = Flatten(graph, LinearOffChipLoad(x, (1, 1), (batch, 1), 1, 128, 4), 0, 1)
    out = build_moe(graph, rows, x, indices, probabilities, weights, tensor_parallel=tensor_parallel)
    OffChipStore(graph, RepeatStatic(graph, out, 1), 4, store_file_name="moe")
    assert sum(isinstance(n, Shuffle) for n in graph) == 3
    loads = [n for n in graph if isinstance(n, RandomOffChipLoad)]
    assert len(loads) == 3 * tensor_parallel
    assert sum(n.underlying.numel() for n in loads) == 3 * 60 * 128 * 128
    # Shared weights must be fetched once for the complete token batch.
    shared_loads = [n for n in graph if isinstance(n, LinearOffChipLoad) and n.group_id == 15]
    assert shared_loads
    assert all(n.out_shape_tiled[0] == 1 for n in shared_loads)
    serialize(infer_broadcast(graph), "graph.pb", True)
    monkeypatch.setenv("STEP_PERF_GRAPH_JSON", str(tmp_path / "step_perf_graph.json"))
    monkeypatch.setenv("STEP_PERF_TRACE", "jsonl")
    passed, *_ = step_perf.run_graph("graph.pb", True, HBMConfig(64, 32, 2, 2, 1, 14), SimConfig(channel_depth=2), None)
    assert passed
    # Count real source emissions, not allocated tensor sizes. A hot expert
    # bucket fits in one tile, irrespective of how many tokens select it.
    trace = capfd.readouterr().err
    runtime = json.loads((tmp_path / "step_perf_graph.json").read_text())
    weight_names = {str(n) for n in loads + shared_loads}
    channels = {c: n["name"] for n in runtime["nodes"] if n["name"] in weight_names
                for c in n["out_channels"]}
    from collections import Counter
    emissions = Counter()
    for line in trace.splitlines():
        if not line.startswith('{"tick"'):
            continue
        event = json.loads(line)
        if event.get("dir") == "send" and event.get("ch") in channels and event.get("msg", {}).get("kind") == "Tile":
            emissions[channels[event["ch"]]] += 1
    counts = torch.bincount(indices.flatten(), minlength=60)
    tile_rows = min(16, batch)
    expert_tiles = int(((counts + tile_rows - 1) // tile_rows).sum())
    assert sum(emissions[str(n)] * n.tile_row * n.tile_col for n in loads) == expert_tiles * 3 * 128 * 128
    assert sum(emissions[str(n)] * n.tile_row * n.tile_col for n in shared_loads) == 3 * 128 * 512 + 128
    actual = torch.from_numpy(reconstruct_numpy("moe"))
    expected = reference_moe(x, indices, probabilities, weights)
    torch.testing.assert_close(actual.reshape_as(expected), expected, atol=2e-5, rtol=2e-4)


@pytest.mark.parametrize("tensor_parallel", [1, 2])
@pytest.mark.parametrize("online_softmax", [False, True])
@pytest.mark.parametrize("large_scores", [False, True, "negative"])
def test_complete_inner_layer_matches_eager_oracle(tmp_path, monkeypatch, online_softmax, large_scores, tensor_parallel):
    import numpy as np
    import step_perf
    from programs._qwen_inner_common import build_inner_layer
    from sim import serialize, HBMConfig, SimConfig

    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv("ELASTICY_BATCH", "16")
    monkeypatch.setenv("ELASTICY_MOE_TP", str(tensor_parallel))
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
    assert json.loads((tmp_path / "qwen_inner_config.json").read_text())["moe_tensor_parallel"] == tensor_parallel
    serialize(graph, "graph.pb", True)
    passed, *_ = step_perf.run_graph("graph.pb", False, HBMConfig(64, 32, 2, 2, 1, 14), SimConfig(channel_depth=2), None)
    assert passed
    expected = np.load("qwen_inner_expected.npy")
    actual = np.load("qwen_inner_output.npy").reshape(expected.shape)
    np.testing.assert_allclose(actual, expected, atol=2e-5, rtol=2e-4)


@pytest.mark.parametrize("factor", [0, 3])
def test_inner_layer_rejects_unsupported_moe_tensor_parallel(monkeypatch, factor):
    from programs._qwen_inner_common import build_inner_layer
    monkeypatch.setenv("ELASTICY_MOE_TP", str(factor))
    with pytest.raises(ValueError, match="tensor.parallel"):
        build_inner_layer(is_tiny=True, online_softmax=True)


@pytest.mark.parametrize("large_scores", [False, True, "negative"])
def test_complete_inner_layer_sixteen_attention_contexts(tmp_path, monkeypatch, large_scores):
    monkeypatch.setenv("ELASTICY_FLASH_DECODE_CHUNKS", "16")
    monkeypatch.setenv("ELASTICY_FLASH_DECODE_MAXSHIFT_MERGE", "1")
    monkeypatch.setenv("ELASTICY_FLASH_DECODE_BUFFER_FINALS", "1")
    test_complete_inner_layer_matches_eager_oracle(
        tmp_path, monkeypatch, online_softmax=True,
        large_scores=large_scores, tensor_parallel=2,
    )


@pytest.mark.parametrize("maxshift", ["0", "1"])
def test_complete_inner_layer_sixteen_contexts_multiple_steps(tmp_path, monkeypatch, maxshift):
    import numpy as np
    import step_perf
    from programs._qwen_inner_common import build_inner_layer
    from sim import serialize, HBMConfig, SimConfig
    monkeypatch.chdir(tmp_path)
    for key, value in {
        'ELASTICY_BATCH': '1', 'ELASTICY_UNIFORM_TOKENS': '518',
        'ELASTICY_MOE_TP': '2', 'ELASTICY_FLASH_DECODE_CHUNKS': '16',
        'ELASTICY_FLASH_DECODE_MAXSHIFT_MERGE': maxshift,
        'ELASTICY_FLASH_DECODE_BUFFER_FINALS': maxshift,
        'ELASTICY_FLASH_DECODE_SIMPLE_MERGE': '0',
    }.items():
        monkeypatch.setenv(key, value)
    graph = build_inner_layer(seed=7, online_softmax=True, is_tiny=True)
    serialize(graph, 'graph.pb', True)
    passed, *_ = step_perf.run_graph('graph.pb', False,
        HBMConfig(64, 32, 2, 2, 1, 14), SimConfig(channel_depth=2), None)
    assert passed
    expected = np.load('qwen_inner_expected.npy')
    actual = np.load('qwen_inner_output.npy').reshape(expected.shape)
    np.testing.assert_allclose(actual, expected, atol=2e-5, rtol=2e-4)


def test_qwen_rejects_unweighted_diagnostic(monkeypatch):
    from programs._qwen_inner_common import build_inner_layer
    monkeypatch.setenv('ELASTICY_FLASH_DECODE_CHUNKS', '16')
    monkeypatch.setenv('ELASTICY_FLASH_DECODE_SIMPLE_MERGE', '1')
    with pytest.raises(ValueError, match='unweighted'):
        build_inner_layer(is_tiny=True, online_softmax=True)
