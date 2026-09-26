#!/usr/bin/env python3
"""Bounded adapter for the existing PMU sweep. Defaults to printing a plan only."""
import argparse
import importlib.util
import json
import os
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[2]


def load_sweep():
    path = ROOT / 'elasticy/test/run_throughput_sweep.py'
    spec = importlib.util.spec_from_file_location('pmu_existing_sweep', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sizes', type=int, nargs='+', default=[2, 16, 64])
    parser.add_argument('--mode', action='append')
    parser.add_argument('--jobs', type=int, default=1)
    parser.add_argument('--build-jobs', type=int, default=2)
    parser.add_argument('--timeout', type=float, default=1800)
    parser.add_argument('--execute', action='store_true', help='Build and run after wrapper validation is ready')
    args = parser.parse_args()
    sweep = load_sweep()
    if not 1 <= args.jobs <= 3:
        parser.error('jobs must be 1..3')
    if args.build_jobs < 1:
        parser.error('build-jobs must be positive')
    if args.mode and set(args.mode)-set(sweep.bench.MODES):
        parser.error('unknown modes: ' + str(set(args.mode)-set(sweep.bench.MODES)))
    modes = args.mode or ['baseline', 'repeat', 'accum_chunk', 'accum_group', 'retile_l2b', 'retile_b2l']
    selected = {name: dict(spec, sizes=sorted(set(args.sizes)))
                for name, spec in sweep.bench.MODES.items() if name in modes}
    for name, spec in selected.items():
        if set(args.sizes)-set(sweep.bench.MODES[name]['sizes']):
            parser.error(f'unsupported sizes for {name}')
    cases = [dict(mode=name, storage_limit=limit, tiles=size)
             for name, spec in selected.items() for limit in spec['limits'] for size in spec['sizes']]
    plan = dict(cases=cases, total=len(cases), host_opt_level=0, scalar_bits=4,
                native_build_jobs=args.build_jobs, encoder_native_build_jobs=2,
                topology='4x4 chiplet DAM, local GRID_N=1, legacy transport',
                model_sources='fresh same hardware snapshot used by encoder',
                encoder='make lightning (host C++ O0)',
                validation=['exact input/output counts', 'captured-input payload oracle (zero mocked reads)',
                            'physical/logical stop-token sequence', 'one sink end token; no later payload'],
                limitation='Zero mocked payloads cannot validate data permutations/arithmetic; retain nonzero focused tests. '
                           'This scalar4 chiplet diagnostic differs from the scalar1 monolithic GEMM benchmark.')
    print(json.dumps(plan, indent=2), flush=True)
    if not args.execute:
        return 0
    hardware = args.work.resolve()
    original_ensure_model = sweep.backend.ensure_model
    original_snapshot = sweep.snapshot

    def snapshot(destination):
        original_snapshot(destination)
        required = {
            'src/SMU/SynthBSV_PMU.bsv': 'module mkSynthBSV_PMU',
            'src/SCU/elements/ReconfigurableMemoryUnit.bsv': 'mkSynthBSV_PMU(',
            'src/SCU/Groups/Reconfigurable_Any.bsv': 'Tag_MATMUL_2BUF_1BUF',
        }
        for relative, marker in required.items():
            if marker not in (destination/relative).read_text():
                raise RuntimeError(f'snapshot lacks required synthesized PMU/new group change: {relative}')
        plan['snapshot_sources_sha256'] = {
            str(p.relative_to(destination)): sweep.backend.digest(p)
            for p in sweep.backend.source_files(destination)}
        sweep.write_json(args.output.resolve()/'synth-assessment-plan.json', plan)

    def ensure_model(repo, grid_n, opt_level, scalar_bits, **kwargs):
        # The upstream script hardcodes O2 and omits global build geometry.
        # It also assigns DAM_BUILD_JOBS=8 immediately before calling here.
        os.environ['DAM_BUILD_JOBS'] = str(args.build_jobs)
        kwargs.update(grid_x=4, grid_y=4)
        model = original_ensure_model(hardware, grid_n, 0, scalar_bits, **kwargs)
        # Upstream provenance hashes the live tree: require exact agreement with
        # snapshot so that its metadata cannot silently describe another build.
        current = {str(p.relative_to(repo)): sweep.backend.digest(p)
                   for p in sweep.backend.source_files(repo)}
        if current != plan['snapshot_sources_sha256']:
            raise RuntimeError('production source changed after snapshot; use a fresh assessment directory')
        return model

    sweep.snapshot = snapshot
    sweep.backend.ensure_model = ensure_model
    sweep.bench.MODES = selected
    sys.argv = [str(ROOT/'elasticy/test/run_throughput_sweep.py'), '--output', str(args.output),
                '--work', str(args.work), '--jobs', str(args.jobs), '--timeout', str(args.timeout)]
    return sweep.main()


if __name__ == '__main__':
    raise SystemExit(main())
