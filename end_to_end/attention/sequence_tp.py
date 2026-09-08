"""Python-level sequence-block parallelism for the default decode attention path.

Each sequence lane reads independently column-sharded K/V tiles.
Only (sum(exp(QK) V), sum(exp(QK))) cross the lane boundary, after both GEMVs.
This deliberately retains the baseline's unstabilized exponential and padding
semantics; it is not the online-softmax/FlashAttention variant.
"""

from contextlib import contextmanager

import torch

from step_py.datatype import Float32, Tile
from step_py.functions import accum_fn, init_fn, map_accum_fn, map_fn
from step_py.ops import (
    Accum, BinaryMap, BinaryMapAccum, Broadcast, FlatPartition, FlatReassemble,
    Flatten, LinearOffChipLoad, RandomOffChipLoad, RandomOffChipStore, RepeatRef, RepeatStatic,
    UnaryMap, get_stream,
)
from step_py.utility_ops import CacheReadAddrGen, FilterLastTile, MetadataGen
from end_to_end.attention.kv_cache_tp import (
    balanced_add, reassemble_column_outputs, shard_cache_tensor,
    shard_stream_columns, validate_cache_tp_degree,
)


@contextmanager
def _chiplet_scope(graph, domain, shard):
    """Assign ownership at construction time, including metadata/format adapters.

    Nested scopes own their operators first. This does not infer ownership from
    execution groups, shapes or IDs, and never retags an existing graph operator.
    """
    if domain is None:
        yield
        return
    before = set(graph)
    yield
    for node in graph:
        if node not in before and node.chiplet_placement is None:
            node.on_chiplet(domain=domain, shard=shard)


def plan_sequence_blocks(seq_len: torch.Tensor, degree: int) -> tuple[torch.Tensor, torch.Tensor]:
    """Return [request, lane] starts/counts in logical KV tiles, not tokens.

    Floor boundaries balance counts to within one tile. For positive request
    lengths the final lane always owns the last tile, including L < degree.
    Empty lanes are explicit; their execution placeholder is NOT a real block.
    """
    if isinstance(degree, bool) or not isinstance(degree, int) or degree < 1:
        raise ValueError('sequence_tp_degree must be a positive integer')
    if seq_len.ndim != 1 or seq_len.dtype not in (torch.int32, torch.int64, torch.uint64):
        raise ValueError('sequence lengths must be a one-dimensional integer tensor')
    lengths = seq_len.to(torch.int64)
    if lengths.numel() == 0 or bool((lengths < 1).any()):
        raise ValueError('each request must include at least its newest KV tile')
    # Quotient/remainder form avoids multiplying a potentially large length.
    lanes = torch.arange(degree + 1, device=lengths.device)
    boundaries = (lengths[:, None] // degree) * lanes + (
        (lengths[:, None] % degree) * lanes // degree
    )
    return boundaries[:, :-1], boundaries[:, 1:] - boundaries[:, :-1]


def _metadata(graph, values, group):
    return Flatten(graph, MetadataGen(values.to(torch.uint64), group_id=group),
                   min_rank=values.ndim - 1, max_rank=values.ndim, group_id=group)


def _append_tail(graph, cache, live, lengths, offsets, bases, request_lengths, underlying,
                 heads, tile_n, width, transposed, fifo_depth, dispatch, mock_bf16, group):
    """Update just the final tile on the last sequence lane, then write it once."""
    control = FilterLastTile(graph=graph, input=lengths, group_id=group)
    control.stream.shape = get_stream(cache).shape
    parts = FlatPartition(graph=graph, input=cache, control=control,
                          partition_rank=0, switch_cycles=[1, 1],
                          write_back_mu=False, num_consumers=2, group_id=group)
    repeated_offsets = RepeatStatic(graph, offsets, repeat_factor=heads, group_id=group)
    positioned = BinaryMap(
        graph=graph, in1=(parts, 0),
        in2=Flatten(graph, repeated_offsets, min_rank=0, max_rank=1, group_id=group),
        fn=map_fn.SetOffset(), write_back_mu=False, compute_bw=0, group_id=group)
    appended = BinaryMap(
        graph=graph, in1=positioned,
        in2=Flatten(graph, live, min_rank=0, max_rank=1, group_id=group),
        fn=map_fn.ColWiseAppend() if transposed else map_fn.RowWiseAppend(),
        write_back_mu=False, compute_bw=0, group_id=group)
    taps = Broadcast(graph=graph, input=appended, num_consumers=2, group_id=group)
    joined = FlatReassemble(graph=graph, inputs=[(taps, 0), (parts, 1)], control=control,
                           reassemble_rank=0, switch_cycles=[1, 1],
                           write_back_mu=False, group_id=group)
    joined.stream.shape = joined.stream.shape[:-1] + (1,)
    formatted = Flatten(graph, joined, min_rank=0, max_rank=1, group_id=group)
    # bases already contain idx * row_offset + block_start. A row_offset of
    # one uses absolute tile addresses. CacheWriteAddrGen adds its second
    # operand verbatim, so convert the tile COUNT to the final tile OFFSET.
    final_offset = UnaryMap(graph=graph, input=request_lengths, fn=map_fn.SubImmediate(1),
                            write_back_mu=False, compute_bw=8, group_id=group)
    waddr = BinaryMap(graph=graph, in1=bases, in2=final_offset,
                      fn=map_fn.CacheWriteAddrGen(row_offset=1),
                      write_back_mu=False, compute_bw=0, group_id=group)
    # Keep the CacheWriteAddrGen -> RepeatStatic -> Store pattern intact:
    # hwsim contracts this into one KV-write node.
    # Bases already enumerate heads. Repeat ONE to retain the compiler's
    # supported KV-write pattern without writing each head multiple times.
    waddr = RepeatStatic(graph, waddr, repeat_factor=1, group_id=group)
    RandomOffChipStore(graph=graph, underlying=underlying, waddr=waddr, wdata=(taps, 1),
                       tile_row=tile_n, tile_col=width, base_addr_byte=0,
                       buffer_depth=fifo_depth, par_dispatch=dispatch, mock_bf16=mock_bf16,
                       has_done_stream=False, transposed=transposed, group_id=group)
    return formatted


