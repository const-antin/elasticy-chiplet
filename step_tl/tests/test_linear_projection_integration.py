import torch
from networkx import MultiDiGraph

from end_to_end.attention.qkv_gen import projection
from end_to_end.conversion.o_proj import reshape_o_proj
from end_to_end.model_configs import SmallerQwen1_5b
from step_py.ops import (
    BinaryMap,
    BinaryMapAccum,
    Flatten,
    LinearOffChipLoad,
    StaticReassemble,
    get_stream,
)


def _sim_config():
    return {
        "par_dispatch": 1,
        "mock_bf16": True,
        "compute_bw": {"matmul": 64, "retile": 64},
    }


def test_qkv_projection_linear_path_preserves_stream_contract_and_shares_weight():
    """Catches Linear changing QKV shape or loading W once per batch shard."""
    graph = MultiDiGraph()
    inputs = []
    for _ in range(2):
        raw_input = LinearOffChipLoad(
            underlying=torch.randn(4, 6),
            stride=(1, 1),
            out_shape_tiled=(1, 1),
            tile_row=4,
            tile_col=6,
            par_dispatch=1,
        )
        inputs.append(Flatten(graph, raw_input, 0, 1))
    weight = torch.randn(6, 8)

    outputs = projection(
        graph,
        inputs,
        weight,
        tile_n=2,
        model_config=None,
        sim_config=_sim_config(),
        use_linear=True,
    )

    assert [get_stream(output).shape for output in outputs] == [(1, 1, 4)] * 2
    assert [get_stream(output).stream_dtype.shape for output in outputs] == [
        (4, 2),
        (4, 2),
    ]
    assert all(isinstance(output, BinaryMapAccum) for output in outputs)
    weight_loads = [
        node
        for node in graph
        if isinstance(node, LinearOffChipLoad)
        and tuple(node.underlying.shape) == tuple(weight.T.shape)
    ]
    assert len(weight_loads) == 1
    assert weight_loads[0].n_byte == 2
    # The shared weight fan-out must already be in hwsim's [N, K] layout.
    # Otherwise push_transpose cannot independently push the same transpose
    # through every output of the inferred weight Broadcast.
    torch.testing.assert_close(weight_loads[0].underlying, weight.T)
    assert all(output.fn.weight_transposed for output in outputs)
    assert all(output.in2 is weight_loads[0] for output in outputs)


def test_qkv_projection_default_keeps_the_original_matmul_path():
    """Catches the TP opt-in silently changing non-TP projection graphs."""
    graph = MultiDiGraph()
    raw_input = LinearOffChipLoad(
        underlying=torch.randn(4, 6),
        stride=(1, 1),
        out_shape_tiled=(1, 1),
        tile_row=4,
        tile_col=6,
        par_dispatch=1,
    )

    outputs = projection(
        graph,
        [Flatten(graph, raw_input, 0, 1)],
        torch.randn(6, 8),
        tile_n=2,
        model_config=None,
        sim_config=_sim_config(),
    )

    assert len(outputs) == 1
    assert isinstance(outputs[0], BinaryMap)
    assert get_stream(outputs[0]).shape == (1, 1, 4)


def test_o_projection_linear_path_preserves_residual_input_contract():
    """Catches Linear exposing O's N tiles instead of restoring full HID tiles."""
    graph = MultiDiGraph()
    model_config = SmallerQwen1_5b()
    raw_attention = LinearOffChipLoad(
        underlying=torch.randn(4, 128),
        stride=(1, 1),
        out_shape_tiled=(4, 8),
        tile_row=1,
        tile_col=16,
        par_dispatch=1,
    )
    attention = Flatten(graph, raw_attention, 1, 2)

    output = reshape_o_proj(
        graph,
        attention,
        model_config,
        _sim_config(),
        hidden_dim_tile=64,
        tile_b=2,
        par_factor=2,
        use_linear=True,
    )

    assert get_stream(output).shape == (2,)
    assert get_stream(output).stream_dtype.shape == (2, 128)
    matmuls = [node for node in graph if isinstance(node, BinaryMapAccum)]
    assert len(matmuls) == 1
    assert matmuls[0].in2.n_byte == 2


def test_tp_graph_builds_two_input_shards_without_duplicate_qkv_weights(
    monkeypatch,
):
    """Catches par_factor=2 failing or reloading QKV weights per input shard."""
    from end_to_end import dynamic_combined_elasticy_tp as tp_module

    monkeypatch.setenv("ELASTICY_BATCH", "32")
    monkeypatch.setenv("ELASTICY_UNIFORM_TOKENS", "16")
    monkeypatch.setattr(tp_module, "save_graph_format", lambda *args, **kwargs: None)

    graph, _ = tp_module.run_dynamic_layer(
        model_name="qwen1_5b",
        is_small=True,
        online_softmax=True,
        tile_seq_len=16,
    )

    input_loads = [
        node
        for node in graph
        if isinstance(node, LinearOffChipLoad)
        and node.group_id == tp_module.INPUT_LAYERNORM
    ]
    qkv_weight_loads = [
        node
        for node in graph
        if isinstance(node, LinearOffChipLoad) and node.group_id == tp_module.QKV_PROJ
    ]
    qkv_matmuls = [
        node
        for node in graph
        if isinstance(node, BinaryMapAccum) and node.group_id == tp_module.QKV_PROJ
    ]

    assert len(input_loads) == 2
    assert len(qkv_weight_loads) == 3
    assert len(qkv_matmuls) == 6

    qkv_reassembles = [
        node
        for node in graph
        if isinstance(node, StaticReassemble)
        and node.group_id == tp_module.QKV_GEN_ATTENTION
    ]
    assert len(qkv_reassembles) == 3
    assert all(node.switch_cycles == [1] * len(input_loads) for node in qkv_reassembles)
