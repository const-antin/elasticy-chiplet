#!/usr/bin/env python3
"""Sweep one already-built chiplet executable; never compile or rerun placement.

Validation here is transport/output consistency, NOT floating-point GEMM
correctness: the current Bluesim datapath contains reduced-width/stub arithmetic.
Run step-perf against the mathematical reference separately.
"""
import argparse
import csv
from fractions import Fraction
import hashlib
import importlib.util
import json
import re
import subprocess
import time
from pathlib import Path


def artifact_hashes(paths):
    return {str(Path(p).resolve()): hashlib.sha256(Path(p).read_bytes()).hexdigest()
            for p in paths}


def verify_artifacts(expected):
    if artifact_hashes(expected) != expected:
        raise ValueError('frozen executable/instruction/placement artifacts changed')


def verify_instruction_source(run_dir, source):
    """Reject a run directory still holding a previous workload's program."""
    if (Path(run_dir) / 'instructions.hex').read_bytes() != Path(source).read_bytes():
        raise ValueError('run-dir instructions.hex differs from the encoder output; '
                         'install the freshly encoded instructions before sweeping')


def completed_cycles(log, returncode):
    if returncode != 0:
        raise ValueError(f'simulator exit status {returncode}')
    if re.search(r'(?im)^\s*(?:ERROR:|FAIL:|SCHEDULER_STREAM_ID_OUT_OF_RANGE|FATAL:)', log):
        raise ValueError('simulator reported an error')
    counts = re.findall(r'^CHIPLET_EXECUTION_CYCLES=(\d+)$', log, re.MULTILINE)
    if len(counts) != 1 or 'Chiplet test complete' not in log:
        raise ValueError('missing or ambiguous completion/cycle marker')
    if int(counts[0]) <= 0:
        raise ValueError('invalid execution cycle count')
    return int(counts[0])


def output_fingerprints(outputs):
    result = {}
    for path, expected_lines in outputs.items():
        path = Path(path)
        lines = path.read_text().splitlines()
        if len(lines) != expected_lines or not lines:
            raise ValueError(f'{path}: expected {expected_lines} tiles, got {len(lines)}')
        if any(re.fullmatch(r'[0-9a-fA-F]+', line.strip()) is None for line in lines):
            raise ValueError(f'{path}: malformed output hex')
        result[str(path)] = {'lines': len(lines),
            'sha256': hashlib.sha256(path.read_bytes()).hexdigest()}
    return result


