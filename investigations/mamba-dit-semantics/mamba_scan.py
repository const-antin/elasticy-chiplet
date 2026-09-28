"""Constant-size selective recurrence: one Scan body reused for all tokens."""
import torch
from math import prod
from probe import mf
from step_py.ops import (LinearOffChipLoad, RepeatStatic, Flatten, Reshape, Scan, Accum,
                         RetileStreamify, Parallelize, StaticReassemble, get_stream, Bufferize, Streamify)
from step_py.datatype import Tile, Float32
from step_py.utility_ops import MetadataGen
from step_py.functions import init_fn, accum_fn


def recurrence(s, p, u_t, z_t, delta_t, b_t, c_t, length, inner, state_size,
               state_parallel=1, state_diagnostics=True, skip_t=None, readout_gemm=False, pad_readout_timing=False, defer_gating=False, precompute_update=False, prefix_scan=False, separate_decay_stage=False, decay_parallel=1):
    if state_parallel == 1:
        return _lane(s, p, u_t, z_t, delta_t, b_t, c_t, length, inner, state_size, state_diagnostics=state_diagnostics, readout_gemm=readout_gemm, pad_readout_timing=pad_readout_timing, defer_gating=defer_gating, precompute_update=precompute_update, prefix_scan=prefix_scan)
    if state_parallel < 1 or inner % (16 * state_parallel):
        raise ValueError('State shards must contain a whole number of 16-row tiles')
    width = inner // state_parallel
    def split(x, compact=False):
        early = getattr(s, 'early_replay_shards', 1)
        if early > 1:
            from mamba_parallel import Flatten as flatten_axes
            # Partition dense rows before the 16-fold scalar-column replay.
            # Each outer shard owns contiguous final lanes; flatten dispatch
            # framing explicitly, then rebuild the original token axes below.
            rows = RetileStreamify(s.g, x, split_row=True,
                                   chunk=inner // early, group_id=s.phase)
            rows = flatten_axes(s.g, rows, 0, get_stream(rows).rank, group_id=s.phase)
            outer = Parallelize(s.g, rows, parallelize_rank=0,
                                num_consumers=early, group_id=s.phase)
            lanes = []
            for shard in range(early):
                tokens = RetileStreamify(s.g, (outer, shard), split_row=False,
                                         chunk=1, group_id=s.phase)
                chunks = RetileStreamify(s.g, tokens, split_row=True,
                                         chunk=width, group_id=s.phase)
                flat = flatten_axes(s.g, chunks, 0, get_stream(chunks).rank,
                               group_id=s.phase)
                route = Parallelize(s.g, flat, parallelize_rank=0,
                                    num_consumers=state_parallel // early,
                                    group_id=s.phase)
                for local in range(state_parallel // early):
                    lane = (route, local)
                    for _ in range(0 if compact else get_stream(x).rank):
                        lane = Reshape(s.g, lane, chunk_size=length, reshape_rank=0,
                                       write_back_mu=False, group_id=s.phase)
                    lanes.append(lane)
            return lanes
        # Token-major channel shards: distribute each token's channel slices
        # directly. This shares token streamification across the lanes rather
        # than making every lane allocate its own whole-sequence buffer.
        tokens = RetileStreamify(s.g, x, split_row=False, chunk=1, group_id=s.phase)
        chunks = RetileStreamify(s.g, tokens, split_row=True, chunk=width, group_id=s.phase)
        flat = Flatten(s.g, chunks, 0, chunks.stream.rank, group_id=s.phase)
        route = Parallelize(s.g, flat, parallelize_rank=0,
                            num_consumers=state_parallel, group_id=s.phase)
        lanes = []
        for i in range(state_parallel):
            lane = (route, i)
            for _ in range(0 if compact else get_stream(x).rank):
                lane = Reshape(s.g, lane, chunk_size=length, reshape_rank=0,
                               write_back_mu=False, group_id=s.phase)
            lanes.append(lane)
        return lanes
    if separate_decay_stage:
        from mamba_parallel import row_map
        compact_decay = getattr(s, "compact_loop_frames", False)
        decay_original = get_stream(delta_t)
        delta_lanes = split(delta_t, compact=compact_decay)
        prepared = []
        for i, dt in enumerate(delta_lanes):
            a = s.load(-torch.exp(p['A_log'][i*width:(i+1)*width]))
            a = RepeatStatic(s.g, a, length, group_id=s.phase)
            a = Flatten(s.g, a, 0, get_stream(a).rank if compact_decay else 1, group_id=s.phase)
            decay = row_map(s, mf.Exp(), s.mul(a, dt), decay_parallel)
            if compact_decay:
                decay = Reshape(s.g, decay, chunk_size=length, reshape_rank=0, write_back_mu=False, group_id=s.phase)
            buf = Bufferize(s.g, decay, rank=1, group_id=s.phase)
            s.g.nodes[buf]['cut_tensor'] = f'decay lane {i}'
            prepared.append(buf)
        forwarded = {}
        for name, value in [('update_factor', u_t), ('b', b_t), ('c', c_t)]:
            buf = value if compact_decay else Bufferize(s.g, value, rank=1, group_id=s.phase)
            s.g.nodes[buf]['cut_tensor'] = name
            forwarded[name] = buf
        s.begin(s.phase+1, 'selective_recurrence')
        prepared = [Streamify(s.g, b, repeat_factor=[], rank=1, group_id=s.phase) for b in prepared]
        if compact_decay:
            for i in range(len(prepared)):
                for _ in range(decay_original.rank - 1):
                    prepared[i] = Reshape(s.g, prepared[i], chunk_size=length, reshape_rank=0, write_back_mu=False, group_id=s.phase)
        forwarded = {k: Streamify(s.g, b, repeat_factor=[], rank=1, group_id=s.phase) for k,b in forwarded.items()}
        u_t, b_t, c_t = (forwarded[k] for k in ('update_factor','b','c'))
        us, ds = split(u_t), [None]*state_parallel
    else:
        us, ds = split(u_t), split(delta_t)
        prepared = [None]*state_parallel
    zs = [None]*state_parallel if defer_gating else split(z_t)
    # Token-dependent B/C are common to all channel lanes. Generate their
    # streams once instead of duplicating selectors and metadata per shard.
    b_col = RetileStreamify(s.g, b_t, split_row=False, chunk=1, group_id=s.phase)
    eye = torch.eye(length)
    select = LinearOffChipLoad(eye, stride=(0, 1), out_shape_tiled=(1, length),
                              tile_row=1, tile_col=length, par_dispatch=1, group_id=s.phase)
    repeated_c = RepeatStatic(s.g, c_t, length, group_id=s.phase)
    repeated_c = Flatten(s.g, repeated_c, 0, 1, group_id=s.phase)
    c_row = s.b(mf.Matmul(True), select, repeated_c)
    # Shared token operands must match the state lanes' flattened closure.
    from mamba_parallel import clip_global_closure
    b_col = clip_global_closure(s, b_col)
    c_row = clip_global_closure(s, c_row)
    skips = split(skip_t) if skip_t is not None else [None]*state_parallel
    ys, states, priors = [], [], []
    for i in range(state_parallel):
        local = dict(p, A_log=p['A_log'][i*width:(i+1)*width],
                     D=p['D'][i*width:(i+1)*width])
        y, state, prior = _lane(s, local, us[i], zs[i], ds[i], b_t, c_t,
                               length, width, state_size, return_state=True, token_bc=(b_col, c_row), token_inputs=True, skip_col=skips[i], readout_gemm=readout_gemm, pad_readout_timing=pad_readout_timing, defer_gating=defer_gating, precompute_update=precompute_update, prefix_scan=prefix_scan, state_diagnostics=state_diagnostics, decay_input=prepared[i])
        ys.append(y); states.append(state); priors.append(prior)
    def join(lanes, columns):
        flat_lanes = [Flatten(s.g, x, 0, get_stream(x).rank, group_id=s.phase) for x in lanes]
        merged = StaticReassemble(s.g, flat_lanes, merge_rank=0, group_id=s.phase)
        # Group corresponding token outputs from all channel shards.
        grouped = Reshape(s.g, merged, chunk_size=state_parallel,
                          reshape_rank=0, write_back_mu=False, group_id=s.phase)
        dtype = Tile(shape=(inner, columns), tile_dtype=Float32())
        result = Accum(s.g, grouped, dtype, accum_fn.RetileRow(),
                     init_fn.Empty(shape=(0, columns), dtype=Float32()),
                     accum_rank=1, write_back_mu=False, compute_bw=256, group_id=s.phase)
        original = get_stream(lanes[0])
        for axis in range(original.rank):
            result = Reshape(s.g, result, chunk_size=prod(original.shape[axis+1:]),
                             reshape_rank=0, write_back_mu=False, group_id=s.phase)
        return result
    if state_diagnostics:
        s.store('states', join(states, state_size))
        s.store('prior_states', join(priors, state_size))
    s.g.graph['state_parallel'] = state_parallel
    return join(ys, length)


def _lane(s, p, u_t, z_t, delta_t, b_t, c_t, length, inner, state_size,
          return_state=False, token_bc=None, token_inputs=False, state_diagnostics=True, skip_col=None, readout_gemm=False, pad_readout_timing=False, defer_gating=False, precompute_update=False, prefix_scan=False, decay_input=None):
    def repeat(x):
        repeated = RepeatStatic(s.g, x, length, group_id=s.phase)
        return Flatten(s.g, repeated, 0, 1, group_id=s.phase)

    def constant(x):
        return repeat(s.load(x))

    # One selector stream and one scatter stream, no per-token graph nodes.
    eye = torch.eye(length)
    select = None if return_state and token_bc is not None else LinearOffChipLoad(
        eye, stride=(0, 1), out_shape_tiled=(1, length), tile_row=1,
        tile_col=length, par_dispatch=1, group_id=s.phase)
    scatter = None if return_state else LinearOffChipLoad(
        eye, stride=(0, 1), out_shape_tiled=(1, length), tile_row=length,
        tile_col=1, par_dispatch=1, group_id=s.phase)
    mm = lambda a, b: s.b(mf.Matmul(True), a, b)
    if return_state:
        def columns(x):
            return RetileStreamify(s.g, x, split_row=False, chunk=1, group_id=s.phase)
        u_col, dt_col, z_col = (u_t, delta_t, z_t) if token_inputs else (columns(x) for x in (u_t, delta_t, z_t))
        b_col, c_row = token_bc if token_bc is not None else (columns(b_t), mm(select, repeat(c_t)))
    else:
        u, z, delta = repeat(u_t), repeat(z_t), repeat(delta_t)
        u_col, dt_col = mm(u, select), mm(delta, select)
        b_col, c_row = mm(repeat(b_t), select), mm(select, repeat(c_t))
        z_col = mm(z, select)
    # A is a model constant; evaluate its coefficient once when loading weights.
    a = None if decay_input is not None else constant(-torch.exp(p['A_log'])) if return_state else repeat(s.scale(s.u(mf.Exp(), s.load(p['A_log'])), -1))
    if a is not None and return_state and token_inputs:
        # State-sharded inputs have explicitly flattened global closure. Match
        # that contract for the independent repeated coefficient, retaining
        # all token boundaries and payload values.
        from mamba_parallel import clip_global_closure
        a = clip_global_closure(s, a)
    ctr = MetadataGen(torch.tensor([length], dtype=torch.uint64), group_id=s.phase)
    dtype = Tile(shape=(inner, state_size), tile_dtype=Float32())
    update = mm(u_col, b_col) if precompute_update else mm(s.materialize(s.mul(dt_col, u_col)), b_col)
    if prefix_scan:
        # h_t = p_t * sum_{i<=t}(update_i / p_i), with p_t = exp(A*sum(delta)).
        # The first scan is one scalar per channel; only the sum scan is wide.
        scalar_dtype = Tile(shape=(inner, 1), tile_dtype=Float32())
        dt_sum = Scan(s.g, dt_col, ctr, scalar_dtype, mf.Add(),
                      init_fn.Zero(shape=(inner, 1), dtype=Float32()), inclusive=True,
                      write_back_mu=False, compute_bw=256, group_id=s.phase)
        scaled = s.mul(a, (dt_sum, 0))
        scaled.st_from_input = 1
        prefix = s.u(mf.Exp(), scaled)
        divided = s.b(mf.Div(), update, prefix)
        divided.st_from_input = 1
        total = Scan(s.g, divided, ctr, dtype, mf.Add(),
                     init_fn.Zero(shape=(inner, state_size), dtype=Float32()),
                     inclusive=True, write_back_mu=False, compute_bw=256, group_id=s.phase)
        state = s.mul(s.materialize(prefix), (total, 0))
        state.st_from_input = 1
        if state_diagnostics:
            prior_scaled = s.mul(a, (dt_sum, 1))
            prior_scaled.st_from_input = 1
            prior_state = s.mul(s.u(mf.Exp(), prior_scaled), (total, 1))
            prior_state.st_from_input = 1
        else:
            prior_state = None
    else:
        decay = decay_input if decay_input is not None else s.u(mf.Exp(), s.mul(a, dt_col))
        scan = Scan(s.g, decay, ctr, dtype, mf.Mul(),
                    init_fn.Zero(shape=(inner, state_size), dtype=Float32()),
                    inclusive=True, write_back_mu=False, compute_bw=256,
                    in2=update, fn2=mf.Add(), group_id=s.phase)
        state, prior_state = (scan, 0), (scan, 1)
    if not return_state and state_diagnostics:
        s.store('states', state)
        s.store('prior_states', prior_state)
    if readout_gemm:
        # The state readout is a dot product per channel. Use the available
        # GEMM datapath rather than a wide scalar multiply followed by sum.
        reduced = mm(state, c_row)
        reduced.st_from_input = 0
        if pad_readout_timing:
            reduced.compute_bw = 8192//16  # Logical N=1 occupies a physical sixteen-column tile.
    else:
        weighted_state = s.mul(state, c_row)
        # Preserve Scan's physical state-tile boundaries at the join.
        weighted_state.st_from_input = 0
        reduced = s.u(mf.RowWiseSum(), weighted_state)
    if defer_gating:
        y_col = reduced
    else:
        skip_col = s.mul(constant(p['D'][:, None]), s.materialize(u_col)) if skip_col is None else skip_col
        y_col = s.mul(s.add(reduced, skip_col), z_col)
    placed = y_col if return_state else mm(y_col, scatter)
    # Collect the token outputs in their sequence positions. Only the state
    # update is recurrent; this output collection is a conventional reduction.
    y_t = Accum(s.g, placed, Tile(shape=(inner, length), tile_dtype=Float32()),
                accum_fn.RetileCol() if return_state else accum_fn.Add(),
                init_fn.Empty(shape=(inner, 0), dtype=Float32()) if return_state
                else init_fn.Zero(shape=(inner, length), dtype=Float32()),
                accum_rank=1, write_back_mu=False, compute_bw=256, group_id=s.phase)
    y = Reshape(s.g, y_t, chunk_size=1, reshape_rank=0,
                write_back_mu=False, group_id=s.phase)
    return (y, state, prior_state) if return_state else y
