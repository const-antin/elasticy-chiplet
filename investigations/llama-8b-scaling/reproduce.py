#!/usr/bin/env python3
"""Plot the audited experiment or replay the frozen Llama 3-8B operator programs."""
import argparse
import gzip
import hashlib
import json
import os
from pathlib import Path
import resource
import shutil
import shlex
import subprocess
import sys
import tarfile

ROOT = Path(__file__).resolve().parent
COUNTS = (16, 32, 64, 128, 256, 512)


def read(path):
    return json.loads(path.read_bytes())


def write(path, value):
    path.write_text(json.dumps(value, separators=(',', ':')) + '\n')


def verified(relative):
    path = ROOT / relative
    with path.open('rb') as stream:
        actual = hashlib.file_digest(stream, 'sha256').hexdigest()
    if actual != read(ROOT / 'sha256.json')[relative]:
        raise ValueError(f'Checksum mismatch: {relative}')
    return path


def build(dest):
    # Use a new build directory. Host binaries and simulation outputs are separate.
    dest.mkdir(parents=True, exist_ok=False)
    with tarfile.open(verified('inputs/model-sources.tar.gz')) as archive:
        archive.extractall(dest, filter='data')
    ops = dest / 'elasticy/sim/operators'
    sys.path.insert(0, str(ops))
    from native_build import build_native
    from build import tool
    # build.tool resolves symlinks. Preserve clang++'s driver name at link time.
    cxx = shutil.which(os.environ.get('CXX', 'clang++'))
    if not cxx:
        raise RuntimeError('Set CXX to the Clang C++ compiler executable.')
    driver = dest/'cxx'
    driver.write_text('#!/bin/sh\nexec ' + shlex.quote(cxx) + ' "$@"\n')
    driver.chmod(0o755)
    os.environ['C++'] = str(driver)
    compiler = subprocess.check_output([tool('bsc'), '-v'], text=True)
    if '63665af' not in compiler:
        raise ValueError(f'Expected BSC build 63665af; found {compiler}')
    lib = Path(subprocess.check_output([tool('bluetcl')], input='puts $env(BLUESPECDIR)\n',
                                       text=True).strip()) / 'Bluesim'
    if os.environ.get('BSC_SOURCE_ARCHIVE'):
        (ops / 'artifacts').mkdir(exist_ok=True)
        shutil.copyfile(os.environ['BSC_SOURCE_ARCHIVE'], ops/'artifacts/bsc-63665af.tar.gz')
    soft, hard = resource.getrlimit(resource.RLIMIT_STACK)
    target = 128 * 1024**2
    if hard != resource.RLIM_INFINITY:
        target = min(hard, target)
    if soft != resource.RLIM_INFINITY and soft < target:
        resource.setrlimit(resource.RLIMIT_STACK, (target, hard))
    subprocess.run(['cargo', 'build', '--locked', '--release', '--target-dir',
                    ops/'runtime/target', '--manifest-path',
                    ops/'runtime/Cargo.toml'], check=True)
    model_ids = read(verified('model-map.json'))
    libraries = {}
    for key in sorted(set(model_ids.values())):
        directory = dest / 'models' / key
        for source in sorted((directory / 'sim').glob('*.cxx')):
            subprocess.run([tool('c++'), '-std=c++17', '-O2', '-fPIC', '-fno-strict-aliasing',
                            '-fbracket-depth=16384', '-I', lib, '-I', source.parent,
                            '-c', source, '-o', source.with_suffix('.o')], check=True)
        libraries[key] = str(build_native(directory / 'operator'))
    write(dest/'models.json', {kind: libraries[key] for kind, key in model_ids.items()})
    print('Models:', dest/'models.json')
    print('Runtime:', ops/'runtime/target/release/elasticy-operators')


def audit(n, run, output):
    subprocess.run([sys.executable, str(ROOT/'audit.py'), str(n), str(run), str(output)], check=True)
    summary = read(output/'analysis/summary.json')
    reference = next(r for r in read(verified('reference/results.json')) if r['chiplets'] == n)
    if not all(summary['audit'].values()) or (
            summary['end_to_end_cycles'], summary['read_bytes_bf16_physical'], summary['read_requests']
    ) != (reference['end_to_end_cycles'], reference['read_bytes'], reference['read_requests']):
        raise ValueError(f'{n} chiplets: audit or reference comparison failed')
    compare_timeline(n, output/'analysis/bandwidth.npz')
    print(f"{n} chiplets: {summary['end_to_end_cycles']} cycles, {summary['mbu_end_to_end_pct']:.4f}% MBU", flush=True)


def compare_timeline(n, path):
    import numpy as np
    with np.load(verified(f'reference/{n}.npz')) as expected, np.load(path) as got:
        if set(expected.files) != set(got.files):
            raise ValueError(f'{n} chiplets: missing or unexpected timeline arrays')
        for key in expected.files:
            if not np.array_equal(expected[key], got[key]):
                raise ValueError(f'{n} chiplets: cycle timeline differs for {key}')


