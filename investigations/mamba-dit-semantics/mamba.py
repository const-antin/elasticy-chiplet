"""Full-width/depth Mamba-130M functional probe using native STeP Softplus.

Batch 1, fixed finite sequence; recurrent steps are statically unrolled. All
input-dependent neural computation (including embedding) executes in STeP.
Weights are synthetic; this is numerical equivalence, not pretrained quality.
"""
import argparse
import contextlib
import hashlib
import json
import math
import os
from pathlib import Path
import time
from collections import Counter

import probe as dit
from probe import torch, np, F, mf, infer_broadcast, serialize, step_perf, HBMConfig, SimConfig

WIDTH, INNER, STATE, RANK, VOCAB, DEPTH = 768, 1536, 16, 48, 50280, 24


class Weights:
    def __init__(self, seed):
        torch.manual_seed(seed)
        self.params = {'embedding': torch.randn(VOCAB, WIDTH)*.2,
                       'norm_final': 1+torch.randn(WIDTH)*.02}
        for i in range(DEPTH):
            prefix = str(i)
            p = self.params
            p[prefix+'.norm'] = 1+torch.randn(WIDTH)*.02
            p[prefix+'.in.w'] = torch.randn(2*INNER, WIDTH)*(.7/math.sqrt(WIDTH))
            p[prefix+'.conv.w'] = torch.randn(INNER, 1, 4)*.3
            p[prefix+'.conv.b'] = torch.randn(INNER)*.05
            p[prefix+'.x.w'] = torch.randn(RANK+2*STATE, INNER)*(.7/math.sqrt(INNER))
            p[prefix+'.dt.w'] = torch.randn(INNER, RANK)/math.sqrt(RANK)
            p[prefix+'.dt.b'] = -3+torch.randn(INNER)*.2
            p[prefix+'.A_log'] = torch.arange(1, STATE+1).float().log()[None].repeat(INNER, 1)
            p[prefix+'.D'] = torch.ones(INNER)
            p[prefix+'.out.w'] = torch.randn(WIDTH, INNER)*(.7/math.sqrt(INNER))

    @property
    def count(self):
        return sum(x.numel() for x in self.params.values())


@torch.no_grad()
def reference(w, tokens):
    # Keep the exact float32 parameter values, but evaluate in float64 so the
    # reference does not accumulate its own 24-layer float32 rounding error.
    p = {name: value.double() for name, value in w.params.items()}
    x = F.embedding(tokens, p['embedding'])
    checks = {'embedding': x.clone()}
    for i in range(DEPTH):
        k = str(i)+'.'
        normalized = F.rms_norm(x, (WIDTH,), p[k+'norm'], eps=1e-5)
        u, z = F.linear(normalized, p[k+'in.w']).chunk(2, -1)
        u = F.silu(F.conv1d(u.T[None], p[k+'conv.w'], p[k+'conv.b'],
                           padding=3, groups=INNER)[0, :, :len(tokens)].T)
        low_dt, b, c = F.linear(u, p[k+'x.w']).split([RANK, STATE, STATE], -1)
        delta = F.softplus(F.linear(low_dt, p[k+'dt.w'], p[k+'dt.b']))
        a = -torch.exp(p[k+'A_log'])
        state = torch.zeros(INNER, STATE, dtype=torch.float64)
        ys = []
        for t in range(len(tokens)):
            da = torch.exp(torch.einsum('d,dn->dn', delta[t], a))
            dbu = torch.einsum('d,n,d->dn', delta[t], b[t], u[t])
            state = da*state + dbu
            ys.append(torch.einsum('dn,n->d', state, c[t]) + p[k+'D']*u[t])
            if i == 0:
                checks[f'first_state{t:02}'] = state.T.contiguous().clone()
        y = torch.stack(ys)*F.silu(z)
        x = x + F.linear(y, p[k+'out.w'])
        checks[f'block{i:02}'] = x.clone()
        checks[f'state{i:02}'] = state.T.contiguous().clone()
        if i == 0:
            checks['first_delta'] = delta.clone()
    x = F.rms_norm(x, (WIDTH,), p['norm_final'], eps=1e-5)
    checks['norm_final'] = x
    checks['logits'] = F.linear(x, p['embedding'])  # Tied LM head.
    return checks


