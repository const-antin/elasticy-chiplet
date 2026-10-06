#!/usr/bin/env python3
"""Qualify general page continuation with two-PMU spilling Shuffle fixtures."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out', type=Path, required=True)
parser.add_argument('--build-dir', type=Path, required=True)
args = parser.parse_args()
root = Path(__file__).resolve().parents[3]
out = args.out.resolve()
out.mkdir(parents=True, exist_ok=True)
inputs = sorted((root/'elasticy/src').rglob('*.bsv')) + [
    root/'elasticy/test/PMUShuffleTest.bsv', root/'elasticy/test/PMUShuffleWrapper.bsv',
    root/'elasticy/test/run_shuffle_tests.py', root/'elasticy/test/golden_model/pmu_shuffle_model.py']
def identity():
    return {str(p.relative_to(root)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
before = identity()
top = 'mkPMUShuffleNeighborTest'
with (out/'build.log').open('w') as log:
    subprocess.run(['make', '-C', str(root/'elasticy'), 'b_compile_mono', 'b_link',
        'TOPFILE=test/PMUShuffleTest.bsv', f'TOPMODULE={top}', 'MEMORY_BACKEND=pmu',
        'BSC_DEFS=-D SIM_SCALAR_BITS=4', f'B_SIM_BUILD_DIR={args.build_dir.resolve()}',
        f'BIN_DIR={out}/bin',
        'BSC_COMP_FLAGS=-aggressive-conditions -no-warn-action-shadowing -show-schedule -steps 400000000 -steps-max-intervals 80 +RTS -K3G -RTS -cpp',
        'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0'], stdout=log, stderr=subprocess.STDOUT, check=True)
binary = out/'bin'/f'{top}_b_sim'
names = ['row_spill_b8', 'row_spill_b16', 'row_spill_backpressure', 'short_row_spill']
subprocess.run([sys.executable, str(root/'elasticy/test/run_shuffle_tests.py'),
    '--generate-only', '--neighbor', '--output', str(out/'fixtures'),
    *[arg for name in names for arg in ('--case', name)]], check=True)
records = []
for name in names:
    directory = out/'fixtures'/name
    path = directory/'simulation.log'
    with path.open('w') as log:
        run = subprocess.run([str(binary)], cwd=directory, stdout=log, stderr=subprocess.STDOUT, timeout=180)
    text = path.read_text()
    passed = (run.returncode == 0 and re.search(r'^PASS shuffle\b', text, re.M)
              and not re.search(r'(?im)^FAIL\b|^FATAL\b|^ERROR:|BUG ', text))
    if not passed:
        raise RuntimeError(f'Shuffle failure: {path}')
    spill = re.search(r'^SHUFFLE_SPILL neighbor_stores=(\d+)', text, re.M)
    if spill is None or int(spill[1]) == 0:
        raise RuntimeError(f'Neighbor spill not exercised: {path}')
    records.append(dict(case=name, passed=True, log=str(path), log_sha256=hashlib.sha256(path.read_bytes()).hexdigest(),
        fixtures={p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in directory.glob('*.hex')},
        summary=[line for line in text.splitlines() if line.startswith(('PASS ', 'SHUFFLE_TIMING ', 'SHUFFLE_SPILL '))]))
    print('PASS', name, records[-1]['summary'], flush=True)
if before != identity():
    raise RuntimeError('Source changed during Shuffle qualification')
(out/'results.json').write_text(json.dumps(dict(source=before,
    library_sha256=hashlib.sha256(Path(str(binary)+'.so').read_bytes()).hexdigest(),
    cases=records), indent=2)+'\n')
