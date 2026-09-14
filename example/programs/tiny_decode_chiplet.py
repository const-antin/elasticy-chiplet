"""Default decode attention with explicit sequence/K/V degree-two ownership.

Four logical owners each pair their QK and PV GEMVs. Physical chip locations are
selected by the compiler's placer. The verified frontend places Q and final
reassembly at owner zero, live K/V beside final-lane writeback, and normalization
at its column owner; output storage remains unassigned.
Execution contexts follow the dynamic layer's input, attention, merge and output
stages. They are independent of shard ownership and feed phased PnR.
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

# Match end_to_end/dynamic_combined_elasticy_tp.py without importing the full
# model driver. Cache loading and attention deliberately share context 8 there;
# separate parameter names do not imply independently executable phases.
QKV_GEN_ATTENTION = 7
BUILD_STATIC_LOAD = 8
BUILD_STATIC_KCACHE = 8
BUILD_STATIC_VCACHE = 8
BUILD_STATIC_ATTN = 8
FLASH_DECODE_MERGE = 12
RESHAPE_O_PROJ = 9


def make_inputs(seed=DEFAULT_SEED, *, batch=1, sequence_length=32, head_dim=32):
    if batch < 1 or sequence_length < 32 or sequence_length % 32 or head_dim % 32 or head_dim < 32:
        raise ValueError('positive batch and sequence/head dimensions divisible by 32 required')
    generator = torch.Generator().manual_seed(seed)
    return [torch.randn(rows, head_dim, generator=generator) * 0.1
            for rows in (batch, batch, batch, batch * sequence_length, batch * sequence_length)]


def reference(seed=DEFAULT_SEED, *, batch=1, sequence_length=32, head_dim=32):
    q, k, v, k_cache, v_cache = make_inputs(seed, batch=batch,
                                         sequence_length=sequence_length, head_dim=head_dim)
    k_cache = k_cache.reshape(batch, sequence_length, head_dim)
    v_cache = v_cache.reshape(batch, sequence_length, head_dim)
    k_cache[:, -1], v_cache[:, -1] = k, v
    scores = torch.einsum('bd,bsd->bs', q, k_cache)
    return torch.einsum('bs,bsd->bd', torch.softmax(scores, dim=-1), v_cache)


def build_graph(seed=DEFAULT_SEED, chiplet_domain=0, *, batch=1, sequence_length=32, head_dim=32):
    q, k, v, k_cache, v_cache = make_inputs(seed, batch=batch,
                                         sequence_length=sequence_length, head_dim=head_dim)
    graph = MultiDiGraph()
    config = dataclasses.replace(SmallerQwen1_5b(), num_heads=1,
                                 num_kv_heads=1, query_per_kvhead=1,
                                 head_dim=head_dim, hidden_dim=head_dim, dim=head_dim)
    def load(tensor):
        return LinearOffChipLoad(tensor, stride=(1, 1), out_shape_tiled=(batch, 1),
                                 tile_row=1, tile_col=head_dim, par_dispatch=1,
                                 group_id=QKV_GEN_ATTENTION)
    output = build_static_sequence_tp(
        graph, config, load(q), load(k), load(v), k_cache, v_cache,
        idx=torch.arange(batch, dtype=torch.int64).to(torch.uint64),
        seq_len=torch.full((batch,), sequence_length // 16, dtype=torch.uint64),
        offset=torch.full((batch,), 15, dtype=torch.uint64),
        metadata_fifo_depth=1, cache_write_back_fifo_depth=1,
        cache_row_offset_tiled=sequence_length // 16, tile_N=16,
        compute_bw={name: 256 for name in (
            'matmul', 'exp', 'multv', 'tile_wise_rowsum',
            'intra_tile_rowsum', 'softmax_div')},
        sequence_tp_degree=2, k_cache_tp_degree=2, v_cache_tp_degree=2,
        group_id_load=BUILD_STATIC_LOAD,
        group_id_kcache=BUILD_STATIC_KCACHE,
        group_id_vcache=BUILD_STATIC_VCACHE,
        group_id_attn=BUILD_STATIC_ATTN,
        group_id_merge=FLASH_DECODE_MERGE,
        chiplet_domain=chiplet_domain)
    formatted = PromoteOuter(graph, output, group_id=RESHAPE_O_PROJ)
    OffChipStore(graph, formatted, par_dispatch=1, store_file_name='output',
                 group_id=RESHAPE_O_PROJ)
    return infer_broadcast_with_ownership(graph)
