"""Exploratory STeP expressibility probe; no compiler or language extensions.

DiT-S/8 equations/configuration: https://github.com/facebookresearch/DiT/blob/main/models.py
Synthetic nonzero weights exercise all paths (the upstream zero initialization
would make the final output identically zero). No pretrained-quality claim.
"""
import argparse
import contextlib
import hashlib
import json
import math
import os
from pathlib import Path
import sys
import time
from collections import Counter

ROOT = Path(__file__).resolve().parents[2]
sys.path[:0] = [str(ROOT / 'step_tl/src'), str(ROOT / 'step_tl/src/proto'), str(ROOT / 'step_tl')]
import numpy as np
import torch
import torch.nn.functional as F
from networkx import MultiDiGraph
from rewrite.broadcast import infer_broadcast
from step_py.functions import map_fn as mf
from step_py.ops import LinearOffChipLoad, BinaryMap, UnaryMap, OffChipStore
from sim import serialize, HBMConfig, SimConfig
import step_perf


class Weights:
    """Full DiT-S/8 trainable tensor shapes, generated deterministically."""
    def __init__(self, seed):
        torch.manual_seed(seed)
        self.params = {}
        self.linear('patch', 256, 384)
        self.linear('time0', 256, 384)
        self.linear('time1', 384, 384)
        self.params['labels'] = torch.randn(1001, 384) * .02
        for i in range(12):
            self.linear(f'{i}.mod', 384, 2304, .1)
            self.linear(f'{i}.qkv', 384, 1152)
            self.linear(f'{i}.proj', 384, 384)
            self.linear(f'{i}.fc1', 384, 1536)
            self.linear(f'{i}.fc2', 1536, 384)
        self.linear('final.mod', 384, 768, .1)
        self.linear('final.out', 384, 512)

    def linear(self, name, ni, no, gain=.5):
        self.params[name+'.w'] = torch.randn(no, ni) * (gain/math.sqrt(ni))
        self.params[name+'.b'] = torch.randn(no) * .02

    @property
    def count(self):
        return sum(x.numel() for x in self.params.values())

    def apply(self, name, x):
        return F.linear(x, self.params[name+'.w'], self.params[name+'.b'])


def constants(t):
    freqs = torch.exp(-math.log(10000) * torch.arange(128).float()/128)
    time_embed = torch.cat([torch.cos(t*freqs), torch.sin(t*freqs)])[None]
    # Upstream 2-D sine/cosine positional encoding: x-axis, then y-axis.
    xx, yy = np.meshgrid(np.arange(4), np.arange(4))
    omega = 1 / 10000 ** (np.arange(96, dtype=np.float64)/96)
    pos = np.concatenate([f(a.reshape(-1, 1)*omega)
                          for a in (xx, yy) for f in (np.sin, np.cos)], axis=1)
    return time_embed, torch.tensor(pos, dtype=torch.float32)


def patches(image):
    return F.unfold(image, kernel_size=8, stride=8)[0].T.contiguous()


def unpatch(output):
    # DiT output patches order pixels before channels (unlike input conv).
    return output.reshape(4, 4, 8, 8, 8).permute(4, 0, 2, 1, 3).reshape(1, 8, 32, 32)


