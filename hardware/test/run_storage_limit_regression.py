#!/usr/bin/env python3
"""Measure bounded PMU admission with a stalled consumer, then check all outputs."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--no-build', action='store_true')
    args = parser.parse_args()
    args.output.mkdir(parents=True, exist_ok=False)
    modules = ('PMUStorageLimitTest', 'PMUStorageLimitParallelTest', 'PMUStorageLimitAccumTest')
    source_hashes = {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                     for p in sorted((ROOT / 'src').rglob('*.bsv'))}
    if not args.no_build:
        def build(module):
            with (args.output / f'{module}-build.log').open('w') as log:
                subprocess.run(['make', f'TOPFILE=test/{module}.bsv',
                                f'TOPMODULE=mk{module}', 'NPROC=2',
                                f'B_SIM_BUILD_DIR={args.output.resolve() / (module + "-build")}',
                                f'BIN_DIR={args.output.resolve() / "bin"}',
                                'BSC_DEFS=-D SIM_SCALAR_BITS=4 -D STORAGE_CAPACITY_TRACE',
                                'lightning'], cwd=ROOT, stdout=log,
                               stderr=subprocess.STDOUT, check=True, timeout=1800)
        # Each top has its own build and binary directories; source is read-only.
        with ThreadPoolExecutor(max_workers=3) as executor:
            list(executor.map(build, modules))
    binary_root = ROOT / 'build/bin' if args.no_build else args.output.resolve() / 'bin'
    provenance = dict(source_sha256=source_hashes,
        flags='-D SIM_SCALAR_BITS=4 -D STORAGE_CAPACITY_TRACE',
        fixture_sha256={m: hashlib.sha256((ROOT / 'test' / (m + '.bsv')).read_bytes()).hexdigest() for m in modules},
        artifact_sha256={m: hashlib.sha256((binary_root / ('mk' + m + '_b_sim.so')).read_bytes()).hexdigest() for m in modules})
    if source_hashes != {str(p.relative_to(ROOT)): hashlib.sha256(p.read_bytes()).hexdigest()
                         for p in sorted((ROOT / 'src').rglob('*.bsv'))}:
        raise RuntimeError('Hardware sources changed during the build')
    (args.output / 'provenance.json').write_text(json.dumps(provenance, indent=2) + '\n')
    # Passthrough ignores storage_limit. Its blocked-consumer payload must fit
    # on chip: this fixture discards off-chip traffic, so larger passthrough
    # streams cannot drain here (unchanged main fails identically). Passthrough
    # spill is covered by the DAM sweep's passthrough mode.
    cases = [(n, limit, mode, []) for n in (2, 3, 4, 5, 6, 7, 8, 9, 16, 32, 128)
             for limit in (2, 20) for mode in ('pool', 'general', 'passthrough')
             if mode != 'passthrough' or n <= 8]
    cases += [(n, limit, mode, ['+repeat3', '+backpressure'])
              for n in (2, 7, 16) for limit in (2, 20)
              for mode in ('pool', 'general')]
    cases += [(n, limit, 'passthrough', ['+partial'])
              for n in (2, 7) for limit in (2, 20)]
    cases += [(512, 2, mode, []) for mode in ('pool', 'general')]
    cases += [(n, 1, mode, []) for n in (2, 16) for mode in ('pool', 'general', 'passthrough')
              if mode != 'passthrough' or n <= 8]
    cases += [(16, 2, 'pool', ['+repeat', '+early7', '+backpressure']),
              (16, 2, 'general', ['+repeat', '+early7', '+backpressure']),
              (16, 2, 'pool', ['+alternate', '+gaps', '+rank2', '+promotes'])]
    cases += [(16, 2, 'general', ['+ragged', '+early7', '+backpressure'])]
    results = []
    for n, limit, mode, extra in cases:
        flags = [f'+n{n}', f'+slots{limit}', *extra]
        if mode == 'general':
            flags.append('+disabled')
        if mode == 'passthrough':
            flags.append('+passthrough')
        name = f'{mode}-n{n}-limit{limit}' + ('-' + '-'.join(x[1:] for x in extra) if extra else '')
        proc = subprocess.run([str(binary_root / 'mkPMUStorageLimitTest_b_sim'),
                               *flags], capture_output=True, text=True, timeout=180)
        log = proc.stdout + proc.stderr
        (args.output / f'{name}.log').write_text(log)
        samples = re.findall(r'STORAGE_CAPACITY\[.*?\] reserve=(\d+) retire=(\d+) live=(\d+) limit=(\d+) stalled=(\d+) pool=(\d+) unit=(\d+)', log)
        physical = re.findall(r'STORAGE_PHYSICAL\[.*?\] onchip=(\d+) offchip=(\d+)', log)
        outputs = [dict((key, int(value)) for key, value in re.findall(r'(\w+)=(\d+)', line))
                   for line in log.splitlines() if line.startswith('RESULT:')]
        capacity = re.search(r'CAPACITY: .* accepted=(\d+)', log)
        peak_live = max((int(s[2]) for s in samples), default=None)
        passed = bool(proc.returncode == 0 and re.search(r'^PASS:', log, re.MULTILINE) and len(outputs) == 3
                  and capacity is not None
                  # Passthrough reserves nothing; bounded modes must reserve.
                  and (not samples if mode == 'passthrough' else peak_live is not None)
                  and all(int(s[2]) <= int(s[3]) + int(s[5]) for s in samples)
                  # Passthrough must visibly ignore the limit.
                  and (mode != 'passthrough' or (capacity is not None
                                                 and int(capacity[1]) > limit * n + 2))
                  and not re.search(r'FAIL:|FATAL:|Error:', log))
        row = dict(name=name, flags=flags, passed=passed,
                   admitted_before_release=int(capacity[1]) if capacity else None,
                   peak_live_chunks=peak_live,
                   effective_stream_limit=max((int(s[3]) for s in samples), default=None),
                   capacity_stall_cycles=sum(int(s[4]) for s in samples),
                   peak_physical_onchip_sets=max((int(s[0]) for s in physical), default=None),
                   peak_physical_offchip_sets=max((int(s[1]) for s in physical), default=None),
                   epochs=outputs)
        results.append(row)
        (args.output / 'results.json').write_text(json.dumps(results, indent=2) + '\n')
        print(('PASS' if passed else 'FAIL'), name, row['admitted_before_release'], peak_live, flush=True)
    targeted = []
    for mode, module, extra, expected_reservations in (
            ('parallel-rank3', 'PMUStorageLimitParallelTest', [], 4),
            ('parallel-accum-four-copies', 'PMUStorageLimitAccumTest', ['+copies4'], 1)):
        for limit in (2, 20):
            name = f'{mode}-limit{limit}'
            flags = [f'+slots{limit}', *extra]
            proc = subprocess.run([str(binary_root / f'mk{module}_b_sim'), *flags],
                                  capture_output=True, text=True, timeout=180)
            log = proc.stdout + proc.stderr
            (args.output / f'{name}.log').write_text(log)
            samples = [tuple(map(int, values)) for values in re.findall(
                r'STORAGE_CAPACITY.*reserve=(\d+) retire=(\d+) live=(\d+) limit=(\d+).* unit=(\d+)', log)]
            # Retile capacity is counted in tiles of a fixed unit length.
            unit = samples[0][4] if samples else 1
            peak = max((sample[2] for sample in samples), default=None)
            reserved = sum(sample[0] for sample in samples)
            retired = sum(sample[1] for sample in samples)
            passed = bool(proc.returncode == 0 and re.search(r'^PASSED$', log, re.MULTILINE)
                      and not re.search(r'FAIL|FATAL|HARD TIMEOUT', log)
                      and peak is not None and peak <= limit * unit and samples[-1][2] == 0
                      and reserved == retired == expected_reservations * unit
                      and len(re.findall(r'OUT\[', log)) == 16)
            targeted.append(dict(name=name, passed=passed, flags=flags,
                                 peak_live_chunks=peak, reservations=reserved,
                                 retirements=retired,
                                 final_live_chunks=samples[-1][2] if samples else None))
            print(('PASS' if passed else 'FAIL'), name, reserved, retired, peak, flush=True)
    (args.output / 'targeted-results.json').write_text(json.dumps(targeted, indent=2) + '\n')
    return int(any(not row['passed'] for row in results + targeted))


if __name__ == '__main__':
    raise SystemExit(main())
