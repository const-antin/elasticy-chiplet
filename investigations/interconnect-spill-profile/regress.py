#!/usr/bin/env python3
"""Qualify pipelined neighbor replies against shared-port and retirement cases."""
import argparse
import hashlib
import itertools
import json
from pathlib import Path
import re
import subprocess

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out', type=Path, required=True)
parser.add_argument('--build-dir', type=Path, required=True)
parser.add_argument('--resume', action='store_true', help='Reuse verified logs and binaries from this exact source snapshot')
parser.add_argument('--continuation', action='store_true', help='Include remote accumulation and parallel page traversal')
args = parser.parse_args()
root = Path(__file__).resolve().parents[2]
out = args.out.resolve()
out.mkdir(parents=True, exist_ok=True)

cases = [
    ('PMUPassthroughThroughputTest', 'mkPMUPassthroughThroughputTest', [[]]),
    ('PMUPassthroughThroughputTest', 'mkPMUPassthroughBackpressureTest', [[]]),
    ('PMUPassthroughThroughputTest', 'mkPMUPassthroughSingleStallTest', [[]]),
    ('PMUPassthroughNeighborBoundaryTest', 'mkPMUPassthroughNeighborBoundaryTest',
     [[], ['+partial'], ['+full'], ['+partial', '+outstanding'], ['+full', '+outstanding'], ['+evict_tail']]),
    ('PMUNeighborOffchipReplayTest', 'mkPMUNeighborOffchipReplayTest', [[]]),
    ('PMUAccumMixedTrafficTest', 'mkPMUAccumMixedTrafficTest',
     [[f'+hold{hold}', *(['+local_oc'] if oc else [])]
      for oc in (False, True) for hold in (1, 4, 8, 16)]),
    ('PMUAccumReciprocalTest', 'mkPMUAccumReciprocalTest',
     [[], ['+hold'], ['+four_groups', '+credits'], ['+four_groups', '+credits', '+hold']]),
    ('PMUAccumContentionTest', 'mkPMUAccumContentionTest', [[]]),
    ('PMUAccumPipelineTimingTest', 'mkPMUAccumPipelineTimingTest', [[]]),
    ('PMUParallelEndRetirementTest', 'mkPMUParallelEndRetirementTest',
     [[flag for flag, enabled in zip(['+linear', '+two', '+repeat2', '+stall'], bits) if enabled]
      for bits in itertools.product((False, True), repeat=4)]),
    ('PMUReleaseOnEndCapacityTest', 'mkPMUReleaseOnEndCapacityTest', [[]]),
    ('SMU/PMUNeighborBlockedLocalReadTest', 'mkPMUNeighborBlockedLocalReadTest', [[]]),
]
if args.continuation:
    cases.extend([
        ('PMUAccumRemoteTest', 'mkPMUAccumRemoteTest',
         [[], ['+metadata'], ['+force'], ['+force', '+credits'],
          ['+spill', '+metadata', '+credits']]),
        ('PMUAccumParallelNeighborTest', 'mkPMUAccumParallelNeighborTest',
         [[], ['+crossing'], ['+crossing', '+hold', '+repeat'],
          ['+spill'], ['+spill', '+credits', '+hold'],
          ['+subblocks', '+repeat', '+hold']]),
    ])
inputs = [*root.joinpath('elasticy/src').rglob('*.bsv'),
          *root.joinpath('elasticy/test').rglob('*.bsv')]
def identity():
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest()
            for p in sorted(inputs)}
before = identity()
records = []
builds = []
previous = json.loads((out / 'results.json').read_text()) if args.resume else None
if previous and previous['source'] != before:
    raise RuntimeError('Cannot resume after a source change')

def succeeded(text, code):
    return (code == 0 and re.search(r'(?m)^PASS(?:ED)?\b', text) is not None
            and re.search(r'(?im)^(?:FAIL(?:ED)?\b|MISMATCH\b|FATAL\b|ERROR:|HARD TIMEOUT)|^\[.*\]\s*MISMATCH\b|BUG |duplicate neighbor|unmapped VP', text) is None)

for source, top, variants in cases:
    print('BUILD', top, flush=True)
    buildlog = out / f'{top}-build.log'
    binary = out / 'bin' / f'{top}_b_sim'
    prior_build = next((b for b in previous['builds'] if b['top'] == top), None) if previous else None
    if prior_build:
        if hashlib.sha256(Path(str(binary)+'.so').read_bytes()).hexdigest() != prior_build['library_sha256']:
            raise RuntimeError(f'Changed binary: {top}')
    else:
      with buildlog.open('w') as log:
        subprocess.run([
            'make', '-C', str(root / 'elasticy'), 'b_compile_mono', 'b_link',
            f'TOPFILE=test/{source}.bsv', f'TOPMODULE={top}', 'MEMORY_BACKEND=pmu',
            'BSC_DEFS=-D SIM_SCALAR_BITS=4', f'B_SIM_BUILD_DIR={args.build_dir.resolve()}',
            f'BIN_DIR={out}/bin',
            'BSC_COMP_FLAGS=-aggressive-conditions -no-warn-action-shadowing -show-schedule -steps 400000000 -steps-max-intervals 80 +RTS -K3G -RTS -cpp',
            'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0',
        ], stdout=log, stderr=subprocess.STDOUT, check=True)
    builds.append(dict(top=top, library_sha256=hashlib.sha256(Path(str(binary)+'.so').read_bytes()).hexdigest()))
    for number, flags in enumerate(variants):
        path = out / f'{top}-{number}.log'
        prior_case = next((c for c in previous['cases'] if c['top'] == top and c['flags'] == flags), None) if previous else None
        if prior_case:
            if hashlib.sha256(path.read_bytes()).hexdigest() != prior_case['log_sha256']:
                raise RuntimeError(f'Changed log: {path}')
            code = prior_case['exit']
        else:
            with path.open('w') as log:
                run = subprocess.run([str(binary), *flags], cwd=root / 'elasticy',
                                     stdout=log, stderr=subprocess.STDOUT, timeout=180)
            code = run.returncode
        text = path.read_text()
        passed = succeeded(text, code)
        if top in ('mkPMUAccumContentionTest', 'mkPMUAccumPipelineTimingTest'):
            counters = re.search(r'^OWNER_PIPELINE issued=(\d+) forwarded=(\d+)', text, re.M)
            passed = passed and counters is not None and all(int(v) > 0 for v in counters.groups())
        records.append(dict(top=top, flags=flags, passed=passed, exit=code,
            log=str(path), log_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
            summary=[line for line in text.splitlines() if line.startswith(('PASS', 'Throughput', 'First tile', 'Last tile', 'OWNER_PIPELINE', 'ISSUER_WINDOW'))]))
        print('PASS' if passed else 'FAIL', top, flags, flush=True)
        (out / 'results.json').write_text(json.dumps(dict(source=before, builds=builds, cases=records), indent=2)+'\n')
        if not passed:
            raise RuntimeError(str(path))
    if identity() != before:
        raise RuntimeError('Hardware changed during qualification')
print('PASS', len(records), 'focused native regressions', flush=True)
