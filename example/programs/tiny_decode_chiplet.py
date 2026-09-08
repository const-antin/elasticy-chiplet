"""Default decode attention with explicit sequence/K/V degree-two ownership.

Four logical owners each pair their QK and PV GEMVs. Physical chip locations are
selected by the compiler's placer. The initial graph uses one execution context;
it is deliberately suitable for measuring the smallest topology's resource fit.
"""
import dataclasses

import torch
from networkx import MultiDiGraph

from end_to_end.attention.kv_cache_tp import infer_broadcast_with_ownership
from end_to_end.attention.sequence_tp import build_static_sequence_tp
from end_to_end.model_configs import SmallerQwen1_5b
from step_py.ops import LinearOffChipLoad, OffChipStore, PromoteOuter

OUTPUT_STEM = 'tiny_decode_chiplet'
DEFAULT_SEED = 42


def make_inputs(seed=DEFAULT_SEED):
    generator = torch.Generator().manual_seed(seed)
    return [torch.randn(rows, 32, generator=generator) * 0.1
            for rows in (1, 1, 1, 32, 32)]


def reference(seed=DEFAULT_SEED):
    q, k, v, k_cache, v_cache = make_inputs(seed)
    k_cache[-1], v_cache[-1] = k[0], v[0]
    return torch.softmax(q @ k_cache.T, dim=-1) @ v_cache


def build_graph(seed=DEFAULT_SEED, chiplet_domain=0):
    q, k, v, k_cache, v_cache = make_inputs(seed)
    graph = MultiDiGraph()
    config = dataclasses.replace(SmallerQwen1_5b(), num_heads=1,
                                 num_kv_heads=1, query_per_kvhead=1,
                                 head_dim=32, hidden_dim=32, dim=32)
    def load(tensor):
        return LinearOffChipLoad(tensor, stride=(1, 1), out_shape_tiled=(1, 1),
                                 tile_row=1, tile_col=32, par_dispatch=1)
    output = build_static_sequence_tp(
        graph, config, load(q), load(k), load(v), k_cache, v_cache,
        idx=torch.tensor([0], dtype=torch.uint64),
        seq_len=torch.tensor([2], dtype=torch.uint64),
        offset=torch.tensor([15], dtype=torch.uint64),
        metadata_fifo_depth=1, cache_write_back_fifo_depth=1,
        cache_row_offset_tiled=2, tile_N=16,
        compute_bw={name: 256 for name in (
            'matmul', 'exp', 'multv', 'tile_wise_rowsum',
            'intra_tile_rowsum', 'softmax_div')},
        sequence_tp_degree=2, k_cache_tp_degree=2, v_cache_tp_degree=2,
        chiplet_domain=chiplet_domain)
    formatted = PromoteOuter(graph, output)
    store = OffChipStore(graph, formatted, par_dispatch=1, store_file_name='output')
    if chiplet_domain is not None:
        formatted.on_chiplet(domain=chiplet_domain, shard=0)
        store.on_chiplet(domain=chiplet_domain, shard=0)
    return infer_broadcast_with_ownership(graph)
