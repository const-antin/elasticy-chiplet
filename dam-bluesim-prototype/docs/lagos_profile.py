#!/usr/bin/env python3
"""Profile the prebuilt 16x16 snapshot; run beside lagos_benchmark.py on Lagos."""
import contextlib
import json
import os
from pathlib import Path
import resource
import signal
import statistics
import subprocess
import sys
import tempfile
import threading
import time

import lagos_benchmark

ROOT = Path.cwd()
sys.path.insert(0, str(ROOT / 'scripts'))
import dam_backend


def process_cpu(pid):
    fields = Path(f'/proc/{pid}/stat').read_text().rsplit(')', 1)[1].split()
    ticks = os.sysconf('SC_CLK_TCK')
    return {'user_seconds': int(fields[11]) / ticks,
            'system_seconds': int(fields[12]) / ticks}


def profile_run(command, cwd, log_path, timeout_secs):
    command = ['taskset', '-c', CURRENT['cpus'], *command]
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    stopped = threading.Event()
    observations = []
    thread_switches = {}
    with log_path.open('w') as log:
        proc = subprocess.Popen(command, cwd=cwd, stdout=log, stderr=subprocess.STDOUT,
                                start_new_session=True)

        def sample():
            while not stopped.is_set():
                try:
                    observations.append({'monotonic_seconds': time.monotonic(), **process_cpu(proc.pid)})
                    for task in Path(f'/proc/{proc.pid}/task').iterdir():
                        try:
                            counters = {}
                            for line in (task / 'status').read_text().splitlines():
                                if line.startswith(('voluntary_ctxt_switches:', 'nonvoluntary_ctxt_switches:')):
                                    key, value = line.split(':')
                                    counters[key] = int(value)
                            thread_switches[task.name] = counters
                        except (OSError, ValueError):
                            pass
                except (OSError, ValueError):
                    pass
                stopped.wait(0.5)

        sampler = threading.Thread(target=sample, daemon=True)
        sampler.start()
        start = time.monotonic()
        try:
            rc = proc.wait(timeout=timeout_secs)
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.killpg(proc.pid, signal.SIGKILL)
            proc.wait()
            stopped.set()
            sampler.join()
        elapsed = time.monotonic() - start
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    counters = {name: getattr(after, name) - getattr(before, name)
                for name in ['ru_utime', 'ru_stime', 'ru_nvcsw', 'ru_nivcsw',
                             'ru_minflt', 'ru_majflt', 'ru_inblock', 'ru_oublock']}
    profile = {'affinity': CURRENT, 'command': command, 'exit_code': rc,
               'process_wall_seconds': elapsed, 'tree_rusage': counters,
               'driver_cpu_samples': observations,
               'driver_thread_context_switches_last_observed': thread_switches}
    path = log_path.parent / 'profile.json'
    path.write_text(json.dumps(profile, indent=2) + '\n')
    PROFILE_PATHS.append(path)
    return rc


def main():
    global CURRENT
    modes = [
        {'name': '36-physical', 'cpus': '0-8,18-26,36-44,54-62', 'logical_cpus': 36},
        {'name': '72-physical', 'cpus': '0-71', 'logical_cpus': 72},
        {'name': '144-smt', 'cpus': '0-143', 'logical_cpus': 144},
    ]
    output = Path(tempfile.mkdtemp(prefix='cpu-scaling-', dir=ROOT / 'results'))
    print(f'Profile results: {output}', flush=True)
    dam_backend.run_process = profile_run
    summaries = []
    for repetition in range(3):
        for mode in (modes if repetition % 2 == 0 else list(reversed(modes))):
            CURRENT = {**mode, 'repetition': repetition + 1}
            print(f'PROFILE START {CURRENT}', flush=True)
            sys.argv = ['lagos_benchmark.py', '--repeats', '1', '--grids', '16']
            lagos_benchmark.main()
            path = PROFILE_PATHS[-1]
            profile = json.loads(path.read_text())
            benchmark = json.loads((path.parent.parent / 'benchmark.json').read_text())
            sample = benchmark['samples'][0]
            driver = profile['driver_cpu_samples'][-1]
            total = profile['tree_rusage']['ru_utime'] + profile['tree_rusage']['ru_stime']
            summary = {**CURRENT, **{k: sample[k] for k in [
                'wall_seconds', 'worker_cpu_seconds', 'worker_active_span_seconds',
                'worker_occupied_cores', 'simulated_cycles', 'output_sha256']},
                'tree_rusage': profile['tree_rusage'],
                'total_tree_cpu_seconds': total,
                'driver_cpu_seconds_last_observed': driver['user_seconds'] + driver['system_seconds'],
                'driver_user_seconds_last_observed': driver['user_seconds'],
                'driver_system_seconds_last_observed': driver['system_seconds'],
                'cpu_outside_worker_timing_seconds': total - sample['worker_cpu_seconds'],
                'profile': str(path), 'benchmark': str(path.parent.parent / 'benchmark.json')}
            summaries.append(summary)
            (output / 'samples.json').write_text(json.dumps(summaries, indent=2) + '\n')
            print(f'PROFILE PASS {mode["name"]}: {sample["wall_seconds"]:.3f}s; '
                  f'tree CPU {total:.1f}s; driver CPU {summary["driver_cpu_seconds_last_observed"]:.2f}s', flush=True)
    result = {'validation': 'PASS', 'samples': summaries,
              'median_wall_seconds': {mode['name']: statistics.median(
                  s['wall_seconds'] for s in summaries if s['name'] == mode['name']) for mode in modes},
              'method': 'RUSAGE_CHILDREN deltas include reaped process descendants; driver /proc samples every 0.5s are approximate and omit its last partial sampling interval.'}
    (output / 'profile-summary.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps({'medians': result['median_wall_seconds'], 'report': str(output / 'profile-summary.json')}, indent=2), flush=True)


CURRENT = {}
PROFILE_PATHS = []
if __name__ == '__main__':
    main()