@torch.no_grad()
def reference(w, image, t, label):
    """Independent native PyTorch forward: conv2d, layer_norm, SDPA, GELU."""
    te, pos = constants(t)
    x = F.conv2d(image, w.params['patch.w'].reshape(384, 4, 8, 8),
                 w.params['patch.b'], stride=8).flatten(2).transpose(1, 2)[0] + pos
    c = w.apply('time1', F.silu(w.apply('time0', te))) + w.params['labels'][label:label+1]
    checkpoints = {'embedding': x.clone(), 'conditioning': c.clone()}
    for i in range(12):
        sh1, sc1, ga1, sh2, sc2, ga2 = w.apply(f'{i}.mod', F.silu(c)).chunk(6, -1)
        a = F.layer_norm(x, (384,), eps=1e-6) * (1+sc1) + sh1
        q, k, v = w.apply(f'{i}.qkv', a).reshape(16, 3, 6, 64).permute(1, 2, 0, 3)
        a = F.scaled_dot_product_attention(q, k, v).transpose(0, 1).reshape(16, 384)
        x = x + ga1*w.apply(f'{i}.proj', a)
        a = F.layer_norm(x, (384,), eps=1e-6) * (1+sc2) + sh2
        x = x + ga2*w.apply(f'{i}.fc2', F.gelu(w.apply(f'{i}.fc1', a), approximate='tanh'))
        checkpoints[f'block{i:02}'] = x.clone()
    shift, scale = w.apply('final.mod', F.silu(c)).chunk(2, -1)
    result = w.apply('final.out', F.layer_norm(x, (384,), eps=1e-6)*(1+scale)+shift)
    checkpoints['denoiser'] = result
    # One deterministic DDIM update, eta=0, using a fixed linear beta schedule.
    alpha = torch.cumprod(1-torch.linspace(.0001, .02, 1000), 0)
    at, ap = alpha[t], alpha[max(t-1, 0)]
    eps = unpatch(result)[:, :4]
    x0 = (image-torch.sqrt(1-at)*eps)/torch.sqrt(at)
    checkpoints['ddim'] = patches(torch.sqrt(ap)*x0 + torch.sqrt(1-ap)*eps)
    return checkpoints


class Step:
    def __init__(self):
        self.g = MultiDiGraph()
        timing = os.environ.get('MODEL_COMPUTE_TIMING', 'unlimited')
        if timing not in ('unlimited', 'tile'):
            raise ValueError('MODEL_COMPUTE_TIMING must be unlimited or tile')
        self.g.graph['compute_timing'] = dict(mode=timing,
            gemm_flops_per_cycle=8192 if timing == 'tile' else 1000000000,
            other_ops_per_cycle=256 if timing == 'tile' else 1000000000)

    def compute_bandwidth(self, fn):
        timing = self.g.graph['compute_timing']
        return timing['gemm_flops_per_cycle' if isinstance(fn, mf.Matmul)
                      else 'other_ops_per_cycle']

    def load(self, x):
        x = x.detach().float().reshape(1, -1) if x.ndim < 2 else x.detach().float()
        return LinearOffChipLoad(x.contiguous(), stride=(1, 1), out_shape_tiled=(1, 1),
                                 tile_row=x.shape[0], tile_col=x.shape[1], par_dispatch=2048)

    def u(self, fn, x):
        return UnaryMap(self.g, x, fn, write_back_mu=False, compute_bw=self.compute_bandwidth(fn))

    def b(self, fn, a, b):
        return BinaryMap(self.g, a, b, fn, write_back_mu=False, compute_bw=self.compute_bandwidth(fn))

    def add(self, a, b): return self.b(mf.Add(), a, b)
    def mul(self, a, b): return self.b(mf.Mul(), a, b)
    def scale(self, a, c): return self.u(mf.MulImmediate(float(c)), a)
    def offset(self, a, c): return self.u(mf.AddImmediate(float(c)), a)
    def mm(self, a, b, transpose=False): return self.b(mf.Matmul(transpose), a, b)

    def linear(self, w, name, x, rows=None):
        weight, bias = w.params[name+'.w'], w.params[name+'.b']
        if rows is not None:
            weight, bias = weight[rows], bias[rows]
        return self.add(self.mm(x, self.load(weight), True), self.load(bias))

    def norm(self, x):
        mean = self.scale(self.u(mf.RowWiseSum(), x), 1/384)
        centered = self.b(mf.Sub(), x, mean)
        var = self.scale(self.u(mf.RowWiseSum(), self.mul(centered, centered)), 1/384)
        return self.mul(centered, self.u(mf.Rsqrt(), self.offset(var, 1e-6)))

    def gelu(self, x):
        # tanh(z)=2*sigmoid(2*z)-1 avoids exp(+large) overflow.
        cube = self.mul(self.mul(x, x), x)
        z = self.scale(self.add(x, self.scale(cube, .044715)), math.sqrt(2/math.pi))
        exp = self.u(mf.Exp(), self.scale(z, -2))
        sigmoid = self.b(mf.Div(), self.load(torch.ones(1, 1)), self.offset(exp, 1))
        # .5*x*(1+tanh(z)) = x*sigmoid(2*z).
        return self.mul(x, sigmoid)

    def softmax(self, x):
        x = self.b(mf.Sub(), x, self.u(mf.RowWiseMax(), x))
        e = self.u(mf.Exp(), x)
        return self.b(mf.Div(), e, self.u(mf.RowWiseSum(), e))

    def store(self, name, x):
        OffChipStore(self.g, x, par_dispatch=2048, store_file_name=name)


