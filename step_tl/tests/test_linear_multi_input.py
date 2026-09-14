import torch
import pytest
from networkx import MultiDiGraph

from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import BinaryMapAccum, LinearOffChipLoad, get_stream


def _load_input(value: torch.Tensor) -> LinearOffChipLoad:
    return LinearOffChipLoad(
        underlying=value,
        stride=(1, 1),
        out_shape_tiled=(1, 1),
        tile_row=value.shape[-2],
        tile_col=value.shape[-1],
        par_dispatch=1,
    )


def test_linear_accepts_input_list_and_shares_one_weight_load():
    """A list of activation streams must not duplicate the model-weight read."""
    graph = MultiDiGraph()
    inputs = [_load_input(torch.randn(4, 6)) for _ in range(2)]
    weight = torch.randn(6, 8)

    results = Linear(
        step_graph=graph,
        input=inputs,
        weight=weight,
        tile_config=LinearTileConfig(m=4, k=6, n=2),
        comp_bw=64,
        write_back_mu=False,
        par_dispatch=1,
        weight_transposed=False,
    )

    assert isinstance(results, list)
    assert len(results) == len(inputs)
    assert all(isinstance(result, BinaryMapAccum) for result in results)
    assert [get_stream(result).shape for result in results] == [(1, 1, 4)] * 2

    weight_loads = [
        node
        for node in graph
        if isinstance(node, LinearOffChipLoad) and node.underlying is weight
    ]
    assert len(weight_loads) == 1
    assert all(result.in2 is weight_loads[0] for result in results)


def test_linear_single_input_still_returns_one_result():
    graph = MultiDiGraph()

    result = Linear(
        step_graph=graph,
        input=_load_input(torch.randn(4, 6)),
        weight=torch.randn(6, 8),
        tile_config=LinearTileConfig(m=4, k=6, n=2),
        comp_bw=64,
        write_back_mu=False,
        par_dispatch=1,
        weight_transposed=False,
    )

    assert isinstance(result, BinaryMapAccum)


def test_linear_rejects_empty_input_list():
    with pytest.raises(ValueError, match="must not be empty"):
        Linear(
            step_graph=MultiDiGraph(),
            input=[],
            weight=torch.randn(6, 8),
            tile_config=LinearTileConfig(m=4, k=6, n=2),
            comp_bw=64,
            write_back_mu=False,
            par_dispatch=1,
            weight_transposed=False,
        )


def test_linear_rejects_input_list_with_different_tile_shapes():
    inputs = [
        _load_input(torch.randn(4, 6)),
        _load_input(torch.randn(2, 6)),
    ]

    with pytest.raises(ValueError, match="identical tiled stream shapes"):
        Linear(
            step_graph=MultiDiGraph(),
            input=inputs,
            weight=torch.randn(6, 8),
            tile_config=LinearTileConfig(m=4, k=6, n=2),
            comp_bw=64,
            write_back_mu=False,
            par_dispatch=1,
            weight_transposed=False,
        )
