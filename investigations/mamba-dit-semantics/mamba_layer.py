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


def make_inputs(length, seed, *, hidden_size=WIDTH, inner_size=INNER,
                state_size=STATE, dt_rank=RANK):
    WIDTH, INNER, STATE, RANK = hidden_size, inner_size, state_size, dt_rank
    if any(type(v) is not int or v <= 0 for v in (WIDTH, INNER, STATE, RANK)):
        raise ValueError('Architecture dimensions must be positive integers')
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
    WIDTH, INNER = x.shape[-1], p['D'].numel()
    STATE, RANK = p['A_log'].shape[1], p['dt.w'].shape[1]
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
        checks[f'state{t:02}'] = state.contiguous().clone()
    y = torch.stack(ys)
    checks['y'] = y
    checks['output'] = x+F.linear(y, p['out.w'])
    return checks


def build(p, hidden, tensor_parallel=1, schedule='coarse'):
    WIDTH, INNER = hidden.shape[-1], p['D'].numel()
    STATE, RANK = p['A_log'].shape[1], p['dt.w'].shape[1]
    if schedule not in {'coarse', 'token', 'scan'}:
        raise ValueError("schedule must be coarse, token or scan")
    s = PhasedStep(tensor_parallel=tensor_parallel)
    s.begin(1, 'input_conv_delta')
    length = len(hidden)
    x = s.load(hidden)
    var = s.scale(s.u(mf.RowWiseSum(), s.mul(x, x)), 1/WIDTH)
    normalized = s.mul(s.mul(s.materialize(x), s.u(mf.Rsqrt(), s.offset(var, 1e-5))), s.load(p['norm']))
    # Keep token-dependent expanded tensors [INNER,length] so every token
    # selection is A @ B^T; no upstream transpose through activation maps.
    u_t = s.mm(s.load(p['in.w'][:INNER]), normalized, True)
    z_t = s.u(mf.Silu(), s.mm(s.load(p['in.w'][INNER:]), normalized, True))
    if schedule in {'token', 'scan'}:
        values = s.handoff(dict(residual=x, u=u_t, z=z_t), 2, 'causal_convolution')
        x, u_t, z_t = (values[k] for k in ('residual', 'u', 'z'))
    terms = []
    for lag in range(4):
        shift = torch.zeros(length, length)
        for t in range(lag, length):
            shift[t, t-lag] = 1
        terms.append(s.mul(s.mm(u_t, s.load(shift), True),
                           s.load(p['conv.w'][:, 0, 3-lag, None])))
    conv = terms[0]
    for term in terms[1:]:
        conv = s.add(conv, term)
    u_t = s.u(mf.Silu(), s.add(conv, s.load(p['conv.b'][:, None])))
    if schedule in {'token', 'scan'}:
        values = s.handoff(dict(residual=x, u=u_t, z=z_t), 3, 'delta_projection')
        x, u_t, z_t = (values[k] for k in ('residual', 'u', 'z'))
    identity = s.load(torch.eye(length))
    u = s.mm(identity, u_t, True)
    low_dt = s.mm(u, s.load(p['x.w'][:RANK]), True)
    delta_t = s.u(mf.Softplus(), s.add(s.mm(s.load(p['dt.w']), low_dt, True),
                                     s.load(p['dt.b'][:, None])))
    s.store('u', u)
    s.store('z', s.mm(identity, z_t, True))
    s.store('delta', s.mm(identity, delta_t, True))
    recurrent_inputs = dict(residual=x, u=u_t, z=z_t, delta=delta_t)
    if schedule == 'scan':
        # B/C are input-dependent projections, not recurrent state. Compute
        # the complete token block beside delta so the Scan phase has no
        # wide projection reduction reconverging with its state update.
        recurrent_inputs['b'] = s.mm(s.load(p['x.w'][RANK:RANK+STATE]), u, True)
        recurrent_inputs['c'] = s.mm(s.load(p['x.w'][RANK+STATE:]), u, True)
    values = s.handoff(recurrent_inputs,
                       4 if schedule in {'token', 'scan'} else 2, 'selective_recurrence')
    x, u_t, z_t, delta_t = (values[k] for k in ('residual', 'u', 'z', 'delta'))
    if schedule == 'scan':
        from mamba_scan import recurrence
        y_t = recurrence(s, p, u_t, z_t, delta_t, values['b'], values['c'], length, INNER, STATE)
    elif schedule == 'token':
        state = s.load(torch.zeros(INNER, STATE))
        y_t = None
        for t in range(length):
            if t:
                values = s.handoff(dict(residual=x, u=u_t, z=z_t, delta=delta_t,
                                        state=state, accumulated_y=y_t),
                                   t+4, f'recurrence_token_{t}')
                x, u_t, z_t, delta_t, state, y_t = (
                    values[k] for k in ('residual', 'u', 'z', 'delta', 'state', 'accumulated_y'))
            # Reload constants locally; only live activations cross a phase cut.
            select = s.load(torch.eye(length)[t:t+1])
            scatter = s.load(torch.eye(length)[:, t:t+1])
            a = s.scale(s.u(mf.Exp(), s.load(p['A_log'])), -1)
            bw = s.load(p['x.w'][RANK:RANK+STATE])
            cw = s.load(p['x.w'][RANK+STATE:])
            skip = s.load(p['D'][:, None])
            ut = s.mm(select, u_t, True)
            u_col, dt_col = s.mm(u_t, select, True), s.mm(delta_t, select, True)
            b_col, c_row = s.mm(bw, ut, True), s.mm(ut, cw, True)
            da = s.u(mf.Exp(), s.mul(a, dt_col))
            dbu = s.mm(s.mul(dt_col, u_col), b_col, True)
            state = s.add(s.mul(da, state), dbu)
            reduced = s.u(mf.RowWiseSum(), s.mul(state, c_row))
            y_col = s.mul(s.add(reduced, s.mul(skip, u_col)), s.mm(z_t, select, True))
            part = s.mm(y_col, scatter, True)
            y_t = part if y_t is None else s.add(y_t, part)
            s.store(f'state{t:02}', state)
    else:
        select = [s.load(torch.eye(length)[t:t+1]) for t in range(length)]
        scatter = [s.load(torch.eye(length)[:, t:t+1]) for t in range(length)]
        state = s.load(torch.zeros(INNER, STATE))
        a = s.scale(s.u(mf.Exp(), s.load(p['A_log'])), -1)
        bw, cw = s.load(p['x.w'][RANK:RANK+STATE]), s.load(p['x.w'][RANK+STATE:])
        skip = s.load(p['D'][:, None])
        outputs = []
        for t in range(length):
            ut = s.mm(select[t], u_t, True)  # [1,INNER]
            u_col, dt_col = s.mm(u_t, select[t], True), s.mm(delta_t, select[t], True)
            b_col, c_row = s.mm(bw, ut, True), s.mm(ut, cw, True)
            da = s.u(mf.Exp(), s.mul(a, dt_col))
            # Outer product avoids unsupported two-axis elementwise broadcasting.
            dbu = s.mm(s.mul(dt_col, u_col), b_col, True)
            state = s.add(s.mul(da, state), dbu)
            reduced = s.u(mf.RowWiseSum(), s.mul(state, c_row))
            y_col = s.mul(s.add(reduced, s.mul(skip, u_col)), s.mm(z_t, select[t], True))
            outputs.append(s.mm(y_col, scatter[t], True))  # [INNER,length]
            s.store(f'state{t:02}', state)
        y_t = outputs[0]
        for item in outputs[1:]:
            y_t = s.add(y_t, item)
    y = s.mm(s.load(torch.eye(length)), y_t, True)
    s.store('y', y)
    values = s.handoff(dict(residual=x, y=y), 5 if schedule == 'scan' else length+4 if schedule == 'token' else 3, 'output_residual')
    s.store('output', s.add(values['residual'], s.mm(values['y'], s.load(p['out.w']), True)))
    return infer_broadcast(s.g)