def build_static_sequence_tp(
    step_graph, model_config, query, key, value, k_cache, v_cache, idx, seq_len, offset,
    metadata_fifo_depth, cache_write_back_fifo_depth, cache_row_offset_tiled, tile_N,
    compute_bw, mock_bf16=False, par_dispatch=1, channel_dict=None,
    group_id_load=0, group_id_kcache=0, group_id_vcache=0, group_id_attn=0,
    online_softmax=False, chunk_factor=1, chunk_ctr=None, group_id_merge=None,
    group_id_mask=0, valid_tokens=None, n_invalid=None,
    k_cache_tp_degree=1, v_cache_tp_degree=1, sequence_tp_degree=2, chiplet_domain=None,
):
    """Static-request entry point with the same input/output contract as build_static.

    Input cache matrices flatten [request, token_capacity, kv_head, head_dim].
    They are packed once to [request, kv_head, token_capacity, head_dim], making
    each sequence tile contiguous and giving every head its own read/write base.
    Cache writeback sidecars use this packed layout, one per column shard.
    K partial scores are summed before exp. Sequence numerators are summed
    independently per V shard, normalized with one global denominator, then
    reassembled. No full-width cache or intermediate PV reassembly is needed.

    Metadata is supplied per invocation, as in the existing dynamic example;
    addresses and ragged burst lengths still drive real runtime cache readers.
    Empty lanes read one reserved zero tile and mask their probabilities to
    zero, preserving one accumulator result per request/head. The reserved
    tile is never written and does not count towards a request's sequence.

    Optional chiplet_domain assigns lane/column pairs to logical owners, with
    shard = lane * max(K degree, V degree) + column. Shared Q and final reassembly
    use owner zero; live K/V use the last lane's column zero, beside writeback.
    Group IDs retain their execution-context meaning.
    None leaves the original untagged construction unchanged.
    """
    if (online_softmax or chunk_factor != 1 or chunk_ctr is not None
            or valid_tokens is not None or n_invalid is not None):
        raise NotImplementedError('sequence TP supports only the default, unmasked path')
    starts, counts = plan_sequence_blocks(seq_len, sequence_tp_degree)
    batch = len(seq_len)
    width = model_config.head_dim
    heads = model_config.num_kv_heads
    k_width = validate_cache_tp_degree(width, k_cache_tp_degree, 'k_cache_tp_degree')
    v_width = validate_cache_tp_degree(width, v_cache_tp_degree, 'v_cache_tp_degree')
    if width % 16 or tile_N % 16 or tile_N < 16:
        raise ValueError('sequence TP requires head and sequence tiles divisible by 16')
    if idx.shape != seq_len.shape or offset.shape != seq_len.shape:
        raise ValueError('idx, seq_len and offset must have matching request shapes')
    indices, offsets = idx.to(torch.int64), offset.to(torch.int64)
    if bool((indices < 0).any()) or bool(((offsets < 0) | (offsets >= tile_N)).any()):
        raise ValueError('invalid cache index or within-tile offset')
    if cache_row_offset_tiled < 1 or bool((seq_len.to(torch.int64) > cache_row_offset_tiled).any()):
        raise ValueError('sequence length exceeds the request cache stride')
    for cache in (k_cache, v_cache):
        if cache.ndim != 2 or cache.shape[1] != width or cache.shape[0] % tile_N:
            raise ValueError('cache must be a full-head matrix of whole sequence tiles')
        rows_per_request = cache_row_offset_tiled * tile_N * heads
        if cache.shape[0] % rows_per_request:
            raise ValueError('cache storage must contain whole request/head sequence regions')
        if bool((indices >= cache.shape[0] // rows_per_request).any()):
            raise ValueError('request cache range exceeds underlying storage')
    expected = (1, batch, heads)
    if any(get_stream(x).shape != expected for x in (query, key, value)):
        raise ValueError('Q/K/V streams must retain [1, batch, kv_heads] outer shape')

    def pack(cache):
        return cache.reshape(-1, cache_row_offset_tiled * tile_N, heads, width).permute(
            0, 2, 1, 3).contiguous().reshape(-1, width)

    k_cache, v_cache = pack(k_cache), pack(v_cache)

    # Shared live K/V are produced beside their last-lane append/writeback.
    # This distributes producer IO without introducing per-consumer ownership.
    tail_shard = (sequence_tp_degree - 1) * max(k_cache_tp_degree, v_cache_tp_degree)
    if chiplet_domain is not None:
        for source, shard in ((query, 0), (key, tail_shard), (value, tail_shard)):
            (source[0] if isinstance(source, tuple) else source).on_chiplet(
                domain=chiplet_domain, shard=shard)

    with _chiplet_scope(step_graph, chiplet_domain, 0):
        # All lanes share the same Q producer; infer_broadcast makes this explicit.
        q = Flatten(step_graph, query, 1, 2, group_id=group_id_load)
        with _chiplet_scope(step_graph, chiplet_domain, tail_shard):
            k = Flatten(step_graph, key, 1, 2, group_id=group_id_load)
            v = Flatten(step_graph, value, 1, 2, group_id=group_id_load)
        q_shards = shard_stream_columns(step_graph, q, k_cache_tp_degree, group_id_load)
        with _chiplet_scope(step_graph, chiplet_domain, tail_shard):
            k_shards = shard_stream_columns(step_graph, k, k_cache_tp_degree, group_id_load)
            v_shards = shard_stream_columns(step_graph, v, v_cache_tp_degree, group_id_load)
        offsets_stream = _metadata(step_graph, offset, group_id_load)
        partial_outputs = [[] for _ in range(v_cache_tp_degree)]
        partial_denominators = []
        scratch_caches = None
        if bool((counts == 0).any()):
            scratch_caches = [torch.cat((cache, cache.new_zeros((tile_N, width))), dim=0)
                              for cache in (k_cache, v_cache)]
        cache_shards = [shard_cache_tensor(cache, degree) for cache, degree in
                        zip((k_cache, v_cache), (k_cache_tp_degree, v_cache_tp_degree))]
        scratch_shards = None if scratch_caches is None else [
            shard_cache_tensor(cache, degree) for cache, degree in
            zip(scratch_caches, (k_cache_tp_degree, v_cache_tp_degree))]

        for lane in range(sequence_tp_degree):
            with _chiplet_scope(step_graph, chiplet_domain, lane * max(k_cache_tp_degree, v_cache_tp_degree)):
                lane_counts = counts[:, lane]
                empty = lane_counts == 0
                read_counts = lane_counts.clamp_min(1)
                base_values = ((indices[:, None] * heads + torch.arange(heads, device=indices.device))
                               * cache_row_offset_tiled + starts[:, lane, None])
                request_lengths = _metadata(step_graph, read_counts, group_id_load)
                lengths = RepeatStatic(step_graph, request_lengths,
                                       repeat_factor=heads, group_id=group_id_load)
                caches = scratch_shards if bool(empty.any()) else cache_shards
                formatted = []
                correlated_shape = None
                loads = [(cache, live, transposed, group, shard_width)
                         for blocks, lives, transposed, group, shard_width in zip(
                             caches, (k_shards, v_shards), (False, True),
                             (group_id_kcache, group_id_vcache), (k_width, v_width))
                         for cache, live in zip(blocks, lives)]
                for load_index, (cache, live, transposed, group, shard_width) in enumerate(loads):
                    column = load_index if load_index < k_cache_tp_degree else load_index - k_cache_tp_degree
                    with _chiplet_scope(step_graph, chiplet_domain, lane * max(k_cache_tp_degree, v_cache_tp_degree) + column):
                        bases_values = base_values.clone()
                        if bool(empty.any()):
                            bases_values[empty] = cache.shape[0] // tile_N - 1
                        request_bases = _metadata(step_graph, bases_values, group_id_load)
                        bases = request_bases
                        addresses = CacheReadAddrGen(graph=step_graph, idx=bases, seq_len=lengths,
                                                     row_offset=1, group_id=group)
                        if correlated_shape is None:
                            correlated_shape = addresses.stream.shape
                        else:
                            addresses.stream.shape = correlated_shape
                        loaded = RandomOffChipLoad(graph=step_graph, underlying=cache, raddr=addresses,
                                                  tile_row=tile_N, tile_col=shard_width, base_addr_byte=0,
                                                  par_dispatch=par_dispatch, mock_bf16=mock_bf16,
                                                  transposed=transposed, group_id=group)
                        if lane == sequence_tp_degree - 1:
                            loaded = _append_tail(step_graph, loaded, live, lengths, offsets_stream,
                                                  request_bases, lengths, cache, heads, tile_N, shard_width, transposed,
                                                  cache_write_back_fifo_depth, par_dispatch, mock_bf16, group)
                        formatted.append(loaded)
                k_blocks, v_blocks = formatted[:k_cache_tp_degree], formatted[k_cache_tp_degree:]
                partial_scores = []
                for column, (q_shard, k_block) in enumerate(zip(q_shards, k_blocks)):
                    with _chiplet_scope(step_graph, chiplet_domain, lane * max(k_cache_tp_degree, v_cache_tp_degree) + column):
                        partial_scores.append(BinaryMap(graph=step_graph,
                            in1=RepeatRef(step_graph, q_shard, ref=k_block, group_id=group_id_attn),
                            in2=k_block, fn=map_fn.Matmul(weight_transposed=True),
                            write_back_mu=False, compute_bw=compute_bw['matmul'], group_id=group_id_attn))
                scores = balanced_add(step_graph, partial_scores, compute_bw['matmul'], group_id_attn)
                probabilities = UnaryMap(graph=step_graph, input=scores, fn=map_fn.Exp(),
                                         write_back_mu=False, compute_bw=compute_bw['exp'], group_id=group_id_attn)
                if bool(empty.any()):
                    # A float scalar source keeps this compatible with older step-perf
                    # binaries lacking MaskCol. One scalar per request, shared by heads.
                    valid = LinearOffChipLoad((~empty).float().reshape(batch, 1),
                                              stride=(1,), out_shape_tiled=(batch,),
                                              tile_row=1, tile_col=1, par_dispatch=par_dispatch,
                                              group_id=group_id_load)
                    mask = RepeatStatic(step_graph,
                                        Flatten(step_graph, valid, min_rank=0, max_rank=1, group_id=group_id_load),
                                        repeat_factor=heads, group_id=group_id_attn)
                    probabilities = BinaryMap(
                        graph=step_graph, in1=probabilities,
                        in2=RepeatRef(step_graph, mask, ref=probabilities, group_id=group_id_attn),
                        fn=map_fn.Mul(), write_back_mu=False, compute_bw=compute_bw['exp'], group_id=group_id_attn)
                # Broadcast only the skinny probability tile, not the V cache.
                for shard, v_block in enumerate(v_blocks):
                    with _chiplet_scope(step_graph, chiplet_domain, lane * max(k_cache_tp_degree, v_cache_tp_degree) + shard):
                        numerator = BinaryMapAccum(
                            graph=step_graph, in1=probabilities, in2=v_block,
                            fn=map_accum_fn.Matmul(weight_transposed=True),
                            init_fn=init_fn.Zero(shape=(model_config.query_per_kvhead, v_width), dtype=Float32()),
                            rank=1, write_back_mu=False, compute_bw=compute_bw['multv'], group_id=group_id_attn)
                        partial_outputs[shard].append(numerator)
                dtype = get_stream(probabilities).stream_dtype
                denominator_tiles = Accum(
                    graph=step_graph, input=probabilities, output_stream_dtype=dtype,
                    fn=accum_fn.Add(), init_fn=init_fn.Zero(shape=dtype.shape, dtype=dtype.tile_dtype),
                    accum_rank=1, write_back_mu=False, compute_bw=compute_bw['tile_wise_rowsum'], group_id=group_id_attn)
                denominator = UnaryMap(graph=step_graph, input=denominator_tiles, fn=map_fn.RowWiseSum(),
                                       write_back_mu=False, compute_bw=compute_bw['intra_tile_rowsum'], group_id=group_id_attn)
                partial_denominators.append(denominator)

        merge_group = group_id_attn if group_id_merge is None else group_id_merge
        denominator = balanced_add(step_graph, partial_denominators, compute_bw['tile_wise_rowsum'], merge_group)
        normalized = []
        for column, outputs in enumerate(partial_outputs):
            with _chiplet_scope(step_graph, chiplet_domain, column):
                normalized.append(BinaryMap(
                    graph=step_graph,
                    in1=balanced_add(step_graph, outputs, compute_bw['multv'], merge_group),
                    in2=denominator,
                    fn=map_fn.Div(), write_back_mu=True, compute_bw=compute_bw['softmax_div'], group_id=merge_group))
        return reassemble_column_outputs(step_graph, normalized, merge_group)
