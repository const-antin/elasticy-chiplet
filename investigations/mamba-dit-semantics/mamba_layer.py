"""A single Mamba-130M mixer layer with explicit small-payload phase cuts.

Input/output: [length, 768], batch one, zero initial recurrent/conv state.
Synthetic weights; matches the equations in mamba.py without embeddings/LM head.
"""
import argparse
import contextlib
import hashlib
import json
import math
import os
from pathlib import Path
import time
import torch
import torch.nn.functional as F
import numpy as np
from probe import mf, infer_broadcast, serialize, step_perf, HBMConfig, SimConfig, ROOT
from phase_support import PhasedStep, phase_report

WIDTH, INNER, STATE, RANK = 768, 1536, 16, 48


def make_inputs(length, seed):
    if type(length) is not int or length <= 0:
        raise ValueError('length must be a positive integer')
    g = torch.Generator().manual_seed(seed)
    def rand(*shape): return torch.randn(*shape, generator=g)
    p = {'norm': 1+rand(WIDTH)*.02,
         'in.w': rand(2*INNER, WIDTH)*(.7/math.sqrt(WIDTH)),
         'conv.w': rand(INNER, 1, 4)*.3, 'conv.b': rand(INNER)*.05,
         'x.w': rand(RANK+2*STATE, INNER)*(.7/math.sqrt(INNER)),
         'dt.w': rand(INNER, RANK)/math.sqrt(RANK), 'dt.b': -3+rand(INNER)*.2,
         'A_log': torch.arange(1, STATE+1).float().log()[None].repeat(INNER, 1),
         'D': torch.ones(INNER), 'out.w': rand(WIDTH, INNER)*(.7/math.sqrt(INNER))}
    return p, rand(length, WIDTH)*.2


@torch.no_grad()
def reference(p, x):
    # Independent native PyTorch equations in float64, exact-cast float32 inputs.
    p = {k: v.double() for k, v in p.items()}
    x = x.double()
    normalized = F.rms_norm(x, (WIDTH,), p['norm'], eps=1e-5)
    u, z = F.linear(normalized, p['in.w']).chunk(2, -1)
    u = F.silu(F.conv1d(u.T[None], p['conv.w'], p['conv.b'], padding=3, groups=INNER)[0, :, :len(x)].T)
    z = F.silu(z)
    low_dt, b, c = F.linear(u, p['x.w']).split([RANK, STATE, STATE], -1)
    delta = F.softplus(F.linear(low_dt, p['dt.w'], p['dt.b']))
    a = -torch.exp(p['A_log'])
    state = torch.zeros(INNER, STATE, dtype=torch.float64)
    checks = dict(u=u, z=z, delta=delta)
    ys = []
    for t in range(len(x)):
        da = torch.exp(delta[t, :, None]*a)
        state = da*state + delta[t, :, None]*b[t, None, :]*u[t, :, None]
        ys.append((torch.einsum('dn,n->d', state, c[t])+p['D']*u[t])*z[t])
        checks[f'state{t:02}'] = state.T.contiguous().clone()
    y = torch.stack(ys)
    checks['y'] = y
    checks['output'] = x+F.linear(y, p['out.w'])
    return checks


