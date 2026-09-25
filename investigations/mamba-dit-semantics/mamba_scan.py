"""Constant-size selective recurrence: one Scan body reused for all tokens."""
import torch
from probe import mf
from step_py.ops import LinearOffChipLoad, RepeatStatic, Flatten, Reshape, Scan, Accum
from step_py.datatype import Tile, Float32
from step_py.utility_ops import MetadataGen
from step_py.functions import init_fn, accum_fn


def recurrence(s, p, u_t, z_t, delta_t, b_t, c_t, length, inner, state_size):
    def repeat(x):
        repeated = RepeatStatic(s.g, x, length, group_id=s.phase)
        return Flatten(s.g, repeated, 0, 1, group_id=s.phase)

    def constant(x):
        return repeat(s.load(x))

    # One selector stream and one scatter stream, no per-token graph nodes.
    eye = torch.eye(length)
    select = LinearOffChipLoad(eye, stride=(0, 1), out_shape_tiled=(1, length),
                              tile_row=1, tile_col=length, par_dispatch=1, group_id=s.phase)
    scatter = LinearOffChipLoad(eye, stride=(0, 1), out_shape_tiled=(1, length),
                               tile_row=length, tile_col=1, par_dispatch=1, group_id=s.phase)
    mm = lambda a, b: s.b(mf.Matmul(True), a, b)
    u, z, delta = repeat(u_t), repeat(z_t), repeat(delta_t)
    u_col, dt_col = mm(u, select), mm(delta, select)
    b_col, c_row = mm(repeat(b_t), select), mm(select, repeat(c_t))
    a = repeat(s.scale(s.u(mf.Exp(), s.load(p['A_log'])), -1))
    decay = s.u(mf.Exp(), s.mul(a, dt_col))
    # Keep explicit operand storage at the state-update reconvergence.
    update = mm(s.materialize(s.mul(dt_col, u_col)), b_col)
    ctr = MetadataGen(torch.tensor([length], dtype=torch.uint64), group_id=s.phase)
    dtype = Tile(shape=(inner, state_size), tile_dtype=Float32())
    # Same multiply-then-add feedback Scan as Flash Decode's scan_o in
    # step_tl/end_to_end/attention/flashattn.py; tokens reuse one state body.
    scan = Scan(s.g, decay, ctr, dtype, mf.Mul(),
                init_fn.Zero(shape=(inner, state_size), dtype=Float32()),
                inclusive=True, write_back_mu=False, compute_bw=256,
                in2=update, fn2=mf.Add(), group_id=s.phase)
    s.store('states', (scan, 0))
    s.store('prior_states', (scan, 1))
    weighted_state = s.mul((scan, 0), c_row)
    # Scan emits physical state-tile boundaries; the broadcast C stream has
    # logical boundaries. Preserve the state side, as Flash Decode does at
    # its scan-derived joins, so the row reduction retains each inner row.
    weighted_state.st_from_input = 0
    reduced = s.u(mf.RowWiseSum(), weighted_state)
    y_col = s.mul(s.add(reduced, s.mul(constant(p['D'][:, None]), s.materialize(u_col))), mm(z, select))
    placed = mm(y_col, scatter)
    # Collect the token outputs in their sequence positions. Only the state
    # update is recurrent; this output collection is a conventional reduction.
    y_t = Accum(s.g, placed, Tile(shape=(inner, length), tile_dtype=Float32()),
                accum_fn.Add(), init_fn.Zero(shape=(inner, length), dtype=Float32()),
                accum_rank=1, write_back_mu=False, compute_bw=256, group_id=s.phase)
    return Reshape(s.g, y_t, chunk_size=1, reshape_rank=0,
                   write_back_mu=False, group_id=s.phase)