def measured_row(summary, baseline):
    cycles = summary['end_to_end_cycles']
    n = summary['chiplets']
    bound = summary['minimum_cycles_from_chiplet_read_counts']
    return dict(
        chiplets=n, end_to_end_cycles=cycles, execution_cycles=summary['execution_cycles'],
        setup_cycles=summary['configuration_cycles'], MBU_pct=summary['mbu_end_to_end_pct'],
        speedup_vs_16=baseline/cycles, scaling_efficiency_pct=100*baseline/cycles/(n/16),
        read_bytes=summary['read_bytes_bf16_physical'], read_requests=summary['read_requests'],
        read_count_lower_bound=bound, cycles_above_read_bound=cycles-bound,
        host_runtime_seconds=summary['host_times']['runtime_wall_secs'],
        prefetch_contexts=summary['prefetch_pmu_coverage'],
        maximum_prefetch_tiles=max(item['peak_tiles'] for item in summary['prefetch_pmus']),
        readers=summary['reader_coverage'], sinks=summary['sink_coverage'])


def replay(args):
    models = {k: str(Path(v).resolve(strict=True)) for k,v in read(args.models).items()}
    runtime = args.runtime.resolve(strict=True)
    for n in args.chiplets:
        with gzip.open(verified(f'inputs/{n}.json.gz'), 'rt') as stream:
            cfg = json.load(stream)['runtime']
        run = args.out.resolve() / str(n) / 'run'
        if run.exists():
            raise FileExistsError(f'{run} already exists. Use audit for an existing run or choose a fresh output directory.')
        data = run/'data'
        data.mkdir(parents=True)
        cfg.update(run_dir=str(run), data_dir=str(data))
        if args.workers is not None:
            cfg['threads'] = args.workers
        for node in cfg['nodes']:
            node['config'].extend([0] * (512 - len(node['config'])))
            node['model'] = models[node['kind']]
            if node.get('file_path'):
                node['file_path'] = str(data / node['file_path'])
        write(run/'runtime.json', cfg)
        need = len(cfg['nodes']) + sum(x['kind']=='AddressStream' for x in cfg['nodes']) + 256
        del cfg
        soft, hard = resource.getrlimit(resource.RLIMIT_NOFILE)
        if soft != resource.RLIM_INFINITY and soft < need:
            target = need if hard == resource.RLIM_INFINITY else min(hard, need)
            if sys.platform == 'darwin':
                target = min(target, int(subprocess.check_output(['sysctl','-n','kern.maxfilesperproc'])))
            resource.setrlimit(resource.RLIMIT_NOFILE, (max(target,soft),hard))
        with (run/'driver.log').open('w') as log:
            subprocess.run([runtime, run/'runtime.json'], env=dict(os.environ, ELASTICY_CYCLE_PROFILE='1'),
                           stdout=log, stderr=subprocess.STDOUT, check=True)
        audit(n, run, run.parent)


def main():
    if not __debug__:
        sys.exit('The traffic audits require Python assertions. Disable optimized Python mode.')
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_subparsers(dest='mode', required=True)
    plot = modes.add_parser('plot', help='render all six audited points and phase timelines')
    plot.add_argument('--out', type=Path, required=True)
    plot.add_argument('--runs', type=Path, help='use audited replay outputs instead of archived measurements')
    setup = modes.add_parser('build', help='compile the pinned native models and Rust runtime')
    setup.add_argument('--out', type=Path, required=True)
    sim = modes.add_parser('run', help='simulate and audit each selected case in series')
    sim.add_argument('--out', type=Path, required=True)
    sim.add_argument('--runtime', type=Path, required=True)
    sim.add_argument('--models', type=Path, required=True)
    sim.add_argument('--chiplets', type=int, nargs='+', choices=COUNTS, default=COUNTS)
    sim.add_argument('--workers', type=int, help='override measured host worker count')
    check = modes.add_parser('audit', help='verify a completed runtime directory and all timeline bins')
    check.add_argument('--chiplets', type=int, choices=COUNTS, required=True)
    check.add_argument('--run-dir', type=Path, required=True)
    check.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    if args.mode == 'build':
        build(args.out.resolve())
    elif args.mode == 'run':
        if args.workers is not None and args.workers < 1:
            parser.error('--workers must be positive')
        replay(args)
    elif args.mode == 'audit':
        verified(f'inputs/{args.chiplets}.json.gz')
        audit(args.chiplets, args.run_dir, args.out)
    else:
        from figures import plot as render
        records = read(verified('reference/results.json'))
        timelines = []
        if args.runs:
            measured = []
            for expected in records:
                n = expected['chiplets']
                directory = args.runs / str(n) / 'analysis'
                summary = read(directory/'summary.json')
                if summary['status'] != 'complete' or not summary['audit'] or not all(summary['audit'].values()):
                    raise ValueError(f'{n} chiplets: incomplete audit')
                baseline = measured[0]['end_to_end_cycles'] if measured else summary['end_to_end_cycles']
                row = measured_row(summary, baseline)
                for key, value in expected.items():
                    if key != 'host_runtime_seconds' and row[key] != value:
                        raise ValueError(f'{n} chiplets: replay differs for {key}')
                timeline = directory/'bandwidth.npz'
                compare_timeline(n, timeline)
                measured.append(row)
                timelines.append(timeline)
            records = measured
        else:
            timelines = [verified(f"reference/{row['chiplets']}.npz") for row in records]
        render(records, timelines, args.out)


if __name__ == '__main__':
    main()