def build(p, hidden):
    s = PhasedStep()
    s.begin(1, 'input_conv_delta')
    length = len(hidden)
    x = s.load(hidden)
    var = s.scale(s.u(mf.RowWiseSum(), s.mul(x, x)), 1/WIDTH)
    normalized = s.mul(s.mul(x, s.u(mf.Rsqrt(), s.offset(var, 1e-5))), s.load(p['norm']))
    u = s.mm(normalized, s.load(p['in.w'][:INNER]), True)
    z = s.u(mf.Silu(), s.mm(normalized, s.load(p['in.w'][INNER:]), True))
    terms = []
    for lag in range(4):
        shift = torch.zeros(length, length)
        for t in range(lag, length):
            shift[t, t-lag] = 1
        terms.append(s.mul(s.mm(s.load(shift), u), s.load(p['conv.w'][:, 0, 3-lag])))
    conv = terms[0]
    for term in terms[1:]:
        conv = s.add(conv, term)
    u = s.u(mf.Silu(), s.add(conv, s.load(p['conv.b'])))
    low_dt = s.mm(u, s.load(p['x.w'][:RANK]), True)
    delta = s.u(mf.Softplus(), s.add(s.mm(low_dt, s.load(p['dt.w']), True), s.load(p['dt.b'])))
    for name, value in dict(u=u, z=z, delta=delta).items():
        s.store(name, value)
    values = s.handoff(dict(residual=x, u=u, z=z, delta=delta), 2, 'selective_recurrence')
    x, u, z, delta = (values[k] for k in ('residual', 'u', 'z', 'delta'))
    # All recurrence constants/weights are loaded in this phase, not carried.
    select = [s.load(torch.eye(length)[t:t+1]) for t in range(length)]
    scatter = [s.load(torch.eye(length)[:, t:t+1]) for t in range(length)]
    sum_states = s.load(torch.ones(1, STATE))
    state = s.load(torch.zeros(STATE, INNER))
    a = s.scale(s.u(mf.Exp(), s.load(p['A_log'].T)), -1)
    bw, cw = s.load(p['x.w'][RANK:RANK+STATE]), s.load(p['x.w'][RANK+STATE:])
    skip = s.load(p['D'])
    outputs = []
    for t in range(length):
        ut, dt = s.mm(select[t], u), s.mm(select[t], delta)
        bt, ct = s.mm(bw, ut, True), s.mm(cw, ut, True)
        da = s.u(mf.Exp(), s.mul(a, dt))
        dbu = s.mul(s.mul(bt, dt), ut)
        state = s.add(s.mul(da, state), dbu)
        yt = s.mul(s.add(s.mm(sum_states, s.mul(state, ct)), s.mul(skip, ut)), s.mm(select[t], z))
        outputs.append(s.mm(scatter[t], yt))
        s.store(f'state{t:02}', state)
    y = outputs[0]
    for item in outputs[1:]:
        y = s.add(y, item)
    s.store('y', y)
    values = s.handoff(dict(residual=x, y=y), 3, 'output_residual')
    s.store('output', s.add(values['residual'], s.mm(values['y'], s.load(p['out.w']), True)))
    return infer_broadcast(s.g)


def run(out, length=8, seed=42):
    torch.set_num_threads(1)
    p, hidden = make_inputs(length, seed)
    expected = reference(p, hidden)
    graph = build(p, hidden)
    phases = phase_report(graph)
    out = Path(out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    previous = Path.cwd()
    try:
        os.chdir(out)
        Path('results.json').unlink(missing_ok=True)
        for name, ref in expected.items():
            np.save('reference_'+name+'.npy', ref.numpy())
            Path(name+'.npy').unlink(missing_ok=True)
        with open('serialization.log', 'w') as log, contextlib.redirect_stdout(log):
            serialize(graph, 'mamba_layer.pb', True, phases=graph.graph['phases'])
        binary = Path(step_perf.step_perf.__file__).resolve()
        report = dict(model='Mamba-130M single mixer layer', layers=1, length=length, batch_size=1,
                      hidden_size=WIDTH, inner_size=INNER, state_size=STATE, dt_rank=RANK,
                      dtype='float32', reference_dtype='float64', seed=seed, pretrained=False,
                      parameters=sum(v.numel() for v in p.values()), nodes=len(graph),
                      functional_sim=True, mock_bf16=False, atol=2e-5, rtol=2e-4,
                      phase_boundaries=phases, performance_validated=False,
                      simulator_binary=str(binary), simulator_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                      graph_sha256=hashlib.sha256(Path('mamba_layer.pb').read_bytes()).hexdigest(),
                      source_sha256={name: hashlib.sha256((Path(__file__).parent/name).read_bytes()).hexdigest()
                                     for name in ('mamba_layer.py', 'phase_support.py', 'probe.py')})
        Path('run.json').write_text(json.dumps(report, indent=2)+'\n')
        before = time.monotonic()
        result = step_perf.run_graph('mamba_layer.pb', False, HBMConfig(8192, 48, 1, 1, 256, 1),
                                    SimConfig(2, True, False), None)
        if not result[0]:
            raise AssertionError(f'Simulator failed; see {out}')
        checks = {}
        for name, ref in expected.items():
            got, gold = np.load(name+'.npy').reshape(ref.shape), ref.numpy()
            finite = bool(np.isfinite(got).all() and np.isfinite(gold).all())
            checks[name] = dict(shape=list(got.shape), max_abs_error=float(np.max(np.abs(got-gold))),
                                finite=finite, passed=finite and bool(np.allclose(got, gold, atol=2e-5, rtol=2e-4)))
        report.update(simulator_result=list(result), elapsed_s=time.monotonic()-before, checks=checks,
                      passed=all(x['passed'] for x in checks.values()))
        Path('results.json').write_text(json.dumps(report, indent=2)+'\n')
        if not report['passed']:
            raise AssertionError(f'Numerical comparison failed: {out}/results.json')
        return report
    finally:
        os.chdir(previous)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--length', type=int, default=8)
    parser.add_argument('--seed', type=int, default=42)
    parser.add_argument('--out', default=str(ROOT/'artifacts/mamba-dit-semantics/mamba-layer-phased'))
    args = parser.parse_args()
    print(json.dumps(run(args.out, args.length, args.seed), indent=2))
