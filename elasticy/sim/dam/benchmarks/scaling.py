#!/usr/bin/env python3
"""Measure DAM fabric scaling with the prepared tiny-linear workload."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--repeats', type=int, default=3)
    parser.add_argument('--grids', type=int, nargs='+', default=[4, 8, 12, 16])
    parser.add_argument('--ten-core-check', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    sys.path.insert(0, str(root))
    import backend as dam_backend
    model = dam_backend.ensure_model(root.parents[1], 1)
    executable = dam_backend.ensure_driver(root.parents[1])
    artifacts = [model / name for name in dam_backend.artifact_names()] + [executable]
    hashes = {str(p): digest(p) for p in artifacts}
    results = root / 'results'
    results.mkdir(exist_ok=True)
    session = Path(tempfile.mkdtemp(prefix='scaling-', dir=results))
    print(f'Results: {session}', flush=True)
    expected = '4c8db3d0d3cae3bde7d4d8111e62e01fab522e91ffc7ceb14c7cde34a8db08f0'
    samples = []
    baseline = {}
    modes = [(n, 'all') for n in args.grids]
    if args.repeats <= 0:
        parser.error('--repeats must be positive')
    if args.ten_core_check:
        if not shutil.which('taskset') or not hasattr(os, 'sched_getaffinity') or not set(range(10)).issubset(os.sched_getaffinity(0)):
            parser.error('--ten-core-check requires Linux taskset and CPUs 0-9')
        if 8 not in args.grids:
            parser.error('--ten-core-check requires grid 8 in --grids')
        modes.append((8, 'ten'))
    for repetition in range(args.repeats):
        order = modes if repetition % 2 == 0 else list(reversed(modes))
        for n, affinity in order:
            directory = session / f'{repetition + 1}-{n}x{n}-{affinity}'
            data = directory / 'data'
            data.mkdir(parents=True)
            source = root / 'examples/tiny-linear/data'
            for p in source.glob('*.hex'):
                if p.name != '23.hex':
                    shutil.copy2(p, data / p.name)
            assert not (data / '23.hex').exists(), 'stale output'
            config = {'grid_x': n, 'grid_y': n, 'grid_n': 1,
                      'model': str(model / 'node'),
                      'instructions': str(data / 'instructions.hex'),
                      'data_dir': str(data), 'run_dir': str(directory),
                      'credits': 1, 'period': 1, 'bypass': False,
                      'max_cycles': 1000000, 'epoch_cycles': 256, 'quiet_cycles': 20}
            cfg_path = directory / 'config.json'
            cfg_path.write_text(json.dumps(config, indent=2) + '\n')
            command = [str(executable), 'fabric', str(cfg_path)]
            if affinity == 'ten':
                command = ['taskset', '-c', '0-9', *command]
            print(f'Start {repetition + 1}: {n}x{n} {affinity}', flush=True)
            started = time.perf_counter()
            rc = dam_backend.run_process(command, root, directory / 'driver.log', 1800)
            process_wall = time.perf_counter() - started
            assert rc == 0, f'driver exit {rc}: {directory}'
            errors = dam_backend.merge_logs(directory, directory / 'merged.log', n*n)
            assert not errors, errors[:5]
            assert digest(data / '23.hex') == expected, 'numerical output differs'
            report = json.loads((directory / 'report.json').read_text())
            assert report['grid'] == [n, n] and report['grid_n'] == 1
            assert report['observed_quiet_cycles'] >= 20
            assert report['global_done_cycle'] < report['simulated_cycles']
            nodes = report['nodes']
            assert len(nodes) == n*n and len({v['pid'] for v in nodes}) == n*n
            assert all(v['location_acknowledged'] and v['configs_written'] == 23
                       and v['start_cycle'] == report['start_cycle']
                       and v['simulated_cycles'] == report['simulated_cycles']
                       for v in nodes)
            completion = (directory / 'completion.log').read_text()
            assert completion.count('CHIPLET_GLOBAL_DONE cycle=') == 1
            assert 'Chiplet test complete' in completion
            timings = []
            for i in range(n*n):
                matches = re.findall(r'DAM_NODE_TIMING cpu_ns=(\d+) wall_start_ns=(\d+) wall_end_ns=(\d+)',
                                     (directory / f'chip_{i}.log').read_text())
                assert len(matches) == 1
                timings.append(tuple(map(int, matches[0])))
            cpu = sum(t[0] for t in timings) / 1e9
            span = (max(t[2] for t in timings) - min(t[1] for t in timings)) / 1e9
            logical = {k: report[k] for k in ['simulated_cycles', 'global_done_cycle',
                        'start_cycle', 'execution_cycles', 'boundary_transfers']}
            assert logical == baseline.setdefault(n, logical), 'nondeterministic logical summary'
            sample = {'grid': n, 'repetition': repetition + 1, 'affinity': affinity,
                      'run_dir': str(directory), 'output_sha256': expected,
                      'wall_seconds': report['wall_seconds'], 'process_wall_seconds': process_wall,
                      'worker_cpu_seconds': cpu, 'worker_active_span_seconds': span,
                      'worker_occupied_cores': cpu / span, **logical}
            samples.append(sample)
            (session / 'samples.json').write_text(json.dumps(samples, indent=2) + '\n')
            print(f'PASS {n}x{n} {affinity}: {report["wall_seconds"]:.3f}s, '
                  f'{cpu/span:.2f} occupied worker cores', flush=True)
    assert hashes == {str(p): digest(p) for p in artifacts}, 'binaries changed'
    medians = {f'{n}x{n}-{affinity}': statistics.median(
        s['wall_seconds'] for s in samples if s['grid'] == n and s['affinity'] == affinity)
        for n, affinity in modes}
    result = {'validation': 'PASS', 'host': os.uname().nodename,
              'logical_cpus': os.cpu_count(),
              'allowed_cpus': sorted(os.sched_getaffinity(0)) if hasattr(os, 'sched_getaffinity') else None,
              'lscpu': subprocess.check_output(['lscpu'], text=True) if shutil.which('lscpu') else None,
              'model_metadata': json.loads((model / 'model.json').read_text()),
              'artifact_sha256': hashes, 'median_wall_seconds': medians, 'samples': samples}
    if args.ten_core_check:
        result['8x8_all_vs_ten_core_speedup'] = medians['8x8-ten'] / medians['8x8-all']
    (session / 'benchmark.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'medians': medians, 'report': str(session / 'benchmark.json')}, indent=2), flush=True)


if __name__ == '__main__':
    main()
