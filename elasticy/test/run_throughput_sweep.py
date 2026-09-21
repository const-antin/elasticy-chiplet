#!/usr/bin/env python3
"""Issue #33: full throughput sweep on 4x4 DAM, GRID_N=1.

The encoder runs serially in a private source snapshot; DAM runs concurrently.
Results never fall back to an older passing measurement. See status.json for
failures, and provenance.json for the exact source, model and driver hashes.
"""
import argparse
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor, as_completed
import fcntl
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
sys.path.insert(0, str(ROOT / 'sim/dam'))
import membench as bench
import backend

FLAGS = '-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=4 -D CHIPLET_GRID_Y=4 -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=4'
TOPOLOGY = dict(backend='DAM', grid_x=4, grid_y=4, grid_n=1, scalar_bits=4)

# Every point in this sweep uses an INTERNAL (self) token loop. External token
# loops are bounded by interconnect latency, which is a separate restriction and
# deliberately out of scope here, so they are no longer measured at all.
#
# A self loop is a count>0 repeat_cfg. `repeat` and both retile modes already
# declare one in membench.MODES; baseline and the accumulation modes default to
# count 0 (external) and are rewritten here. The rewrite ranks match the ones
# used for the qualified internal-loop measurements: rank 2 closes the ordinary
# chunk, rank 1 closes the accumulated chunk.
SELF_LOOP_RANK = {'baseline': 2, 'accum_chunk': 1, 'accum_group': 1}

# Passthrough is deliberately absent above: a cut-through bufferize has no token
# stream at all, so there is nothing to loop. It is self-draining, which is as
# internal as a read path gets, and so still inside this sweep's scope.


def apply_self_loop(program, mode):
    """Force an internal token loop; modes that already declare one are left alone."""
    rank = SELF_LOOP_RANK.get(mode)
    if rank is None:
        return program
    program, count = bench.REPEAT_CFG.subn(
        f'repeat_cfg: RepeatConfig {{ count: 1, rank: {rank}, promotes: False }}', program)
    if count != 1:
        raise ValueError(f'Expected exactly one repeat_cfg to rewrite for {mode}; got {count}')
    return program


