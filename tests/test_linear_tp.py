import importlib.util
from pathlib import Path

import pytest
import torch
from networkx import MultiDiGraph

from step_py.functions import map_fn
from step_py.kernels.linear import (
    Linear_TP_Column,
    Linear_TP_Row,
    LinearTileConfig,
)
from step_py.ops import (
    BinaryMap,
    BinaryMapAccum,
    Bufferize,
    Broadcast,
    Flatten,
    LinearOffChipLoad,
    OffChipStore,
    Parallelize,
    Reshape,
    StaticReassemble,
    Streamify,
    get_stream,
)


@pytest.mark.parametrize("linear_tp", [Linear_TP_Row, Linear_TP_Column])
def test_linear_tp_degree_one_uses_plain_linear_graph(linear_tp):
    """Catches TP=1 constructing singleton routing or collective operators."""
    graph = MultiDiGraph()

    result = linear_tp(
        step_graph=graph,
        input=torch.randn(4, 8),
        weight=torch.randn(6, 8),
        tile_config=LinearTileConfig(m=2, n=3, k=2),
        comp_bw=64,
        write_back_mu=True,
        tp_degree=1,
        group_id=7,
    )

    assert isinstance(result, BinaryMapAccum)
    assert len(graph) == 3
    assert len([node for node in graph if isinstance(node, LinearOffChipLoad)]) == 2
    assert not any(
        isinstance(node, (Parallelize, Broadcast, StaticReassemble, BinaryMap))
        for node in graph
    )
    assert all(node.group_id == 7 for node in graph)


def test_column_tp_example_reassembles_one_full_width_output():
    """Catches exposing column shards instead of one full-width tensor."""
    example_path = (
        Path(__file__).parents[2] / "example/programs/tiny_linear_tp_col.py"
    )
    spec = importlib.util.spec_from_file_location("tiny_linear_tp_col", example_path)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)

    try:
        graph = module.build_graph()
    except TypeError as exc:
        pytest.fail(f"column TP example did not build: {exc}")

    reassembles = [node for node in graph if isinstance(node, StaticReassemble)]
    reshapes = [node for node in graph if isinstance(node, Reshape)]
    flattens = [node for node in graph if isinstance(node, Flatten)]
    stores = [node for node in graph if isinstance(node, OffChipStore)]

    assert len(reassembles) == 1
    assert reassembles[0].merge_rank == 1
    assert len(flattens) == 5
    assert all(isinstance(input_node, Flatten) for input_node in reassembles[0].input_list)
    assert all(
        get_stream(input_node).shape == (4, 1)
        for input_node in reassembles[0].input_list
    )
    assert len(reshapes) == 1
    output_flatten = reshapes[0].input
    assert isinstance(output_flatten, Flatten)
    assert output_flatten.input is reassembles[0]
    assert get_stream(output_flatten).shape == (16,)
    assert get_stream(reshapes[0]).shape == (1, 4, 4)
    assert len(stores) == 1
    assert stores[0].input is reshapes[0]
    assert stores[0].store_file_name == "output"
    assert stores[0].parallel_factor == 1
    assert stores[0].get_untiled_shape() == (64, 64)


@pytest.mark.parametrize("weight_transposed", [True, False])
@pytest.mark.parametrize("tp_degree", [2, 4])
def test_linear_tp_shards_k_and_sums_partial_results(weight_transposed, tp_degree):
    """Catches a TP implementation that reuses the full K dimension per branch."""
    m, n, k = 4, 6, 8
    input_tensor = torch.arange(m * k, dtype=torch.float32).reshape(m, k)
    weight_kn = torch.arange(k * n, dtype=torch.float32).reshape(k, n)
    weight = weight_kn.T.contiguous() if weight_transposed else weight_kn
    graph = MultiDiGraph()

    result = Linear_TP_Row(
        step_graph=graph,
        input=input_tensor,
        weight=weight,
        tile_config=LinearTileConfig(m=2, n=3, k=2),
        comp_bw=64,
        write_back_mu=True,
        tp_degree=tp_degree,
        weight_transposed=weight_transposed,
        load_parallel_factor=2,
        matmul_parallel_factor=3,
        group_id=7,
    )

    matmuls = [node for node in graph if isinstance(node, BinaryMapAccum)]
    adders = [node for node in graph if isinstance(node, BinaryMap)]
    loads = [node for node in graph if isinstance(node, LinearOffChipLoad)]
    parallelize = next(node for node in graph if isinstance(node, Parallelize))
    buffers = [node for node in graph if isinstance(node, Bufferize)]
    streamifies = [node for node in graph if isinstance(node, Streamify)]

    assert len(matmuls) == tp_degree
    assert len(adders) == tp_degree - 1
    assert len(buffers) == tp_degree
    assert len(streamifies) == tp_degree
    assert all(buffer.input is matmul for buffer, matmul in zip(buffers, matmuls))
    assert result is adders[-1]
    assert isinstance(result.fn, map_fn.Add)
    assert get_stream(result).shape == (1, 2, 2)

    input_loads = [load for load in loads if load.underlying is input_tensor]
    assert len(input_loads) == 1
    assert all(matmul.in1 == (parallelize, idx) for idx, matmul in enumerate(matmuls))

    input_shards = torch.chunk(input_tensor, tp_degree, dim=-1)
    weight_shards = [matmul.in2.underlying for matmul in matmuls]
    torch.testing.assert_close(
        torch.cat(weight_shards, dim=1 if weight_transposed else 0), weight
    )

    partials = [
        input_shard @ (weight_shard.T if weight_transposed else weight_shard)
        for input_shard, weight_shard in zip(input_shards, weight_shards)
    ]
    torch.testing.assert_close(sum(partials), input_tensor @ weight_kn)

    assert len(loads) == tp_degree + 1
    assert all(load.parallel_factor == 2 for load in loads)
    assert all(matmul.parallel_factor == 3 for matmul in matmuls)
    assert all(matmul.write_back_mu is True for matmul in matmuls)
    assert result.write_back_mu is True
    assert all(node.group_id == 7 for node in graph)