def run(out, length=8, seed=42, tensor_parallel=1, schedule='coarse', *,
        hidden_size=WIDTH, inner_size=INNER, state_size=STATE, dt_rank=RANK):
    WIDTH, INNER, STATE, RANK = hidden_size, inner_size, state_size, dt_rank
    torch.set_num_threads(1)
    p, hidden = make_inputs(length, seed, hidden_size=WIDTH, inner_size=INNER,
                            state_size=STATE, dt_rank=RANK)
    expected = reference(p, hidden)
    if schedule == 'scan':
        states = torch.stack([expected.pop(f'state{t:02}') for t in range(length)])
        expected['states'] = states
        expected['prior_states'] = torch.cat([torch.zeros_like(states[:1]), states[:-1]])
    graph = build(p, hidden, tensor_parallel=tensor_parallel, schedule=schedule)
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
        report = dict(model='Mamba single mixer layer', layers=1, length=length, batch_size=1,
                      published_dimensions=(WIDTH, INNER, STATE, RANK) == (768, 1536, 16, 48),
                      hidden_size=WIDTH, inner_size=INNER, state_size=STATE, dt_rank=RANK,
                      dtype='float32', reference_dtype='float64', seed=seed, pretrained=False,
                      parameters=sum(v.numel() for v in p.values()), nodes=len(graph),
                      functional_sim=True, mock_bf16=False, atol=2e-5, rtol=2e-4,
                      phase_boundaries=phases, tensor_parallel=tensor_parallel, schedule=schedule,
                      tensor_parallel_gemms=graph.graph['tensor_parallel_gemms'], performance_validated=False,
                      simulator_binary=str(binary), simulator_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                      graph_sha256=hashlib.sha256(Path('mamba_layer.pb').read_bytes()).hexdigest(),
                      source_sha256={name: hashlib.sha256((Path(__file__).parent/name).read_bytes()).hexdigest()
                                     for name in ('mamba_layer.py', 'phase_support.py', 'probe.py', 'mamba_scan.py')})
        Path('run.json').write_text(json.dumps(report, indent=2)+'\n')
        before = time.monotonic()
        result = step_perf.run_graph('mamba_layer.pb', False, HBMConfig(8192, 48, 1, 1, 256, 1),
                                    SimConfig(2, True, False), None)
        if not result[0]:
            raise AssertionError(f'Simulator failed; see {out}')
        checks = {}
        for name, ref in expected.items():
            got, gold = np.load(name+'.npy').reshape(ref.shape), ref.numpy()
            if schedule == 'scan' and name in ('states', 'prior_states'):
                # OffChipStore concatenates the innermost stream axis along
                # tile columns: [inner, length * state], not token-major.
                got = got.reshape(ref.shape[1], length, ref.shape[2]).transpose(1, 0, 2)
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
    parser.add_argument('--schedule', choices=['coarse', 'token', 'scan'], default='coarse')
    parser.add_argument('--tensor-parallel', type=int, default=1)
    parser.add_argument('--seed', type=int, default=42)
    for name, default in [('hidden-size', WIDTH), ('inner-size', INNER),
                          ('state-size', STATE), ('dt-rank', RANK)]:
        parser.add_argument('--'+name, type=int, default=default)
    parser.add_argument('--out', default=str(ROOT/'artifacts/mamba-dit-semantics/mamba-layer-phased'))
    args = parser.parse_args()
    print(json.dumps(run(args.out, args.length, args.seed, args.tensor_parallel, args.schedule,
                         hidden_size=args.hidden_size, inner_size=args.inner_size,
                         state_size=args.state_size, dt_rank=args.dt_rank), indent=2))
