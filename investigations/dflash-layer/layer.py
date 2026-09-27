"""One Qwen3 DFlash decoder layer: prepared context + draft hidden states.

Equations: z-lab/dflash, dflash/model.py, commit
07ebd93db9f472af339b644bb70221ad8428328a (Qwen3DFlashDecoderLayer).
No context-feature fusion, outer final norm, embeddings, or vocabulary head.
"""
from pathlib import Path
import sys
import math
import torch
import torch.nn.functional as F
from config import Config

# Reuse the existing thin native-STeP operator/serialization helpers.
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'mamba-dit-semantics'))
from probe import mf, infer_broadcast
from phase_support import PhasedStep


def make_inputs(c: Config, seed=42):
    gen = torch.Generator().manual_seed(seed)
    dtype = getattr(torch, c.dtype)
    def rand(*shape):
        return torch.randn(*shape, generator=gen)
    def weight(nout, nin):
        return (rand(nout, nin) * (.5 / math.sqrt(nin))).to(dtype)
    p = {name: weight(no, ni) for name, no, ni in [
        ('q', c.query_width, c.hidden_size), ('k', c.kv_width, c.hidden_size),
        ('v', c.kv_width, c.hidden_size), ('o', c.hidden_size, c.query_width),
        ('gate', c.intermediate_size, c.hidden_size),
        ('up', c.intermediate_size, c.hidden_size),
        ('down', c.hidden_size, c.intermediate_size)]}
    p.update({name: (1 + .1*rand(n)).to(dtype) for name, n in [
        ('input_norm', c.hidden_size), ('post_norm', c.hidden_size),
        ('q_norm', c.head_dim), ('k_norm', c.head_dim)]})
    return p, rand(*c.shapes['draft']).to(dtype), rand(*c.shapes['context']).to(dtype)


def validate_inputs(c, p, draft, context):
    for name, tensor in [('draft', draft), ('context', context)]:
        if tuple(tensor.shape) != c.shapes[name]:
            raise ValueError(f'{name}: expected {c.shapes[name]}, got {tuple(tensor.shape)}')
    shapes = dict(q=(c.query_width, c.hidden_size), k=(c.kv_width, c.hidden_size),
                  v=(c.kv_width, c.hidden_size), o=(c.hidden_size, c.query_width),
                  gate=(c.intermediate_size, c.hidden_size), up=(c.intermediate_size, c.hidden_size),
                  down=(c.hidden_size, c.intermediate_size), input_norm=(c.hidden_size,),
                  post_norm=(c.hidden_size,), q_norm=(c.head_dim,), k_norm=(c.head_dim,))
    if p.keys() != shapes.keys():
        raise ValueError('Parameter names do not match the layer contract')
    for name, shape in shapes.items():
        if tuple(p[name].shape) != shape:
            raise ValueError(f'{name}: expected {shape}, got {tuple(p[name].shape)}')
    for tensor in [draft, context, *p.values()]:
        if tensor.dtype != getattr(torch, c.dtype) or tensor.device.type != 'cpu':
            raise ValueError('Inputs and weights must be CPU tensors matching config.dtype')


@torch.no_grad()
def reference(c, p, draft, context):
    """Independent batched PyTorch RMSNorm/SDPA with explicit GQA replication."""
    validate_inputs(c, p, draft, context)
    b, d, h = draft.shape
    n, e = c.context_length + d, c.head_dim
    def norm(x, name):
        return F.rms_norm(x, (x.shape[-1],), p[name], eps=c.rms_norm_eps)
    a = norm(draft, 'input_norm')
    both = torch.cat([context, a], dim=1)
    q = norm(F.linear(a, p['q']).reshape(b, d, c.query_heads, e), 'q_norm').transpose(1, 2)
    k = norm(F.linear(both, p['k']).reshape(b, n, c.kv_heads, e), 'k_norm').transpose(1, 2)
    v = F.linear(both, p['v']).reshape(b, n, c.kv_heads, e).transpose(1, 2)
    positions = torch.arange(c.position_offset, c.position_offset+n, dtype=torch.float64)
    invfreq = c.rope_theta ** (-torch.arange(0, e, 2, dtype=torch.float64)/e)
    angles = torch.outer(positions, invfreq).repeat(1, 2)
    cos, sin = angles.cos().to(draft.dtype), angles.sin().to(draft.dtype)
    def rotate(x, co, si):
        lo, hi = x.chunk(2, -1)
        return x*co + torch.cat([-hi, lo], dim=-1)*si
    q, k = rotate(q, cos[-d:], sin[-d:]), rotate(k, cos, sin)
    groups = c.query_heads // c.kv_heads
    kr, vr = k.repeat_interleave(groups, 1), v.repeat_interleave(groups, 1)
    attn = F.scaled_dot_product_attention(q, kr, vr, is_causal=False)
    projected = F.linear(attn.transpose(1, 2).reshape(b, d, c.query_width), p['o'])
    residual = draft + projected
    post = norm(residual, 'post_norm')
    mlp = F.linear(F.silu(F.linear(post, p['gate'])) * F.linear(post, p['up']), p['down'])
    probs = torch.softmax((q[:, 0] @ k[:, 0].transpose(-1, -2)) / math.sqrt(e), dim=-1)
    return {f'b{i}.{name}': value[i].contiguous() for i in range(b) for name, value in
            dict(q0=q[:, 0], k0=k[:, 0], v0=v[:, 0], probabilities0=probs,
                 attention=projected, post_norm=post, mlp=mlp, output=residual+mlp).items()}