def test_linear_tp_rejects_an_untileable_k_shard():
    """Catches floor division that silently drops K tiles from a TP shard."""
    with pytest.raises(ValueError, match="K shard size"):
        Linear_TP_Row(
            step_graph=MultiDiGraph(),
            input=torch.randn(4, 12),
            weight=torch.randn(6, 12),
            tile_config=LinearTileConfig(m=2, n=3, k=4),
            comp_bw=64,
            write_back_mu=True,
            tp_degree=2,
        )


def test_linear_tp_preserves_batched_input_addressing():
    """Catches a batch dimension being omitted from an input shard's stride."""
    graph = MultiDiGraph()
    input_tensor = torch.randn(2, 4, 8)
    result = Linear_TP_Row(
        step_graph=graph,
        input=input_tensor,
        weight=torch.randn(6, 8),
        tile_config=LinearTileConfig(m=2, n=3, k=2),
        comp_bw=64,
        write_back_mu=True,
        tp_degree=2,
    )

    input_load = next(
        node
        for node in graph
        if isinstance(node, LinearOffChipLoad) and node.underlying is input_tensor
    )
    assert input_load.stride == (2, 8, 4, 0, 1)
    assert get_stream(result).shape == (1, 2, 2, 2)


@pytest.mark.parametrize("weight_transposed", [True, False])
@pytest.mark.parametrize("tp_degree", [2, 4])
def test_linear_tp_column_broadcasts_x_and_reassembles_n_shards(
    weight_transposed, tp_degree
):
    """Catches column TP that reloads x or exposes its internal N shards."""
    m, n, k = 4, 8, 6
    input_tensor = torch.arange(m * k, dtype=torch.float32).reshape(m, k)
    weight_kn = torch.arange(k * n, dtype=torch.float32).reshape(k, n)
    weight = weight_kn.T.contiguous() if weight_transposed else weight_kn
    graph = MultiDiGraph()

    result = Linear_TP_Column(
        step_graph=graph,
        input=input_tensor,
        weight=weight,
        tile_config=LinearTileConfig(m=2, n=2, k=3),
        comp_bw=64,
        write_back_mu=True,
        tp_degree=tp_degree,
        weight_transposed=weight_transposed,
        load_parallel_factor=2,
        matmul_parallel_factor=3,
        group_id=7,
    )

    broadcasts = [node for node in graph if isinstance(node, Broadcast)]
    loads = [node for node in graph if isinstance(node, LinearOffChipLoad)]
    input_loads = [load for load in loads if load.underlying is input_tensor]
    matmuls = [node for node in graph if isinstance(node, BinaryMapAccum)]
    reassembles = [node for node in graph if isinstance(node, StaticReassemble)]
    reshapes = [node for node in graph if isinstance(node, Reshape)]

    assert len(broadcasts) == 1
    assert len(input_loads) == 1
    assert len(matmuls) == tp_degree
    assert all(matmul.in1 == (broadcasts[0], idx) for idx, matmul in enumerate(matmuls))
    assert not any(isinstance(node, BinaryMap) for node in graph)
    assert len(reassembles) == 1
    assert len(reshapes) == 1
    assert result is reshapes[0]

    weight_shards = [matmul.in2.underlying for matmul in matmuls]
    torch.testing.assert_close(
        torch.cat(weight_shards, dim=0 if weight_transposed else 1), weight
    )
    expected_shards = torch.chunk(input_tensor @ weight_kn, tp_degree, dim=-1)
    actual_shards = [
        input_tensor @ (shard.T if weight_transposed else shard)
        for shard in weight_shards
    ]
    for actual, expected in zip(actual_shards, expected_shards):
        torch.testing.assert_close(actual, expected)

    assert len(loads) == tp_degree + 1
    assert all(load.parallel_factor == 2 for load in loads)
    assert all(matmul.parallel_factor == 3 for matmul in matmuls)
    assert get_stream(result).shape == (1, 2, n // 2)
    assert all(node.group_id == 7 for node in graph)


def test_linear_tp_column_restores_batched_outer_dimensions():
    """Catches reassembly that collapses higher-order input dimensions."""
    result = Linear_TP_Column(
        step_graph=MultiDiGraph(),
        input=torch.randn(2, 4, 8),
        weight=torch.randn(6, 8),
        tile_config=LinearTileConfig(m=2, n=3, k=2),
        comp_bw=64,
        write_back_mu=True,
        tp_degree=2,
    )

    assert get_stream(result).shape == (1, 2, 2, 2)