def plot_results(rows, destination, title=None):
    passed = [r for r in rows if r['status'] == 'pass' and not r['bypass']]
    if not passed:
        return
    import matplotlib
    matplotlib.use('Agg')
    import matplotlib.pyplot as plt
    sampled = [r for r in rows if not r['bypass']]
    sampled.sort(key=lambda r: r['credits'] / r['period'])
    fig, ax = plt.subplots(figsize=(7, 4))
    rates = [r['credits'] / r['period'] for r in sampled]
    ax.plot(rates,
            [r['normalized_cycles'] if r['status'] == 'pass' else float('nan')
             for r in sampled], 'o-')
    for row in sampled:
        if row['status'] != 'pass':
            ax.annotate(row['status'], xy=(row['credits'] / row['period'], .04),
                        xycoords=('data', 'axes fraction'), color='tab:red',
                        ha='center', va='bottom', rotation=90)
    ax.axhline(1.2, color='tab:red', linestyle='--', label='20% degradation')
    ax.axhline(1, color='gray', linestyle=':', label='Unthrottled baseline')
    ax.set(xscale='log', xlabel='Inter-chiplet tiles / cycle / side / direction',
           ylabel='Execution cycles / own unthrottled baseline')
    ax.xaxis.set_major_formatter(
        matplotlib.ticker.FuncFormatter(
            lambda value, _:
                f'{Fraction(value).limit_denominator(64).numerator}/'
                f'{Fraction(value).limit_denominator(64).denominator}'
                if value > 0 else '0'))
    ax.set_xticks(sorted(set(rates)))
    if title:
        ax.set_title(title)
    ax.grid(alpha=.25)
    ax.legend()
    fig.tight_layout()
    fig.savefig(destination, dpi=160)
    fig.savefig(Path(destination).with_suffix('.svg'), format='svg')
    plt.close(fig)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--executable', required=True, type=Path)
    parser.add_argument('--run-dir', required=True, type=Path)
    parser.add_argument('--instruction-source', type=Path,
                        help='Fresh encoder output to compare against run-dir instructions.hex')
    parser.add_argument('--results', required=True, type=Path)
    parser.add_argument('--artifact', action='append', type=Path, required=True,
                        help='Frozen placement/config/reader artifact; repeat as needed')
    parser.add_argument('--output', action='append', required=True, metavar='PATH:TILES')
    parser.add_argument('--rates', default='8/1,4/1,2/1,1/1,1/2,1/4,1/8,1/16')
    parser.add_argument('--timeout-secs', type=float, default=240)
    parser.add_argument('--grid-x', type=int, default=2)
    parser.add_argument('--grid-y', type=int, default=2)
    parser.add_argument('--plot-title', default=None,
                        help='Optional title describing the fabric and workload')
    args = parser.parse_args()
    run_dir = args.run_dir.resolve()
    executable = args.executable.resolve()
    results = args.results.resolve()
    if args.instruction_source is not None:
        verify_instruction_source(run_dir, args.instruction_source)
    if args.timeout_secs <= 0:
        parser.error('timeout must be positive')
    outputs = {}
    for item in args.output:
        path, count = item.rsplit(':', 1)
        path = (run_dir / path).resolve()
        if int(count) <= 0 or path in outputs:
            parser.error('output tile counts must be positive; paths must be unique')
        outputs[path] = int(count)
    rates = [(int(c), int(p), False) for c, p in
             (item.split('/') for item in args.rates.split(','))] if args.rates else []
    spec = importlib.util.spec_from_file_location('chiplet_bandwidth',
        Path(__file__).with_name('chiplet_bandwidth.py'))
    encoder = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(encoder)
    points = [(1, 1, True)] + rates
    settings = [encoder.encode_bandwidth(args.grid_x, args.grid_y,
        credits=c, period=p, bypass=b) for c, p, b in points]
    artifacts = [executable, run_dir / 'instructions.hex', *args.artifact]
    shared_lib = Path(str(executable) + '.so')
    if shared_lib.exists():
        artifacts.append(shared_lib)
    frozen = artifact_hashes(artifacts)
    if any(str(path) in frozen for path in outputs):
        parser.error('output paths must not overwrite frozen artifacts')
    if (results / 'manifest.json').exists():
        parser.error('results already contain a sweep; choose a new directory')
    results.mkdir(parents=True, exist_ok=True)
    (results / 'manifest.json').write_text(json.dumps({
        'artifacts': frozen, 'run_dir': str(run_dir), 'points': points,
        'validation': 'tile count and byte consistency; not float numerics'}, indent=2))
    # Preserve pre-existing outputs, and require fresh output on every run.
    initial = results / 'previous_outputs'
    initial.mkdir()
    for index, path in enumerate(outputs):
        if path.exists():
            path.rename(initial / f'{index}_{path.name}')
    rows = []
    baseline = None
    baseline_cycles = None
    for index, ((credits, period, bypass), hex_text) in enumerate(zip(points, settings)):
        verify_artifacts(frozen)
        point = results / f'{index:02d}'
        point.mkdir()
        (run_dir / 'chiplet_bandwidth.hex').write_text(hex_text)
        (point / 'chiplet_bandwidth.hex').write_text(hex_text)
        log_path = point / 'bluesim.log'
        row = dict(point=index, credits=credits, period=period, bypass=bypass,
                   status='fail', cycles='', normalized_cycles='', wall_seconds=0., error='')
        started = time.monotonic()
        try:
            with log_path.open('w') as log:
                proc = subprocess.run([str(executable)], cwd=run_dir, stdout=log,
                    stderr=subprocess.STDOUT, timeout=args.timeout_secs)
            verify_artifacts(frozen)
            cycles = completed_cycles(log_path.read_text(), proc.returncode)
            fingerprint = output_fingerprints(outputs)
            if baseline is None:
                baseline, baseline_cycles = fingerprint, cycles
            elif fingerprint != baseline:
                raise ValueError('output changed relative to unthrottled baseline')
            row.update(status='pass', cycles=cycles, normalized_cycles=cycles / baseline_cycles)
            (point / 'outputs.json').write_text(json.dumps(fingerprint, indent=2))
        except subprocess.TimeoutExpired:
            row.update(status='timeout', error='wall-clock timeout; not a cycle measurement')
        except (ValueError, OSError) as exc:
            row['error'] = str(exc)
        row['wall_seconds'] = time.monotonic() - started
        for output_index, path in enumerate(outputs):
            if path.exists():
                path.rename(point / f'output_{output_index}_{path.name}')
        rows.append(row)
        with (results / 'sweep.csv').open('w', newline='') as file:
            writer = csv.DictWriter(file, fieldnames=list(row))
            writer.writeheader()
            writer.writerows(rows)
        print(json.dumps(row), flush=True)
        if index == 0 and row['status'] != 'pass':
            raise SystemExit('Baseline failed; no valid sweep can be normalized')
    verify_artifacts(frozen)
    plot_results(rows, results / 'normalized_cycles.png', args.plot_title)
    if any(row['status'] != 'pass' for row in rows):
        raise SystemExit('Some points failed; inspect sweep.csv (no failed point plotted)')


if __name__ == '__main__':
    main()