class Step(dit.Step):
    def __init__(self, weights):
        super().__init__()
        self.weights = weights
        self.cache = {}

    def param(self, name, rows=None, transpose=False):
        key = (name, None if rows is None else (rows.start, rows.stop, rows.step), transpose)
        if key not in self.cache:
            value = self.weights.params[name]
            if rows is not None:
                value = value[rows]
            if transpose:
                value = value.T
            self.cache[key] = self.load(value)
        return self.cache[key]

    def project(self, name, x, rows=None):
        return self.mm(x, self.param(name, rows), True)

    def rms(self, x, name):
        var = self.scale(self.u(mf.RowWiseSum(), self.mul(x, x)), 1/WIDTH)
        norm = self.mul(x, self.u(mf.Rsqrt(), self.offset(var, 1e-5)))
        return self.mul(norm, self.param(name))


def build(w, tokens):
    s = Step(w)
    length = len(tokens)
    # One-hot input is only a lossless encoding of token IDs; the embedding
    # weight lookup is a Matmul executed by STeP, not a host-computed activation.
    ids = s.load(F.one_hot(tokens, VOCAB).float())
    embedding = s.param('embedding')
    x = s.mm(ids, embedding)
    s.store('embedding', x)
    select = [s.load(torch.eye(length)[t:t+1]) for t in range(length)]
    scatter = [s.load(torch.eye(length)[:, t:t+1]) for t in range(length)]
    sum_states = s.load(torch.ones(1, STATE))
    zero_state = s.load(torch.zeros(STATE, INNER))
    shifts = []
    for lag in range(4):
        shift = torch.zeros(length, length)
        for t in range(lag, length):
            shift[t, t-lag] = 1
        shifts.append(s.load(shift))
    for i in range(DEPTH):
        k = str(i)+'.'
        normalized = s.rms(x, k+'norm')
        u = s.project(k+'in.w', normalized, slice(0, INNER))
        z = s.u(mf.Silu(), s.project(k+'in.w', normalized, slice(INNER, 2*INNER)))
        terms = [s.mul(s.mm(shifts[lag], u), s.load(w.params[k+'conv.w'][:, 0, 3-lag]))
                 for lag in range(4)]
        conv = terms[0]
        for term in terms[1:]:
            conv = s.add(conv, term)
        u = s.u(mf.Silu(), s.add(conv, s.param(k+'conv.b')))
        low_dt = s.project(k+'x.w', u, slice(0, RANK))
        delta = s.u(mf.Softplus(), s.add(s.project(k+'dt.w', low_dt), s.param(k+'dt.b')))
        # State stored [N,D] so all per-step broadcasts use existing tile axes.
        a = s.scale(s.u(mf.Exp(), s.param(k+'A_log', transpose=True)), -1)
        bw = s.param(k+'x.w', slice(RANK, RANK+STATE))
        cw = s.param(k+'x.w', slice(RANK+STATE, RANK+2*STATE))
        state = zero_state
        outputs = []
        for t in range(length):
            ut = s.mm(select[t], u)
            dt = s.mm(select[t], delta)
            bt, ct = s.mm(bw, ut, True), s.mm(cw, ut, True)
            da = s.u(mf.Exp(), s.mul(a, dt))
            dbu = s.mul(s.mul(bt, dt), ut)
            state = s.add(s.mul(da, state), dbu)
            yt = s.add(s.mm(sum_states, s.mul(state, ct)), s.mul(s.param(k+'D'), ut))
            yt = s.mul(yt, s.mm(select[t], z))
            outputs.append(s.mm(scatter[t], yt))
            if i == 0:
                s.store(f'first_state{t:02}', state)
        y = outputs[0]
        for item in outputs[1:]:
            y = s.add(y, item)
        x = s.add(x, s.project(k+'out.w', y))
        s.store(f'block{i:02}', x)
        s.store(f'state{i:02}', state)
        if i == 0:
            s.store('first_delta', delta)
    x = s.rms(x, 'norm_final')
    s.store('norm_final', x)
    s.store('logits', s.mm(x, embedding, True))
    return infer_broadcast(s.g)


