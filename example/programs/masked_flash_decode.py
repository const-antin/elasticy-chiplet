"""Production FlashDecode attention with ragged, deliberately dirty padding."""
import dataclasses
import os

import torch
from networkx import MultiDiGraph

from end_to_end.attention.padding_mask import decode_padding_bias
from end_to_end.attention.static_parallel import build_static
from end_to_end.model_configs import SmallerQwen1_5b
from rewrite.broadcast import infer_broadcast
from step_py.ops import LinearOffChipLoad, OffChipStore, PromoteOuter

OUTPUT_STEM = "masked_flash_decode"
DEFAULT_SEED = 42


def inputs(seed=DEFAULT_SEED, lengths=(1, 17, 33), heads=2, width=16, capacity=256):
    rng = torch.Generator().manual_seed(seed)
    batch = len(lengths)
    q, k, v = [torch.randn(batch, heads, width, generator=rng) * .2 for _ in range(3)]
    kc, vc = [torch.randn(batch, heads, capacity, width, generator=rng) * .2 for _ in range(2)]
    for row, length in enumerate(lengths):
        # A missing mask must fail even if the default cache allocator zeros RAM.
        kc[row, :, length:] = 10
        vc[row, :, length:] = 100
    return q, k, v, kc, vc


def reference(seed=DEFAULT_SEED, lengths=(1, 17, 33), heads=2, width=16, capacity=256):
    q, k, v, kc, vc = inputs(seed, lengths, heads, width, capacity)
    outputs = []
    for row, length in enumerate(lengths):
        kc[row, :, length - 1] = k[row]
        vc[row, :, length - 1] = v[row]
        score = torch.einsum("hd,hnd->hn", q[row].double(), kc[row, :, :length].double())
        outputs.append(torch.einsum("hn,hnd->hd", score.softmax(-1), vc[row, :, :length].double()))
    return torch.stack(outputs).float()


def build_graph(seed=DEFAULT_SEED, *, lengths=(1, 17, 33), heads=2, masked=True,
                tile_n=16, width=16, capacity=256):
    chunks = int(os.environ.get("ELASTICY_FLASH_DECODE_CHUNKS", "1"))
    q, k, v, kc, vc = inputs(seed, lengths, heads, width, capacity)
    batch = len(lengths)
    config = dataclasses.replace(SmallerQwen1_5b(), num_heads=heads,
                                 num_kv_heads=heads, query_per_kvhead=1,
                                 head_dim=width, hidden_dim=heads * width, dim=heads * width)
    graph = MultiDiGraph()
    def load(tensor):
        return LinearOffChipLoad(tensor.reshape(-1, width), (heads, 1), (batch, heads),
                                 1, width, 1, group_id=0)
    counts = torch.tensor(lengths, dtype=torch.int64)
    tiles = ((counts + tile_n - 1) // tile_n + chunks - 1) // chunks * chunks
    if bool((tiles > capacity // tile_n).any()):
        raise ValueError("chunk padding exceeds fixture cache capacity")
    output = build_static(
        graph, config, load(q), load(k), load(v), kc.reshape(-1, width), vc.reshape(-1, width),
        idx=torch.arange(batch).to(torch.uint64), seq_len=tiles.to(torch.uint64),
        offset=((counts - 1) % tile_n).to(torch.uint64),
        metadata_fifo_depth=2, cache_write_back_fifo_depth=2,
        cache_row_offset_tiled=capacity // tile_n, tile_N=tile_n,
        compute_bw={name: 256 for name in ("matmul", "exp", "multv", "tile_wise_rowsum",
                                          "intra_tile_rowsum", "softmax_div")},
        group_id_load=8, group_id_kcache=8, group_id_vcache=8, group_id_attn=8,
        group_id_merge=8, online_softmax=True, chunk_factor=chunks,
        chunk_ctr=(tiles // chunks).to(torch.uint64) if chunks > 1 else None,
        score_bias=decode_padding_bias(counts, capacity_tiles=capacity // tile_n,
                                      tile_n=tile_n, num_kv_heads=heads) if masked else None,
        head_separated_cache=True,
        cache_seq_len=((counts + tile_n - 1) // tile_n).to(torch.uint64) if chunks > 1 else None)
    OffChipStore(graph, PromoteOuter(graph, output, group_id=8), 1,
                 store_file_name="output", group_id=8)
    return infer_broadcast(graph)