def build(w, image, t, label):
    s = Step()
    te, pos = constants(t)
    inp = s.load(patches(image))  # Pure input layout packing, no neural computation.
    x = s.add(s.linear(w, 'patch', inp), s.load(pos))
    c = s.add(s.linear(w, 'time1', s.u(mf.Silu(), s.linear(w, 'time0', s.load(te)))),
              s.load(w.params['labels'][label:label+1]))
    s.store('embedding', x)
    s.store('conditioning', c)
    activated_c = s.u(mf.Silu(), c)
    for i in range(12):
        mod = [s.linear(w, f'{i}.mod', activated_c, slice(j*384, (j+1)*384)) for j in range(6)]
        sh1, sc1, ga1, sh2, sc2, ga2 = mod
        a = s.add(s.mul(s.norm(x), s.offset(sc1, 1)), sh1)
        # Split the learned projections by head, then sum each head's contribution
        # to the output projection. This avoids runtime tensor slicing/concatenation.
        heads = []
        for h in range(6):
            q, k, v = [s.linear(w, f'{i}.qkv', a, slice(j*384+h*64, j*384+(h+1)*64))
                       for j in range(3)]
            attention = s.softmax(s.scale(s.mm(q, k, True), 1/8))
            head = s.mm(attention, v)
            heads.append(s.mm(head, s.load(w.params[f'{i}.proj.w'][:, h*64:(h+1)*64]), True))
        attn = heads[0]
        for head in heads[1:]:
            attn = s.add(attn, head)
        attn = s.add(attn, s.load(w.params[f'{i}.proj.b']))
        x = s.add(x, s.mul(ga1, attn))
        a = s.add(s.mul(s.norm(x), s.offset(sc2, 1)), sh2)
        a = s.linear(w, f'{i}.fc2', s.gelu(s.linear(w, f'{i}.fc1', a)))
        x = s.add(x, s.mul(ga2, a))
        s.store(f'block{i:02}', x)
    shift, scale = [s.linear(w, 'final.mod', activated_c, slice(j*384, (j+1)*384)) for j in range(2)]
    y = s.linear(w, 'final.out', s.add(s.mul(s.norm(x), s.offset(scale, 1)), shift))
    s.store('denoiser', y)
    # Constant gather/permutation from [pixel,8 channels] to [4 channels,pixel].
    selector = torch.zeros(512, 256)
    for channel in range(4):
        for pixel in range(64):
            selector[pixel*8+channel, channel*64+pixel] = 1
    eps = s.mm(y, s.load(selector))
    alpha = torch.cumprod(1-torch.linspace(.0001, .02, 1000), 0)
    at, ap = float(alpha[t]), float(alpha[max(t-1, 0)])
    x0 = s.scale(s.b(mf.Sub(), inp, s.scale(eps, math.sqrt(1-at))), 1/math.sqrt(at))
    s.store('ddim', s.add(s.scale(x0, math.sqrt(ap)), s.scale(eps, math.sqrt(1-ap))))
    return infer_broadcast(s.g)


def audit():
    from proto import func_pb2
    fields = sorted(func_pb2.ElemtoElemFunc.DESCRIPTOR.fields_by_name)
    source_fields = (ROOT/'step_tl/step_perf_ir/proto/func.proto').read_text()
    supported = (hasattr(mf, 'Softplus') and hasattr(mf, 'Log')
                 and 'softplus' in fields and 'log' in fields)
    return {'mamba_model': 'state-spaces/mamba-130m',
            'status': ('native log/softplus vocabulary available; see mamba.py for model validation'
                       if supported else 'blocked on native softplus/log support; full model not simulated'),
            'map_functions': fields,
            'python_softplus': hasattr(mf, 'Softplus'), 'python_log': hasattr(mf, 'Log'),
            'proto_softplus': 'softplus' in source_fields.lower(),
            'proto_log': 'message Log ' in source_fields,
            'note': ('Native operators added after the initial feasibility audit. ' if supported else
                     'Missing native exact lowering, not a proof that approximation is impossible. ')+
                    'Scan supports the affine recurrence with Mul then Add. '
                    'No host-precomputed input-dependent delta or softplus approximation used.'}


