"""CLI and reusable numerical simulation runner sharing config with the layer."""
import argparse
import contextlib
from dataclasses import asdict, fields, replace
import hashlib
import json
import os
from pathlib import Path
import time
import numpy as np
import torch
from config import Config, CHECKPOINT
from layer import build, make_inputs, reference
from phase_support import phase_report
from probe import serialize, step_perf, HBMConfig, SimConfig, ROOT


def run(c, out, seed=42):
    c.require_simulator_dtype()
    torch.set_num_threads(1)
    out = Path(out).resolve()
    out.mkdir(parents=True, exist_ok=True)
    previous = Path.cwd()
    try:
        os.chdir(out)
        Path('results.json').unlink(missing_ok=True)
        p, draft, context = make_inputs(c, seed)
        expected = reference(c, p, draft, context)
        for name, value in expected.items():
            np.save('reference_'+name+'.npy', value.numpy())
            Path(name+'.npy').unlink(missing_ok=True)
        graph = build(c, p, draft, context)
        with open('serialization.log', 'w') as log, contextlib.redirect_stdout(log):
            serialize(graph, 'layer.pb', True, phases=graph.graph['phases'])
        binary = Path(step_perf.step_perf.__file__).resolve()
        report = dict(config=asdict(c), shapes=c.shapes, checkpoint=CHECKPOINT,
                      checkpoint_architecture_matches=c.checkpoint_architecture_matches,
                      architecture_overrides=c.architecture_overrides,
                      checkpoint_dtype='bfloat16', execution_dtype=c.dtype,
                      dtype_override=c.dtype != 'bfloat16', pretrained=False,
                      scope='one complete decoder layer; prepared context input; synthetic weights',
                      seed=seed, parameters=sum(v.numel() for v in p.values()), nodes=len(graph),
                      compute_timing=graph.graph['compute_timing'],
                      functional_sim=True, mock_bf16=False, atol=2e-5, rtol=2e-4,
                      simulator_sha256=hashlib.sha256(binary.read_bytes()).hexdigest(),
                      simulator_binary=str(binary), graph_sha256=hashlib.sha256(Path('layer.pb').read_bytes()).hexdigest(),
                      source_sha256={name: hashlib.sha256((Path(__file__).parent/name).read_bytes()).hexdigest()
                                     for name in ('config.py', 'layer.py', 'rolled.py', 'validate.py',
                                                  '../mamba-dit-semantics/phase_support.py',
                                                  '../mamba-dit-semantics/probe.py')},
                      torch_version=torch.__version__, numpy_version=np.__version__,
                      phase_boundaries=phase_report(graph),
                      tensor_parallel_gemms=graph.graph['tensor_parallel_gemms'], performance_validated=False)
        Path('run.json').write_text(json.dumps(report, indent=2)+'\n')
        before = time.monotonic()
        result = step_perf.run_graph('layer.pb', False, HBMConfig(8192, 48, 1, 1, 256, 1),
                                    SimConfig(channel_depth=2, functional_sim=True, mock_bf16=False), None)
        if not result[0]:
            raise AssertionError(f'Simulator failed; see {out}')
        checks = {}
        for name, ref in expected.items():
            actual = np.load(name+'.npy')
            if c.schedule.startswith('rolled') and name.split('.')[-1] in {'q0', 'k0', 'v0', 'probabilities0'}:
                heads = c.kv_heads if name.endswith(('k0', 'v0')) else c.query_heads
                # Streamed head tiles are concatenated along store columns.
                actual = actual.reshape(ref.shape[0], heads, ref.shape[1])[:, 0, :]
            actual = actual.reshape(ref.shape)
            gold = ref.numpy()
            finite = bool(np.isfinite(actual).all() and np.isfinite(gold).all())
            checks[name] = dict(shape=list(actual.shape), finite=finite,
                                max_abs_error=float(np.max(np.abs(actual-gold))),
                                passed=finite and bool(np.allclose(actual, gold, atol=2e-5, rtol=2e-4)))
        report.update(simulator_result=list(result), elapsed_s=time.monotonic()-before, checks=checks,
                      passed=bool(result[0]) and all(v['passed'] for v in checks.values()))
        Path('results.json').write_text(json.dumps(report, indent=2)+'\n')
        if not report['passed']:
            raise AssertionError(f'Numerical comparison failed: {out}/results.json')
        return report
    finally:
        os.chdir(previous)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--preset', choices=['published', 'small'], default='published')
    parser.add_argument('--out', default=str(ROOT/'artifacts/dflash-layer/default'))
    parser.add_argument('--seed', type=int, default=42)
    parser.add_argument('--describe', action='store_true', help='print config and shapes without running')
    for f in fields(Config):
        ty = str if f.name in ('dtype', 'schedule', 'mlp_partition') else float if f.name in ('rope_theta', 'rms_norm_eps') else int
        parser.add_argument('--'+f.name.replace('_', '-'), type=ty)
    args = parser.parse_args()
    overrides = {f.name: getattr(args, f.name) for f in fields(Config) if getattr(args, f.name) is not None}
    # Reset resolved context if only ISL is overridden.
    if 'isl' in overrides and 'context_length' not in overrides:
        overrides['context_length'] = None
    try:
        c = replace(Config.small() if args.preset == 'small' else Config(), **overrides)
        if args.describe:
            print(json.dumps(dict(config=asdict(c), shapes=c.shapes,
                                  architecture_overrides=c.architecture_overrides), indent=2))
        else:
            result = run(c, args.out, args.seed)
            print(json.dumps(result, indent=2))
    except (ValueError, NotImplementedError) as error:
        parser.error(str(error))


if __name__ == '__main__':
    main()