def build(c, p, draft, context):
    c.require_simulator_dtype()
    validate_inputs(c, p, draft, context)
    if c.schedule.startswith('rolled'):
        from rolled import build_rolled
        return build_rolled(c, p, draft, context)
    s = PhasedStep(tensor_parallel=c.tensor_parallel)
    s.begin(1, "attention")
    def norm(x, weight, width):
        square = s.mul(x, x)
        mean = s.scale(s.u(mf.RowWiseSum(), square), 1/width)
        normalized = s.mul(x, s.u(mf.Rsqrt(), s.offset(mean, c.rms_norm_eps)))
        return s.mul(normalized, weight)
    # Constant position tables and signed permutation; no input-dependent host math.
    n, e, d = c.context_length+c.block_length, c.head_dim, c.block_length
    invfreq = c.rope_theta ** (-torch.arange(0, e, 2, dtype=torch.float64)/e)
    angle = torch.arange(c.position_offset, c.position_offset+n, dtype=torch.float64)[:, None] * invfreq
    angle = torch.cat([angle, angle], -1)
    cos, sin = angle.cos().float(), angle.sin().float()
    rot = torch.zeros(e, e)
    for j in range(e//2):
        rot[j+e//2, j] = -1
        rot[j, j+e//2] = 1
    rotation = s.load(rot.T)
    cq, sq, ck, sk = map(s.load, [cos[-d:], sin[-d:], cos, sin])
    norms = {key: s.load(p[key]) for key in ('input_norm', 'q_norm', 'k_norm')}
    # Slice constant weights, not runtime activations. Shared KV heads fan out to GQA groups.
    qw = [s.load(w) for w in p['q'].split(e)]
    kw = [s.load(w) for w in p['k'].split(e)]
    vw = [s.load(w) for w in p['v'].split(e)]
    ow = [s.load(w) for w in p['o'].split(e, dim=1)]
    s.begin(2, 'mlp')
    norms['post_norm'] = s.load(p['post_norm'])
    mlpw = {key: s.load(p[key]) for key in ('gate', 'up', 'down')}
    def rope(x, co, si):
        return s.add(s.mul(x, co), s.mul(s.mm(x, rotation, True), si))
    def store(batch, name, x):
        s.store(f'b{batch}.{name}', x)
    for batch in range(c.batch_size):
        s.begin(1, 'attention')
        x = s.load(draft[batch])
        a = norm(x, norms['input_norm'], c.hidden_size)
        # Project K/V directly in [head_dim, tokens] layout using A @ B^T.
        # Only the small sequence axes need identity-based layout conversion;
        # PushTranspose never has to cross a normalization/elementwise map.
        identity = s.load(torch.eye(n))
        if c.context_length:
            ctx = s.load(context[batch])
            ctx_embed = s.load(torch.eye(n)[:, :c.context_length])
            draft_embed = s.load(torch.eye(n)[:, c.context_length:])
        def project_transposed(weight):
            draft_t = s.mm(weight, a, True)
            if not c.context_length:
                return draft_t
            context_t = s.mm(weight, ctx, True)
            return s.add(s.mm(context_t, ctx_embed, True),
                         s.mm(draft_t, draft_embed, True))
        keys, values = [], []
        for head in range(c.kv_heads):
            k = s.mm(identity, project_transposed(kw[head]), True)
            k = rope(norm(k, norms['k_norm'], e), ck, sk)
            vt = project_transposed(vw[head])
            keys.append(k)
            values.append(vt)
            if head == 0:
                store(batch, 'k0', k)
                store(batch, 'v0', s.mm(identity, vt, True))
        heads = []
        for head in range(c.query_heads):
            kv = head // (c.query_heads // c.kv_heads)
            q = rope(norm(s.mm(a, qw[head], True), norms['q_norm'], e), cq, sq)
            probs = s.softmax(s.scale(s.mm(q, keys[kv], True), e**-.5))
            heads.append(s.mm(s.mm(probs, values[kv], True), ow[head], True))
            if head == 0:
                store(batch, 'q0', q)
                store(batch, 'probabilities0', probs)
        projected = heads[0]
        for head in heads[1:]:
            projected = s.add(projected, head)
        store(batch, 'attention', projected)
        residual = s.add(x, projected)
        residual = s.handoff({f'b{batch}.residual': residual}, 2, 'mlp')[f'b{batch}.residual']
        post = norm(residual, norms['post_norm'], c.hidden_size)
        store(batch, 'post_norm', post)
        mlp = s.mm(s.mul(s.u(mf.Silu(), s.mm(post, mlpw['gate'], True)),
                         s.mm(post, mlpw['up'], True)), mlpw['down'], True)
        store(batch, 'mlp', mlp)
        store(batch, 'output', s.add(residual, mlp))
    return infer_broadcast(s.g)