def run(args):
    torch.set_num_threads(1)
    out = Path(args.out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    os.chdir(out)
    w = Weights(args.seed)
    tokens = torch.randint(VOCAB, (args.length,))
    expected = reference(w, tokens)
    for name, value in expected.items():
        np.save('reference_'+name+'.npy', value.numpy())
        for suffix in ('.npy', '.json'):
            Path(name+suffix).unlink(missing_ok=True)
    Path('results.json').unlink(missing_ok=True)
    graph = build(w, tokens)
    with open('serialization.log', 'w') as log, contextlib.redirect_stdout(log):
        serialize(graph, 'mamba130m.pb', True)
    binary = Path(step_perf.step_perf.__file__).resolve()
    metadata = {'model': 'Mamba-130M', 'parameters': w.count, 'seed': args.seed,
                'length': args.length, 'tokens': tokens.tolist(), 'nodes': len(graph),
                'operators': dict(Counter(type(n).__name__ for n in graph)),
                'functional_sim': True, 'mock_bf16': False, 'pretrained': False,
                'reference_dtype': 'float64 (exactly cast float32 parameters)',
                'atol': 2e-5, 'rtol': 2e-4,
                'scope': '24 full-width layers, causal convolution, native softplus, '
                         'all recurrent steps, final RMSNorm and full tied LM head',
                'specialization': 'batch 1, static sequence length, unrolled state recurrence; '
                                  'token IDs encoded as one-hot; all learned computation in STeP',
                'simulator_binary': str(binary),
                'simulator_sha256': hashlib.sha256(binary.read_bytes()).hexdigest(),
                'probe_sha256': hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
                'graph_sha256': hashlib.sha256(Path('mamba130m.pb').read_bytes()).hexdigest(),
                'torch_version': torch.__version__, 'pid': os.getpid(),
                'timing': '8192-byte transactions, dispatch=2048, compute_bw=1e9; not hardware performance'}
    Path('run.json').write_text(json.dumps(metadata, indent=2)+'\n')
    print(json.dumps(metadata), flush=True)
    start = time.monotonic()
    result = step_perf.run_graph('mamba130m.pb', False, HBMConfig(8192, 48, 1, 1, 256, 1),
                                 SimConfig(2, True, False), None)
    checks = {}
    for name, ref in expected.items():
        got = np.load(name+'.npy').reshape(ref.shape)
        gold = ref.numpy()
        checks[name] = {'shape': list(got.shape), 'finite': bool(np.isfinite(got).all()),
                        'max_abs_error': float(np.max(np.abs(got-gold))),
                        'rmse': float(np.sqrt(np.mean((got-gold)**2))),
                        'reference_max_abs': float(np.max(np.abs(gold))),
                        'passed': bool(np.allclose(got, gold, atol=2e-5, rtol=2e-4))}
    metadata.update(simulator_result=list(result), elapsed_s=time.monotonic()-start, checks=checks)
    metadata['passed'] = bool(result[0]) and all(c['passed'] and c['finite'] for c in checks.values())
    Path('results.json').write_text(json.dumps(metadata, indent=2)+'\n')
    print(json.dumps(metadata, indent=2), flush=True)
    if not metadata['passed']:
        raise AssertionError('Mamba numerical functional simulation failed')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--out', default=str(dit.ROOT/'artifacts/mamba-dit-semantics/mamba-seed42'))
    parser.add_argument('--seed', type=int, default=42)
    parser.add_argument('--length', type=int, default=8)
    args = parser.parse_args()
    if args.length < 1:
        parser.error('length must be positive')
    run(args)