@contextmanager
def simulation_slot(cancel):
    """Shared across both runners: at most three DAM fabrics at once."""
    directory = ROOT / 'build/gh33-simulation-slots'
    directory.mkdir(parents=True, exist_ok=True)
    handles = [(directory / f'{i}.lock').open('a') for i in range(3)]
    selected = None
    try:
        while selected is None:
            if cancel.is_set():
                raise RuntimeError('Simulation cancelled while waiting for a slot')
            for handle in handles:
                try:
                    fcntl.flock(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
                    selected = handle
                    break
                except BlockingIOError:
                    continue
            if selected is None:
                time.sleep(.2)
        yield
    finally:
        if selected is not None:
            fcntl.flock(selected, fcntl.LOCK_UN)
        for handle in handles:
            handle.close()


def write_json(path, value):
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_text(json.dumps(value, indent=2) + '\n')
    temporary.replace(path)


def snapshot(destination):
    destination.mkdir(parents=True)
    for name in ('src', 'test', 'res', 'dpi', 'sim/dam/node', 'sim/dam/build'):
        shutil.copytree(ROOT / name, destination / name,
                        ignore=shutil.ignore_patterns('__pycache__'))
    (destination / 'bsc-contrib').symlink_to(ROOT / 'bsc-contrib', target_is_directory=True)
    shutil.copy2(ROOT / 'Makefile', destination / 'Makefile')


def encode(hardware, program, point):
    generated = hardware / 'build/membench/PMUMaxPerformance.bsv'
    generated.parent.mkdir(parents=True, exist_ok=True)
    generated.write_text(program)
    (point / 'program.bsv').write_text(program)
    bench.run_logged(['make', 'lightning', f'TOPFILE={generated.relative_to(hardware)}',
                      'TOPMODULE=mkPackedConfigsSmoke', 'NPROC=2', f'BSC_DEFS={FLAGS}'],
                     hardware, point / 'encode.log', 1800)
    shutil.copy2(hardware / 'instructions.hex', point / 'instructions.hex')


def simulate(driver, model, point, timeout, cancel):
    config = dict(**{k: v for k, v in TOPOLOGY.items() if k != 'backend'},
                  instructions=str(point / 'instructions.hex'), data_dir=str(point),
                  run_dir=str(point / 'sim'), model=str(model / 'node'),
                  credits=1, period=1, bypass=False, max_cycles=2000000,
                  epoch_cycles=256, quiet_cycles=1100)
    write_json(point / 'runtime.json', config)
    with simulation_slot(cancel):
        bench.run_logged([str(driver), 'fabric', str(point / 'runtime.json')],
                         ROOT, point / 'simulation.log', timeout, cancel=cancel)
    report = json.loads((point / 'sim/report.json').read_text())
    if report['grid'] != [4, 4] or report['grid_n'] != 1 or len(report['nodes']) != 16:
        raise ValueError('Unexpected simulation topology')
    return report


def compress_logs(point):
    for path in (point / 'sim').glob('chip_*.log'):
        with path.open('rb') as src, gzip.open(str(path) + '.gz', 'wb', compresslevel=1) as dst:
            shutil.copyfileobj(src, dst)
        path.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--work', type=Path, required=True)
    parser.add_argument('--self-loop-baseline', action='store_true',
                        help='Deprecated no-op: every mode now uses an internal token loop')
    parser.add_argument('--jobs', type=int, default=3)
    parser.add_argument('--timeout', type=float, default=1800)
    parser.add_argument('--mode', action='append', choices=sorted(bench.MODES),
                        help='Sweep only these modes (repeatable; default: all of them)')
    args = parser.parse_args()
    if not 1 <= args.jobs <= 3 or args.timeout <= 0:
        parser.error('jobs must be 1..3 and timeout must be positive')
    modes = {name: spec for name, spec in bench.MODES.items()
             if args.mode is None or name in args.mode}
    out, hardware = args.output.resolve(), args.work.resolve()
    out.mkdir(parents=True, exist_ok=False)
    snapshot(hardware)
    os.environ.update(DAM_BUILD_JOBS='8', DAM_MOCK_TENSOR_READS='1', DAM_MOCK_TENSOR_WRITES='1')
    # The model records the topology it was compiled for, and the runtime
    # rejects a mismatch. Build for the 4x4 this sweep declares in TOPOLOGY
    # and FLAGS, not the 2x2 default.
    model = backend.ensure_model(ROOT, 1, 2, 4,
                                 grid_x=TOPOLOGY['grid_x'], grid_y=TOPOLOGY['grid_y'])
    driver = backend.ensure_driver(ROOT)
    provenance = dict(**TOPOLOGY, revision=subprocess.check_output(
        ['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip(),
        source_sha256={str(p.relative_to(ROOT)): backend.digest(p) for p in backend.source_files(ROOT)},
        model_sha256=backend.digest(model / 'node.so'), driver_sha256=backend.digest(driver),
        model=str(model), driver=str(driver), command=sys.argv, modes=sorted(modes),
        token_path='self-loop', token_loop='internal',
        self_loop_ranks=SELF_LOOP_RANK,
        scope_note='External token loops are out of scope (interconnect latency) and '
                   'are not measured. Every point below is an internal self loop, or -- for '
                   'passthrough -- a self-draining read path with no token stream at all.',
        harness_sha256={name: backend.digest(hardware / 'test' / name) for name in
                        ('run_throughput_sweep.py',)},
        payload_note='Existing-mode tensor reads are mocked to zero, as in the preceding DAM sweep. '
                     'Payload/count checks cannot detect reordering of identical zero tiles.')
    write_json(out / 'provenance.json', provenance)
    bench.SAVE = re.compile(r'VC Interconnect -> CU \[Port\s+0\]\s+\([^)]*\) to \(5,\s*11\):')
    source = (hardware / bench.PROGRAM).read_text().replace(
        'x: fromInteger(4), y: fromInteger(9)', 'x: fromInteger(5), y: fromInteger(11)').replace(
        'x: fromInteger(5), y: fromInteger(9)', 'x: fromInteger(4), y: fromInteger(11)')
    lock, cancel = threading.Lock(), threading.Event()
    total = sum(len(spec['limits']) * len(spec['sizes']) for spec in modes.values())
    status = dict(state='running', total=total, completed=0, active=[], failures=[],
                  modes=sorted(modes), **TOPOLOGY)
    write_json(out / 'status.json', status)

    def run(mode, limit, size, point, group, results):
        name = f'{mode}/limit{limit}/n{size}'
        with lock:
            status['active'].append(name)
            write_json(out / 'status.json', status)
        try:
            start = time.monotonic()
            report = simulate(driver, model, point, args.timeout, cancel)
            with (point / 'sim/chip_9.log').open() as log:
                metrics = bench.measure(log, {port: bench.MODES[mode][port](size) for port in ('save', 'read')})
                log.seek(0)
                correctness = bench.validate_payloads(log, size, mode, scalar_width=TOPOLOGY['scalar_bits'])
                log.seek(0)
                boundaries = bench.validate_boundaries(log, size, mode)
            value = dict(tiles=size, token_loop='internal', **metrics,
                         payload_correctness=correctness, boundary_correctness=boundaries,
                         execution_cycles=report['execution_cycles'], simulation_seconds=time.monotonic()-start)
            compress_logs(point)
            with lock:
                results['points'].append(value)
                bench.write_results(group, results)
                status['completed'] += 1
                print(status['completed'], name, metrics, flush=True)
        except Exception as exc:
            with lock:
                status['failures'].append(dict(case=name, error=str(exc)))
                print('FAIL', name, str(exc), flush=True)
        finally:
            with lock:
                status['active'].remove(name)
                write_json(out / 'status.json', status)

    with ThreadPoolExecutor(max_workers=args.jobs) as pool:
        pending = []
        try:
            for mode, spec in modes.items():
                for limit in spec['limits']:
                    group = out / ('' if mode == 'baseline' else mode) / f'storage_limit_{limit}'
                    group.mkdir(parents=True)
                    results = dict(mode=mode, storage_limit=limit, system='dam', points=[],
                                   topology=TOPOLOGY, model_sha256=provenance['model_sha256'])
                    for size in spec['sizes']:
                        point = group / f'tiles_{size:04}'
                        point.mkdir()
                        program = apply_self_loop(
                            bench.parameterize(source, size, limit, mode), mode)
                        encode(hardware, program, point)
                        pending.append(pool.submit(run, mode, limit, size, point, group, results))
            for future in as_completed(pending):
                future.result()
        except BaseException as exc:
            cancel.set()
            status['failures'].append(dict(stage='encoding/orchestration', error=str(exc)))
            raise
        finally:
            status['state'] = 'complete' if status['completed'] == total and not status['failures'] else 'failed'
            write_json(out / 'status.json', status)
    return int(status['state'] != 'complete')


if __name__ == '__main__':
    raise SystemExit(main())
