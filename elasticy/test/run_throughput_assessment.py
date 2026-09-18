#!/usr/bin/env python3
"""Run and plot all 104 existing-mode + every shuffle case for issue #33.

The only supported assessment topology is 4x4-chiplet DAM with GRID_N=1.
All output/work paths must be fresh. Publishing to GitHub is a separate action.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
ASSESSMENT = ROOT / 'membench_results/gh18/throughput-assessment'
sys.path.insert(0, str(ROOT / 'test'))
sys.path.insert(0, str(ROOT))
import membench as bench
from run_shuffle_tests import cases

# Derived, not hardcoded: adding a mode to membench.MODES must move this total
# rather than silently report the assessment as complete a mode short.
EXISTING_CASES = sum(len(spec['limits']) * len(spec['sizes']) for spec in bench.MODES.values())
SHUFFLE_CASES = len(list(cases()))
TOTAL_CASES = EXISTING_CASES + SHUFFLE_CASES


def progress(existing, shuffle):
    components = {}
    for name, directory, total in (('existing_modes', existing, EXISTING_CASES),
                                   ('shuffle', shuffle, SHUFFLE_CASES)):
        path = directory / 'status.json'
        status = json.loads(path.read_text()) if path.exists() else dict(state='building', completed=0, failures=[])
        components[name] = dict(total=total, completed=status['completed'], state=status['state'],
                                failures=status['failures'])
    completed = sum(c['completed'] for c in components.values())
    return dict(total=TOTAL_CASES, completed=completed, components=components)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--tag', default=datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%SZ'))
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--jobs', type=int, default=3)
    parser.add_argument('--shuffle-jobs', type=int, default=2)
    args = parser.parse_args()
    if not args.tag or Path(args.tag).name != args.tag or args.tag in ('.', '..'):
        parser.error('tag must be one directory-name component')
    if not 1 <= args.jobs <= 3 or not 1 <= args.shuffle_jobs <= 3:
        parser.error('jobs and shuffle-jobs must be 1..3; both share three simulation slots')
    if importlib.util.find_spec('matplotlib') is None:
        parser.error('run this entry point with a Python environment that includes matplotlib')
    existing, shuffle = ASSESSMENT / f'dam-{args.tag}', ASSESSMENT / f'shuffle-dam-{args.tag}'
    work = args.work.resolve()
    def run(name, output, subdir, jobs):
        subprocess.run([sys.executable, str(ROOT / 'test' / name), '--output', str(output),
                        '--work', str(work / subdir), '--jobs', str(jobs)], check=True)
    # Independent snapshots and encoders let the shuffle model build overlap
    # existing-mode simulations. Neither job mutates the production checkout.
    with ThreadPoolExecutor(max_workers=2) as pool:
        existing_job = pool.submit(run, 'run_throughput_sweep.py', existing, 'existing', args.jobs)
        shuffle_job = pool.submit(run, 'run_dam_shuffle.py', shuffle, 'shuffle', args.shuffle_jobs)
        previous = None
        while True:
            status = progress(existing, shuffle)
            (ASSESSMENT / f'assessment-{args.tag}.json').write_text(json.dumps(status, indent=2) + '\n')
            if status['completed'] != previous:
                print(f"Assessment: {status['completed']}/{TOTAL_CASES} cases "
                      f"({status['components']['existing_modes']['completed']}/{EXISTING_CASES} existing, "
                      f"{status['components']['shuffle']['completed']}/{SHUFFLE_CASES} shuffle)", flush=True)
                previous = status['completed']
            if existing_job.done() and shuffle_job.done():
                break
            time.sleep(2)
        existing_job.result()
        shuffle_job.result()
    subprocess.run([sys.executable, str(ASSESSMENT / 'plot_dam.py'), '--results', str(existing),
                    '--shuffle', str(shuffle)], check=True)


if __name__ == '__main__':
    main()
