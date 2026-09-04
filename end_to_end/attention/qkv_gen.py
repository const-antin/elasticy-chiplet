import os
from typing import List, Tuple, Union

import torch
from networkx import MultiDiGraph

from step_py.ops import LinearOffChipLoad as OffChipLoad
from step_py.ops import (
    RepeatStatic,
    Flatten,
    BinaryMap,
    UnaryMap,
    Parallelize,
    StaticReassemble,
    Accum,
    RetileStreamify,
    ReshapePadStream,
    get_stream,
    StepOps,
    PromoteOuter,
    Bufferize,
    Streamify,
)
from step_py.functions import map_fn, map_accum_fn, accum_fn, init_fn
from step_py.datatype import Float32, Tile
from step_py.kernels.linear import Linear, LinearTileConfig
from step_py.utility_ops import ConsumerContext, SelectGen


def projection(
    step_graph: MultiDiGraph,
    flattened_inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    proj_matrix: torch.Tensor,
    tile_n: int,
    model_config,
    sim_config,
    group_id: int = 0,
    use_linear: bool = False,
) -> Union[StepOps, Tuple[StepOps, int]]:
    """
    Assume tiled N
    - input: [1,1]            (tile: [M,K]) (already Flatten(0,1)-ed by the caller,
        since that flatten is identical across every proj_matrix this is called with)
    - weight: [1,1,N//tile_n] (tile: [K,tile_n])]
        - proj_matrix: [K, N]
    - out: [1,1,N//tile_n] (tile: [M, tile_n])
    """
    K, N = proj_matrix.shape

    if use_linear:
        linear_inputs = [
            PromoteOuter(step_graph, input_item, group_id=group_id)
            for input_item in flattened_inputs
        ]
        tile_m = get_stream(linear_inputs[0]).stream_dtype.shape[0]
        return Linear(
            step_graph=step_graph,
            input=linear_inputs,
            # Linear's hwsim-native layout keeps the shared weight read in
            # [N, K] form.  Inferred broadcast can then fan it out to every
            # batch shard without push_transpose having to push distinct
            # transpose markers through the same Broadcast node.
            weight=proj_matrix.T.contiguous(),
            tile_config=LinearTileConfig(m=tile_m, k=K, n=tile_n),
            comp_bw=sim_config["compute_bw"]["matmul"],
            write_back_mu=False,
            par_dispatch=sim_config["par_dispatch"],
            weight_transposed=True,
            group_id=group_id,
            mock_bf16=sim_config["mock_bf16"],
        )

    # input:  [1,1]              (tile: [M,K])
    # output: [1,1,N//tile_n]   (tile: [M,K])
    repeated_inputs = [
        RepeatStatic(
            graph=step_graph,
            input=in_i,
            repeat_factor=N // tile_n,
            group_id=group_id,
        )
        for in_i in flattened_inputs
    ]

    # output: [1,1,N//tile_n]   (tile: [K,tile_n])
    weight = OffChipLoad(
        underlying=proj_matrix,
        stride=(1, 1),
        out_shape_tiled=(1, N // tile_n),
        tile_row=K,
        tile_col=tile_n,
        par_dispatch=sim_config["par_dispatch"],
        mock_bf16=sim_config["mock_bf16"],
        group_id=group_id,
    )

    # in1:  [1,1,N//tile_n]   (tile: [M,K])
    # in2:  [1,1,N//tile_n]   (tile: [K,tile_n])
    # out:  [1,1,N//tile_n]   (tile: [M,tile_n])
    return [
        BinaryMap(
            graph=step_graph,
            in1=repeated_input,
            in2=weight,
            fn=map_fn.Matmul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["matmul"],
            group_id=group_id,
        )
        for repeated_input in repeated_inputs
    ]


def view(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config,
    sim_config,
    tile_b: int = 16,
    group_id: int = 0,
) -> List[Union[StepOps, Tuple[StepOps, int]]]:
    """
    [tile_b,N_HEAD*HEAD] => [tile_b,N_HEAD,HEAD]
    input:  par_factor x [1,1,N_HEAD]  (tile: [tile_b,HEAD])
    output: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    """
    tile_dtype = get_stream(inputs[0]).stream_dtype.tile_dtype
    n_head = get_stream(inputs[0]).shape[-1]

    # [1,1,N_HEAD]  (tile: [16,HEAD])
    retile_col_n_head = [
        Accum(
            graph=step_graph,
            input=in_i,
            output_stream_dtype=Tile(tile_dtype, (tile_b, n_head * model_config.head_dim)),
            fn=accum_fn.RetileCol(),
            init_fn=init_fn.Empty(shape=(tile_b, 0), dtype=tile_dtype),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["retile"],
            group_id=group_id,
        )
        for in_i in inputs
    ]
    # [1,1]  (tile: [tile_b,N_HEAD*HEAD])

    retile_streamify_row = [
        RetileStreamify(graph=step_graph, input=in_i, split_row=True, group_id=group_id)
        for in_i in retile_col_n_head
    ]

    # [1,tile_b] (tile: [1,N_HEAD*HEAD])
    create_inner_1 = [
        ReshapePadStream(
            graph=step_graph,
            input=in_i,
            chunk_size=1,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
            group_id=group_id,
        )
        for in_i in retile_streamify_row
    ]

    # [1,tile_b,1] (tile: [1,N_HEAD*HEAD])

    retile_streamify_col = [
        RetileStreamify(
            graph=step_graph,
            input=in_i,
            split_row=False,
            chunk=model_config.head_dim,
            group_id=group_id,
        )
        for in_i in create_inner_1
    ]

    # [1,tile_b,N_HEAD] (tile: [1,HEAD])

    retile_row = [
        Accum(
            graph=step_graph,
            input=in_i,
            output_stream_dtype=Tile(
                tile_dtype,
                (n_head, model_config.head_dim),
            ),
            fn=accum_fn.RetileRow(),
            init_fn=init_fn.Empty(shape=(0, model_config.head_dim), dtype=tile_dtype),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["retile"],
            group_id=group_id,
        )
        for in_i in retile_streamify_col
    ]
    # [1,tile_b] (tile: [N_HEAD,HEAD])

    return [
        ReshapePadStream(
            graph=step_graph,
            input=ReshapePadStream(
                graph=step_graph,
                input=in_i,
                chunk_size=1,
                reshape_rank=0,
                write_back_mu=False,
                pad_fn=None,
                have_pad_stream=False,
                group_id=group_id,
            ),
            chunk_size=1,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
            group_id=group_id,
        )
        for in_i in retile_row
    ]

    # [1,tile_b,1,1] (tile: [N_HEAD,HEAD])


def rms_norm(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config,
    sim_config,
    group_id: int = 0,
) -> List[Union[StepOps, Tuple[StepOps, int]]]:
    """
    [tile_b,N_HEAD,HEAD] => [tile_b,N_HEAD,HEAD]
    input:  par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    output: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    """

    final_out_streams = []
    for in_i in inputs:

        # [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])

        pow2 = UnaryMap(
            graph=step_graph,
            input=UnaryMap(
                graph=step_graph,
                input=in_i,
                fn=map_fn.Pow2(),
                write_back_mu=False,
                compute_bw=sim_config["compute_bw"]["exp"],
                group_id=group_id,
            ),
            fn=map_fn.MulImmediate(constant=1 / model_config.head_dim),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id,
        )

        # [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])

        norm = UnaryMap(
            graph=step_graph,
            input=pow2,
            fn=map_fn.RowWiseSum(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["intra_tile_rowsum"],
            group_id=group_id,
        )

        # [1,tile_b,1,1]    (tile: [N_HEAD,1])

        add_eps = UnaryMap(
            graph=step_graph,
            input=norm,
            fn=map_fn.AddImmediate(constant=1e-06),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id,
        )

        # [1,tile_b,1,1]    (tile: [N_HEAD,1])

        rsqrt = UnaryMap(
            graph=step_graph,
            input=add_eps,
            fn=map_fn.Rsqrt(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id,
        )

        # [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
        # [1,tile_b,1,1]    (tile: [N_HEAD,1])

        # [T1] RMSNorm is a reconvergent fan-out: `in_i` feeds BOTH the
        # pow2 -> RowWiseSum -> rsqrt statistic chain above AND this multiply.
        # The statistic chain REDUCES a row to a scalar and the lowering then
        # re-expands it (`RepeatStatic num_repeats = hidden_dim/16`), so it must
        # consume a whole row before emitting its first tile, while this branch
        # is 1:1. That means a full row of `x` has to be held somewhere in the
        # meantime, and the required storage is proportional to the row length,
        # not a fixed latency skew a small FIFO can absorb.
        #
        # Nothing was holding it. The multiply's group has no PMU, group input
        # FIFOs are depth 2 and FIFO_CAP is 2, so the only buffer on this edge
        # was interconnect credit space (~25 tiles at
        # INTERCONNECT_CREDIT_SLOTS=14). 16 tiles fits (hidden 256 drains), 32
        # does not (hidden 512 deadlocks at ~6k), 128 is what the full layer
        # wants. Raising credits to 48 moved rank-2 feeders from served=24 stuck
        # to served=512, which is what identified this edge.
        #
        # Buffer it HERE, in the graph, rather than splicing a Bufferize after
        # packing: post-pack splices have no tile or port budget left (measured:
        # "needs 39 PMU tile(s) but only 32 available", and in-degree 5 > 4
        # usable ports when reusing a free slot). Emitted pre-pack, pnr budgets
        # for it like any other node. Bufferize at rank 1 holds ONE LOGICAL
        # tile, which after downtiling is exactly the hidden_dim/16 physical
        # sub-tiles the reconvergence needs.
        fast_path = in_i
        # The tile here is [n_head, head_dim]. The downtiler refuses to lower a
        # Bufferize whose tile x dimension is not a multiple of the 16-wide
        # hardware tile:
        #     "downtiler does not support transformation Bufferize for node
        #      output tile size [Static(8), Static(16)]: x dimension 8 is not a
        #      multiple of hardware tile size 16"   (downtiler.rs:888)
        # The small model has num_heads=8, so the buffer cannot be lowered
        # there. It also does not need it: that config drains at 136,216 cycles
        # WITHOUT the buffer. The reconvergence only overflows a PMU once
        # hidden_dim >= 512, and there num_heads is 16 and the tile is aligned.
        # So gate on lowerability rather than making the whole fix opt-in.
        _tile_x = get_stream(in_i).stream_dtype.shape[0]
        _tile_aligned = (_tile_x % 16) == 0
        # DEFAULT OFF as of 2026-08-27, because default-on is the BROKEN
        # configuration: with the buffer inserted the decode layer deadlocks in
        # context 11, where Promote#205/#206 and Map#170 never receive end
        # tokens and no unit reports capacity pressure (no_space=0,
        # sets_free=126, oc_free=512). naive completes at 34,690 with the buffer
        # off and deadlocks at 38,595 with it on, on an otherwise identical
        # tree. A checkout must build something that RUNS, so the working path
        # is now the default.
        #
        # The buffer itself is still wanted -- it is load-bearing once
        # hidden_dim >= 512 (this commit's parent measured DEADLOCK 5,994
        # without it) and its original numbers were a strict improvement
        # (deadlock 5,994 -> 11,313; PMU served 24 -> 2048; interconnect ports
        # 25 -> 60). It is bounded: one logical tile, O(hidden_dim), independent
        # of sequence length and batch.
        #
        # A Bufferize SHOULD be semantically an identity that changes only WHEN
        # data appears, never WHICH tokens flow. The context-11 deadlock proves
        # the inserted Bufferize+Streamify+Flatten chain is not end-token
        # transparent. Fix that, and both this opt-in and the _tile_aligned
        # gate below can go away: an always-safe buffer needs neither.
        #
        #   ELASTICY_BUFFER_NORM_FASTPATH=1  opt in (for the fix work / >=512)
        #   ELASTICY_NO_NORM_BUFFER          legacy, still forces off
        #
        # Compared with `== "1"` deliberately: the old `not os.environ.get(...)`
        # form meant ANY non-empty value disabled the buffer, so
        # ELASTICY_NO_NORM_BUFFER=0 also turned it off -- the opposite of what
        # it reads like.
        _buf_opt_in = os.environ.get("ELASTICY_BUFFER_NORM_FASTPATH") == "1"
        _buf_forced_off = os.environ.get("ELASTICY_NO_NORM_BUFFER") == "1"
        if _tile_aligned and _buf_opt_in and not _buf_forced_off:
            _buf = Bufferize(
                graph=step_graph,
                input=in_i,
                rank=1,
                group_id=group_id,
                # ELASTICY_NORM_BUFFER_PASSTHROUGH=1 makes this a PASSTHROUGH
                # Bufferize instead of a storing one.
                #
                # Why this is the likely fix for "default-on is the BROKEN
                # configuration" above: this is a reconvergent fast path, and
                # flashattn.py's qkt fast path -- structurally the SAME situation
                # (hold an operand while a reduction completes) -- documents that
                # `passthrough=True` is essential there, because "a STORING
                # Bufferize gates chunk release on the token slot, and that round
                # trip made this strictly worse (C=1 no-mask went from 5,460 loop
                # closes to 22)". A storing buffer's token round trip is exactly
                # the kind of thing that would deadlock a context, which is what
                # was observed here (context 11).
                passthrough=(os.environ.get("ELASTICY_NORM_BUFFER_PASSTHROUGH") == "1"),
            )
            _stm = Streamify(
                graph=step_graph,
                input=_buf,
                repeat_factor=[1],
                rank=1,
                group_id=group_id,
            )
            # Streamify appends `repeat_factor + buffer_shape`, so the stream
            # comes back one axis too deep; flatten the two innermost extent-1
            # axes to restore `in_i`'s shape for the multiply.
            fast_path = Flatten(
                graph=step_graph,
                input=_stm,
                min_rank=0,
                max_rank=1,
                group_id=group_id,
            )

        final_out = BinaryMap(
            graph=step_graph,
            in1=fast_path,
            in2=rsqrt,
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id,
        )
        final_out_streams.append(final_out)

    return final_out_streams


def rotate_half(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    model_config,
    sim_config,
    tile_b: int = 16,
    group_id: int = 0,
) -> List[Union[StepOps, Tuple[StepOps, int]]]:
    tile_dtype = get_stream(inputs[0]).stream_dtype.tile_dtype
    n_head = get_stream(inputs[0]).stream_dtype.shape[0]

    output_streams = []

    for in_i in inputs:
        # [1,tile_b,1,1] [N_HEAD,HEAD]
        split_half = RetileStreamify(
            graph=step_graph,
            input=in_i,
            split_row=False,
            chunk=model_config.head_dim // 2,
            group_id=group_id,
        )

        # [1,tile_b,1,2] [N_HEAD,HEAD//2]

        flattened = Flatten(
            graph=step_graph, input=split_half, min_rank=0, max_rank=3, group_id=group_id
        )

        # [tile_b*2] [N_HEAD,HEAD//2]

        splitted = Parallelize(
            graph=step_graph,
            input=flattened,
            parallelize_rank=0,
            num_consumers=2,
            switch_cycles=[1] * 2,
            group_id=group_id,
        )

        # [tile_b] x 2 [N_HEAD,HEAD//2]

        negate = UnaryMap(
            graph=step_graph,
            input=(splitted, 1),
            fn=map_fn.MulImmediate(constant=-1.0),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id,
        )

        # [tile_b] x 2 [N_HEAD,HEAD//2]

        concat = StaticReassemble(
            graph=step_graph,
            inputs=[negate, (splitted, 0)],
            merge_rank=0,
            switch_cycles=[1] * 2,
            group_id=group_id,
        )

        # [tile_b*2] [N_HEAD,HEAD//2]

        reshape = ReshapePadStream(
            graph=step_graph,
            input=concat,
            chunk_size=2,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=init_fn.Zero(
                shape=(
                    n_head,
                    model_config.head_dim // 2,
                ),
                dtype=tile_dtype,
            ),
            have_pad_stream=False,
            group_id=group_id,
        )

        # [tile_b,2] [N_HEAD,HEAD//2]

        concat_tile = Accum(
            graph=step_graph,
            input=reshape,
            output_stream_dtype=Tile(tile_dtype, (n_head, model_config.head_dim)),
            fn=accum_fn.RetileCol(),
            init_fn=init_fn.Empty(shape=(n_head, 0), dtype=tile_dtype),
            accum_rank=1,
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["retile"],
            group_id=group_id,
        )

        # [tile_b] [N_HEAD,HEAD]

        reshape_inner = ReshapePadStream(
            graph=step_graph,
            input=ReshapePadStream(
                graph=step_graph,
                input=concat_tile,
                chunk_size=1,
                reshape_rank=0,
                write_back_mu=False,
                pad_fn=None,
                have_pad_stream=False,
                group_id=group_id,
            ),
            chunk_size=1,
            reshape_rank=0,
            write_back_mu=False,
            pad_fn=None,
            have_pad_stream=False,
            group_id=group_id,
        )

        # [tile_b,1,1] [N_HEAD,HEAD]
        promote_outer = PromoteOuter(
            graph=step_graph,
            input=reshape_inner,
            group_id=group_id,
        )

        # [1,tile_b,1,1] [N_HEAD,HEAD]
        output_streams.append(promote_outer)

    return output_streams


def qkv_gen(
    step_graph: MultiDiGraph,
    inputs: List[Union[StepOps, Tuple[StepOps, int]]],
    q_proj: torch.Tensor,  # [HID,N_HEAD*HEAD]
    k_proj: torch.Tensor,  # [HID,N_KV_HEAD*HEAD]
    v_proj: torch.Tensor,  # [HID,N_KV_HEAD*HEAD]
    cos: torch.Tensor,  # [B,1,HEAD]
    sin: torch.Tensor,  # [B,1,HEAD]
    model_config,
    sim_config,
    par_factor: int = 4,
    tile_b: int = 16,
    group_id_proj: int = 0,
    group_id_view: int = 0,
    group_id_rmsnorm: int = 0,
    group_id_rotate_half: int = 0,
    group_id_rotary_combine: int = 0,
    use_linear: bool = False,
) -> Tuple[List[Union[StepOps, Tuple[StepOps, int]]], ...]:
    """
    Docstring for qkv_gen

    Args:
    - inputs: par_factor x [1,1,1] (tile: [tile_b,HID])

    Each pipeline stage (proj, view, rms_norm, rotate_half, cos/sin combine)
    takes its own group_id so the phased-PnR auto-split sees them as
    separate, independently-sized phases instead of one monolithic block.
    """

    # ---------- proj ----------
    # [tile_b,HID] => [tile_b,N_HEAD*HEAD]
    # input:   par_factor x [1,1,1]       (tile: [tile_b,HID])
    # out: (q) par_factor x [1,1,N_HEAD]  (tile: [tile_b,HEAD])
    #      (k) par_factor x [1,1,N_KV_HEAD]  (tile: [tile_b,HEAD])
    #
    # q/k/v proj all consume the identical Flatten(0,1) of the same input, but
    # each has its own repeat factor (N_HEAD for q, N_KV_HEAD for k/v, which
    # only coincide when num_heads == num_kv_heads) - hoist just the flatten.
    flattened_inputs = [
        Flatten(step_graph, in_i, 0, 1, group_id=group_id_proj) for in_i in inputs
    ]
    q_proj_stream = projection(
        step_graph,
        flattened_inputs,
        q_proj,
        model_config.head_dim,
        model_config,
        sim_config,
        group_id=group_id_proj,
        use_linear=use_linear,
    )
    k_proj_stream = projection(
        step_graph,
        flattened_inputs,
        k_proj,
        model_config.head_dim,
        model_config,
        sim_config,
        group_id=group_id_proj,
        use_linear=use_linear,
    )
    v_proj_stream = projection(
        step_graph,
        flattened_inputs,
        v_proj,
        model_config.head_dim,
        model_config,
        sim_config,
        group_id=group_id_proj,
        use_linear=use_linear,
    )

    # ---------- view ----------
    # [tile_b,N_HEAD*HEAD] => [tile_b,N_HEAD,HEAD]
    # input:  par_factor x [1,1,N_HEAD]  (tile: [tile_b,HEAD])
    # output: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    q_view = view(
        step_graph,
        q_proj_stream,
        model_config,
        sim_config,
        tile_b=tile_b,
        group_id=group_id_view,
    )
    k_view = view(
        step_graph,
        k_proj_stream,
        model_config,
        sim_config,
        tile_b=tile_b,
        group_id=group_id_view,
    )
    v_view = view(
        step_graph,
        v_proj_stream,
        model_config,
        sim_config,
        tile_b=tile_b,
        group_id=group_id_view,
    )

    # ---------- RMS norm (q,k) ----------
    # [tile_b,N_HEAD,HEAD] => [tile_b,N_HEAD,HEAD]
    # input: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    # output:par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    # Since the granularity for RMS norm aligns with the tile shape, do Map
    q_norm = rms_norm(
        step_graph, q_view, model_config, sim_config, group_id=group_id_rmsnorm
    )
    k_norm = rms_norm(
        step_graph, k_view, model_config, sim_config, group_id=group_id_rmsnorm
    )

    # ---------- transpose ----------
    # [batch,seq,n_head,head_dim] => [batch,head_dim,seq,n_head]
    # However, during inference, seq=1. Therefore, the tiled inner two dimensions will be
    # n_head, head_dim in both cases. Therefore, it gets cancelled out.

    # ---------- rotary embedding (rotate_half) ----------
    # [tile_b,N_HEAD,HEAD] => [tile_b,N_HEAD,HEAD]
    # input: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    # output:par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    q_rotate_half = rotate_half(
        step_graph, q_norm, model_config, sim_config, tile_b, group_id=group_id_rotate_half
    )
    k_rotate_half = rotate_half(
        step_graph, k_norm, model_config, sim_config, tile_b, group_id=group_id_rotate_half
    )

    # ---------- Mul with cos (q*cos), (k*cos) ----------
    # [tile_b,N_HEAD,HEAD] * [tile_b,1,HEAD] => [tile_b,N_HEAD,HEAD]
    # input1: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    # input2: par_factor x [1,tile_b,1,1]    (tile: [1,HEAD])
    # output: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    cos_load = [
        OffChipLoad(
            underlying=cos[i * tile_b : (i + 1) * tile_b],  # [16,1,HEAD]
            stride=(1, 1, 1),
            out_shape_tiled=(tile_b, 1, 1),
            tile_row=1,
            tile_col=model_config.head_dim,
            par_dispatch=sim_config["par_dispatch"],
            mock_bf16=sim_config["mock_bf16"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]
    q_cos = [
        BinaryMap(
            graph=step_graph,
            in1=q_norm[i],
            in2=cos_load[i],
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]
    k_cos = [
        BinaryMap(
            graph=step_graph,
            in1=k_norm[i],
            in2=cos_load[i],
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]

    # ---------- Mul with sin (rotate_half(q)*sin), (rotate_half(k)*sin) ----------
    sin_load = [
        OffChipLoad(
            underlying=sin[i * tile_b : (i + 1) * tile_b],  # [tile_b,1,HEAD]
            stride=(1, 1, 1),
            out_shape_tiled=(tile_b, 1, 1),
            tile_row=1,
            tile_col=model_config.head_dim,
            par_dispatch=sim_config["par_dispatch"],
            mock_bf16=sim_config["mock_bf16"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]
    q_sin = [
        BinaryMap(
            graph=step_graph,
            in1=q_rotate_half[i],
            in2=sin_load[i],
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]
    k_sin = [
        BinaryMap(
            graph=step_graph,
            in1=k_rotate_half[i],
            in2=sin_load[i],
            fn=map_fn.Mul(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]

    # ---------- element-wise add ----------
    # [tile_b,N_HEAD,HEAD] + [tile_b,N_HEAD,HEAD] => [tile_b,N_HEAD,HEAD]
    # input1: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    # input2: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    # output: par_factor x [1,tile_b,1,1]    (tile: [N_HEAD,HEAD])
    q_rotary = [
        BinaryMap(
            graph=step_graph,
            in1=q_cos[i],
            in2=q_sin[i],
            fn=map_fn.Add(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]
    k_rotary = [
        BinaryMap(
            graph=step_graph,
            in1=k_cos[i],
            in2=k_sin[i],
            fn=map_fn.Add(),
            write_back_mu=False,
            compute_bw=sim_config["compute_bw"]["exp"],
            group_id=group_id_rotary_combine,
        )
        for i in range(par_factor)
    ]

    return q_rotary, k_rotary, v_view
