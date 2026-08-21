"""
Two chained serial GEMMs in two execution phases.

Layout:
    [Phase 1: lin1]   input @ weight1 → act
                      Bufferize(rank=full)         <-- hard barrier
    [Phase 2: lin2]   Streamify → @ weight2 → out → OffChipStore

Both GEMMs are parallelized 4-way (load + matmul). The explicit
``Bufferize`` at the phase boundary forces a *full* barrier: it cannot
emit its single output buffer until every tile produced by phase 1 has
arrived, so phase 2 (the ``Streamify`` and downstream consumers) cannot
fire any work until phase 1 has completed end-to-end. Without this
explicit Bufferize the two phases would otherwise be free to overlap in
the dfsim trace because the unified dataflow graph permits pipelined
execution.

The Bufferize is tagged ``group_id=PHASE_LIN1`` (it is part of phase 1's
fabric configuration that accumulates the activation); the Streamify is
tagged ``group_id=PHASE_LIN2`` (it lives in phase 2's fabric and drains
the buffer for the second matmul).

The `Linear` helper in `step_py.kernels.linear` does not accept a
`group_id` kwarg, so we tag every node it creates by diffing the graph
node-set before/after each call.
"""

import numpy as np
import torch
from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.ops import Bufferize, OffChipStore, Streamify

OUTPUT_STEM = "tiny_phased_double_linear"

DEFAULT_SEED = 42

PHASE_LIN1 = 1
PHASE_LIN2 = 2

PHASE_NAMES: dict[int, str] = {
    PHASE_LIN1: "lin1",
    PHASE_LIN2: "lin2",
}


def _stamp_phase(graph: MultiDiGraph, snapshot: set, phase: int) -> None:
    """Tag every graph node added since *snapshot* with *phase*."""
    for node in graph.nodes():
        if node not in snapshot:
            node.group_id = phase


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    torch.manual_seed(seed)
    np.random.seed(seed)

    # Square chained GEMMs: [m,k] @ [n1,k]^T -> [m,n1] @ [n2,n1]^T -> [m,n2]
    m, k, n1, n2 = 2048, 2048, 2048, 2048
    tile = 512  # 2048/512 = 4 tiles per matrix dimension
    par = 4

    inp = torch.randn(m, k)
    weight1 = torch.randn(n1, k).contiguous()
    weight2 = torch.randn(n2, n1).contiguous()

    step_graph: MultiDiGraph = MultiDiGraph()

    # ---- Phase 1: input @ weight1 ----
    snap = set(step_graph.nodes())
    act = Linear(
        step_graph=step_graph,
        input=inp,
        weight=weight1,
        tile_config=LinearTileConfig(m=tile, k=tile, n=tile),
        comp_bw=1024,
        write_back_mu=True,
        par_dispatch=par,
        load_parallel_factor=par,
        matmul_parallel_factor=par,
    )
    # Hard barrier: fold the trailing (m_tiles, n_tiles) grid of
    # output tiles into a single Buffer. The Bufferize cannot emit its
    # one-and-only output until every tile of `act` has arrived, so
    # downstream phase-2 nodes are stalled until phase 1 finishes.
    act_stream_shape = act.stream.shape  # e.g. (1, m_tiles, n_tiles)
    barrier_rank = len(act_stream_shape) - 1  # buffer all but the batch axis
    act_buff = Bufferize(
        step_graph,
        act,
        rank=barrier_rank,
        group_id=PHASE_LIN1,
    )
    _stamp_phase(step_graph, snap, PHASE_LIN1)

    # ---- Phase 2: act @ weight2 ----
    snap = set(step_graph.nodes())
    # Drain the barrier buffer back into a tile stream for the second
    # matmul. The Streamify lives in phase 2's fabric configuration.
    act_stream = Streamify(
        step_graph,
        act_buff,
        repeat_factor=[],
        rank=barrier_rank,
        group_id=PHASE_LIN2,
    )
    out = Linear(
        step_graph=step_graph,
        input=act_stream,
        weight=weight2,
        tile_config=LinearTileConfig(m=tile, k=tile, n=tile),
        comp_bw=1024,
        write_back_mu=True,
        par_dispatch=par,
        load_parallel_factor=par,
        matmul_parallel_factor=par,
    )
    OffChipStore(
        graph=step_graph,
        input=out,
        par_dispatch=par,
        parallel_factor=par,
        store_file_name="output",
        group_id=PHASE_LIN2,
    )
    _stamp_phase(step_graph, snap, PHASE_LIN2)

    return infer_broadcast(step_graph)
