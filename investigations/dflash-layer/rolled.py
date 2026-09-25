"""Stream heads through shared operators; five fixed phases per layer.

Batch instances remain explicit. KV projections are evaluated once per KV head,
then replayed for GQA. No implicit hardware tensor-parallel expansion is assumed.
"""
import torch
from probe import mf, infer_broadcast
from phase_support import PhasedStep
from step_py.ops import (LinearOffChipLoad, RepeatStatic, Flatten, Bufferize,
                         Streamify, Accum, Reshape)
from step_py.datatype import Tile, Float32
from step_py.functions import accum_fn, init_fn


def build_rolled(c, p, draft, context):
    s = PhasedStep()
    n, d, e = c.context_length+c.block_length, c.block_length, c.head_dim
    def mm(a, b):
        return s.b(mf.Matmul(True), a, b)
    def repeat(x, count):
        return Flatten(s.g, RepeatStatic(s.g, x, count, group_id=s.phase),
                       0, 1, group_id=s.phase)
    def constant(x, count):
        return repeat(s.load(x), count)
    def heads(chunks):
        chunks = list(chunks)
        rows, cols = chunks[0].shape
        return LinearOffChipLoad(torch.cat(chunks, dim=1), stride=(0, 1),
                                 out_shape_tiled=(1, len(chunks)), tile_row=rows,
                                 tile_col=cols, par_dispatch=1, group_id=s.phase)
    def handoff(values, phase, name):
        buffers = {}
        for key, value in values.items():
            buf = Bufferize(s.g, value, rank=1, group_id=s.phase)
            s.g.nodes[buf]['cut_tensor'] = key
            buffers[key] = buf
        s.begin(phase, name)
        return {key: Streamify(s.g, buf, repeat_factor=[], rank=1, group_id=s.phase)
                for key, buf in buffers.items()}
    def norm(x, weight, width):
        mean = s.scale(s.u(mf.RowWiseSum(), s.mul(x, x)), 1/width)
        # A short head row fits the fixed fabric's reduction-path FIFO slack.
        # Materialize wide hidden rows; avoid an unnecessary PMU for each
        # eight-tile published Q/K head row. This threshold is fabric-specific.
        fast = s.materialize(x) if width > 256 else x
        return s.mul(s.mul(fast, s.u(mf.Rsqrt(), s.offset(mean, c.rms_norm_eps))), weight)
    freq = c.rope_theta ** (-torch.arange(0, e, 2, dtype=torch.float64)/e)
    angle = torch.arange(c.position_offset, c.position_offset+n, dtype=torch.float64)[:, None]*freq
    angle = torch.cat([angle, angle], -1)
    cos, sin = angle.cos().float(), angle.sin().float()
    rot = torch.zeros(e, e)
    for j in range(e//2):
        rot[j+e//2, j], rot[j, j+e//2] = -1, 1
    def rope(x, co, si, count):
        return s.add(s.mul(x, constant(co, count)),
                     s.mul(mm(x, constant(rot.T, count)), constant(si, count)))
    for batch in range(c.batch_size):
        def store(name, value):
            s.store(f'b{batch}.{name}', value)
        s.begin(1, 'input_norm')
        x = s.load(draft[batch])
        a = norm(x, s.load(p['input_norm']), c.hidden_size)
        v = handoff(dict(residual=x, normalized=a), 2, 'kv_projection')
        x, a = v['residual'], v['normalized']
        count = c.kv_heads
        ar = repeat(a, count)
        identity = constant(torch.eye(n), count)
        if c.context_length:
            ctx = constant(context[batch], count)
            ce = constant(torch.eye(n)[:, :c.context_length], count)
            de = constant(torch.eye(n)[:, c.context_length:], count)
        def project(weight):
            dt = mm(weight, ar)
            return s.add(mm(mm(weight, ctx), ce), mm(dt, de)) if c.context_length else dt
        k = mm(identity, project(heads(p['k'].split(e))))
        k = rope(norm(k, constant(p['k_norm'], count), e), cos, sin, count)
        vt = project(heads(p['v'].split(e)))
        store('k0', k)
        store('v0', mm(identity, vt))
        v = handoff(dict(residual=x, normalized=a, keys=k, values=vt), 3, 'q_projection')
        x, a, k, vt = (v[key] for key in ('residual', 'normalized', 'keys', 'values'))
        q = mm(repeat(a, c.query_heads), heads(p['q'].split(e)))
        q = rope(norm(q, constant(p['q_norm'], c.query_heads), e), cos[-d:], sin[-d:], c.query_heads)
        store('q0', q)
        v = handoff(dict(residual=x, queries=q, keys=k, values=vt), 4, 'attention')
        x, q, k, vt = (v[key] for key in ('residual', 'queries', 'keys', 'values'))
        groups = c.query_heads//c.kv_heads
        probs = s.softmax(s.scale(mm(q, repeat(k, groups)), e**-.5))
        store('probabilities0', probs)
        per_head = mm(mm(probs, repeat(vt, groups)), heads(p['o'].split(e, dim=1)))
        projected = Accum(s.g, per_head, Tile(shape=(d, c.hidden_size), tile_dtype=Float32()),
                          accum_fn.Add(), init_fn.Zero(shape=(d, c.hidden_size), dtype=Float32()),
                          accum_rank=1, write_back_mu=False, compute_bw=256, group_id=s.phase)
        projected = Reshape(s.g, projected, chunk_size=1, reshape_rank=0,
                            write_back_mu=False, group_id=s.phase)
        store('attention', projected)
        residual = handoff(dict(residual=s.add(x, projected)), 5, 'mlp')['residual']
        post = norm(residual, s.load(p['post_norm']), c.hidden_size)
        store('post_norm', post)
        mlp = mm(s.mul(s.u(mf.Silu(), mm(post, s.load(p['gate']))),
                       mm(post, s.load(p['up']))), s.load(p['down']))
        store('mlp', mlp)
        # The skip branch must hold the whole hidden row until the MLP's first
        # output tile, which depends on all of it; FIFO slack alone deadlocks.
        store('output', s.add(s.materialize(residual), mlp))
    return infer_broadcast(s.g)
