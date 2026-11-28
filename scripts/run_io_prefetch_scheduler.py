#!/usr/bin/env python3
"""Exercise the independent IO descriptor scheduler (not the PMU data path)."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]

def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path)
    args = parser.parse_args()
    out = (args.output or Path(tempfile.mkdtemp(prefix='io-prefetch-scheduler-'))).resolve()
    out.mkdir(parents=True, exist_ok=True)
    bsc = os.environ.get('BSC') or shutil.which('bsc')
    if not bsc:
        raise RuntimeError('Set BSC or put bsc on PATH')
    sources = [ROOT/'elasticy/src/Scheduler/IOPrefetchScheduler.bsv',
               ROOT/'elasticy/test/Scheduler/IOPrefetchSchedulerTest.bsv']
    for source in sources:
        shutil.copy2(source, out/source.name)
    top = 'mkIOPrefetchSchedulerTest'
    commands = [[bsc, '-u', '-sim', '-g', top, sources[1].name],
                [bsc, '-sim', '-e', top, '-o', 'scheduler-test'],
                [str(out/'scheduler-test')]]
    for name, command in zip(['compile','link','run'], commands):
        with (out/(name+'.log')).open('w') as log:
            subprocess.run(command, cwd=out, stdout=log, stderr=subprocess.STDOUT,
                           check=True, timeout=120)
    text = (out/'run.log').read_text()
    assert 'PASS independent load scheduler' in text, text
    assert 'can never fire' not in (out/'compile.log').read_text()
    proof = dict(passed=True, scope='Descriptor control only; no PMU/SRAM or full-layer claim',
                 source_sha256={str(p.relative_to(ROOT)):hashlib.sha256(p.read_bytes()).hexdigest() for p in sources},
                 commands=commands)
    (out/'result.json').write_text(json.dumps(proof, indent=2)+'\n')
    print(json.dumps(dict(passed=True, result=str(out/'result.json'))))

if __name__ == '__main__':
    main()