def run(args):
    torch.set_num_threads(1)
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    os.chdir(out)
    (out/'mamba-audit.json').write_text(json.dumps(audit(), indent=2)+'\n')
    w = Weights(args.seed)
    image = torch.randn(1, 4, 32, 32)
    expected = reference(w, image, args.timestep, args.label)
    for name, value in expected.items():
        np.save('reference_'+name+'.npy', value.numpy())
        # A repeated run must never validate outputs left by an earlier run.
        for suffix in ('.npy', '.json'):
            Path(name+suffix).unlink(missing_ok=True)
    Path('results.json').unlink(missing_ok=True)
    graph = build(w, image, args.timestep, args.label)
    with open('serialization.log', 'w') as log, contextlib.redirect_stdout(log):
        serialize(graph, 'dit_s8.pb', True)
    metadata = {'model': 'DiT-S/8', 'parameters': w.count, 'seed': args.seed,
                'timestep': args.timestep, 'label': args.label, 'nodes': len(graph),
                'functional_sim': True, 'mock_bf16': False, 'pretrained': False,
                'atol': 2e-5, 'rtol': 2e-4,
                'scope': 'full 12-layer denoiser and one deterministic DDIM update',
                'specialization': 'fixed timestep and class; sine/cosine and label lookup loaded as constants; '
                                  'input/output patch layout packed on host; all learned computation in STeP'}
    binary = Path(step_perf.step_perf.__file__).resolve()
    metadata.update(simulator_binary=str(binary), simulator_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                    pid=os.getpid(), operators=dict(Counter(type(n).__name__ for n in graph)),
                    probe_sha256=hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                    graph_sha256=hashlib.sha256(Path('dit_s8.pb').read_bytes()).hexdigest(),
                    torch_version=torch.__version__, numpy_version=np.__version__,
                    memory_timing='8192-byte transactions, dispatch=2048, compute_bw=1e9; functional probe only; not performance validation')
    (out/'run.json').write_text(json.dumps(metadata, indent=2)+'\n')
    print(json.dumps(metadata), flush=True)
    before = time.monotonic()
    result = step_perf.run_graph('dit_s8.pb', False, HBMConfig(8192, 48, 1, 1, 256, 1),
                                 SimConfig(channel_depth=2, functional_sim=True, mock_bf16=False), None)
    checks = {}
    for name, ref in expected.items():
        actual = np.load(name+'.npy').reshape(ref.shape)
        gold = ref.numpy()
        checks[name] = {'shape': list(actual.shape), 'finite': bool(np.isfinite(actual).all()),
                        'max_abs_error': float(np.max(np.abs(actual-gold))),
                        'rmse': float(np.sqrt(np.mean((actual-gold)**2))),
                        'reference_max_abs': float(np.max(np.abs(gold))),
                        'passed': bool(np.allclose(actual, gold, atol=2e-5, rtol=2e-4))}
    metadata.update(simulator_result=list(result), elapsed_s=time.monotonic()-before, checks=checks)
    metadata['passed'] = bool(result[0]) and all(c['passed'] and c['finite'] for c in checks.values())
    (out/'results.json').write_text(json.dumps(metadata, indent=2)+'\n')
    print(json.dumps(metadata, indent=2), flush=True)
    if not metadata['passed']:
        raise AssertionError('Numerical functional simulation failed')


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('--out', default=str(ROOT/'artifacts/mamba-dit-semantics/seed42'))
    p.add_argument('--seed', type=int, default=42)
    p.add_argument('--timestep', type=int, default=137)
    p.add_argument('--label', type=int, default=7)
    args = p.parse_args()
    if not 1 <= args.timestep <= 999 or not 0 <= args.label <= 1000:
        p.error('timestep must be 1..999; label must be 0..1000')
    run(args)
