#!/usr/bin/env python3
"""Issue #33: full throughput sweep on the 4x4-node DAM fabric.

The standard fabric is the one-chip design (monolithic-n4-4x4) on the hybrid
VC mesh; --chiplet reproduces the historical sweep of 16 separate chips.
The encoder runs serially in a private source snapshot; DAM runs concurrently.
Results never fall back to an older passing measurement. See status.json for
failures, and provenance.json for the exact source, model and driver hashes.
"""
import argparse
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass, replace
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

DESIGN = 'monolithic-n4-4x4'


@dataclass(frozen=True)
class Fabric:
    """Where a benchmark runs and where its programs place their units.

    On the one-chip design all 16 DAM nodes share one PMU spill network. The
    PMU sits on P0 of node (0,0), beside the seam to node (1,0), so a buffer
    larger than its own node can hold spills across that seam. The chiplet
    layout is 16 separate one-cell chips, each with its own IO ring and
    spill network, as the sweep historically ran.
    """
    chiplet: bool = False
    transport_mode: str = 'hybrid'
    scalar_bits: int = 1
    pmu: tuple = (2, 1)
    io: tuple = (1, 0)
    mask_io: tuple = (0, 1)
    idx_sink: tuple = (7, 0)  # off-node IO Printer for Shuffle bucket-selector output
    node: int = 0  # the DAM node whose log holds the benchmark's units

    @property
    def topology(self):
        return dict(backend='DAM', grid_x=4, grid_y=4, grid_n=1, scalar_bits=self.scalar_bits,
                    transport_mode=self.transport_mode, design='chiplet' if self.chiplet else DESIGN)

    @property
    def flags(self):
        return ('-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=4 -D CHIPLET_GRID_Y=4 -D CHIPLET_GRID_N=1 '
                f'-D SIM_SCALAR_BITS={self.scalar_bits}')

    @property
    def log(self):
        return f'sim/chip_{self.node}.log'

    def save_pattern(self):
        """Fabric data deliveries (pid 0) into the PMU: the benchmark's captured inputs."""
        x, y = self.pmu
        return re.compile(rf'VC Interconnect -> CU \[Port\s+0\]\s+\([^)]*\) to \({x},\s*{y}\):.*?\bpid:\s*0\b')


FABRIC = Fabric()
CHIPLETS = Fabric(chiplet=True, transport_mode='legacy', scalar_bits=4,
                  pmu=(5, 11), io=(4, 11), mask_io=(4, 8), idx_sink=(4, 7), node=9)


def location(x, y):
    return f'x: fromInteger({x}), y: fromInteger({y})'


# The PMU's token output addressed back to its own token input: the external
# loop the program was written for.
TOKEN_SELF_TARGET = ('Cons(tagged Valid TargetLoc{ gpid: GlobalPortID{ sid: StreamID{ id:0, '
                     'compute_type:ComputeType_PMU }, pid: 1 }, location: Location{ x: fromInteger(4), '
                     'y: fromInteger(9) } }, ')


def place(source, fabric):
    """Move PMUMaxPerformance's PMU (4,9) and IO reader (5,9) onto the fabric.

    Every sweep mode loops the PMU's tokens internally or has none (except
    Tag_Shuffle, whose bucket-selector output targets config_idx_sink at (7,9)),
    so an unused token output target is dropped. The hybrid fabric opens a
    connection for every configured target and closes it only on an end token.
    """
    if 'Tag_Shuffle' not in source:
        if source.count(TOKEN_SELF_TARGET) != 1:
            raise ValueError('Expected the PMU token output to target its own token input once')
        source = source.replace(TOKEN_SELF_TARGET, 'Cons(tagged Invalid, ')
    marked = (source
              .replace(location(4, 9), '@PMU@')
              .replace(location(5, 9), '@IO@')
              .replace(location(6, 9), '@MASK_IO@')
              .replace(location(7, 9), '@IDX_SINK@'))
    return (marked
            .replace('@PMU@', location(*fabric.pmu))
            .replace('@IO@', location(*fabric.io))
            .replace('@MASK_IO@', location(*fabric.mask_io))
            .replace('@IDX_SINK@', location(*fabric.idx_sink)))


def mock_reads(root):
    """Mocked reads carry their addresses where the hardware supports it."""
    source = (root / 'src/SCU/elements/AddressStreamFile.bsv').read_text()
    return 'address' if 'mock-tensor-reads-address' in source else '1'


def prepare_models(root, fabric):
    """Build or reuse every node model the fabric needs, concurrently."""
    if fabric.chiplet:
        # The model records the topology it was compiled for, and the runtime
        # rejects a mismatch: build for this 4x4, not the 2x2 default.
        return {'chiplet': backend.ensure_model(root, 1, 2, fabric.scalar_bits, grid_x=4, grid_y=4,
                                                transport_mode=fabric.transport_mode)}
    design, path = backend.resolve_design(dict(grid_n=1, grid_x=4, grid_y=4, design=DESIGN))

    def build(key):
        return key, backend.ensure_model(root, 1, 2, fabric.scalar_bits, 'ordinary', design_path=path,
                                         node_class=key, transport_mode=fabric.transport_mode,
                                         grid_x=4, grid_y=4)
    with ThreadPoolExecutor(max_workers=backend.class_build_workers()) as pool:
        return dict(pool.map(build, design.node_classes()))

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


def encode(hardware, program, point, fabric):
    generated = hardware / 'build/membench/PMUMaxPerformance.bsv'
    generated.parent.mkdir(parents=True, exist_ok=True)
    generated.write_text(program)
    (point / 'program.bsv').write_text(program)
    bench.run_logged(['make', 'lightning', f'TOPFILE={generated.relative_to(hardware)}',
                      'TOPMODULE=mkPackedConfigsSmoke', 'NPROC=2', f'BSC_DEFS={fabric.flags}'],
                     hardware, point / 'encode.log', 1800)
    shutil.copy2(hardware / 'instructions.hex', point / 'instructions.hex')


def simulate(driver, models, point, timeout, cancel, fabric, root=ROOT):
    # Wait past BSV_PMU's post-reset v2p/VPFreeList BRAM scrub
    # (TOTAL_VP_SPACE = SETS(128) + OFFCHIP_SETS(1024) = 1152 cycles) before
    # broadcasting sys.start so reset initialization does not stall the store port.
    config = dict(grid_x=4, grid_y=4, grid_n=1, scalar_bits=fabric.scalar_bits,
                  transport_mode=fabric.transport_mode,
                  instructions=str(point / 'instructions.hex'), data_dir=str(point),
                  run_dir=str(point / 'sim'), credits=1, period=1, max_cycles=2000000,
                  epoch_cycles=256, quiet_cycles=1100, min_start_cycle=1200)
    if fabric.chiplet:
        config.update(model=str(models['chiplet'] / 'node'), bypass=False)
    else:
        # Node seams are on-chip wires: the backend never throttles them.
        config.update(design=DESIGN, opt_level=2)
    write_json(point / 'runtime.json', config)
    with simulation_slot(cancel):
        if fabric.chiplet:
            bench.run_logged([str(driver), 'fabric', str(point / 'runtime.json')],
                             ROOT, point / 'simulation.log', timeout, cancel=cancel)
        else:
            ok, log = backend.run_config(point / 'runtime.json', timeout_secs=timeout,
                                         log_path=point / 'simulation.log', elasticy_root=root)
            if not ok:
                raise RuntimeError(f'DAM run failed; see {log}')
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
    parser.add_argument('--source-revision', help='Base revision of a source-only snapshot; source hashes still record the exact inputs')
    parser.add_argument('--jobs', type=int, default=3)
    parser.add_argument('--timeout', type=float, default=1800)
    parser.add_argument('--mode', action='append', choices=sorted(bench.MODES),
                        help='Sweep only these modes (repeatable; default: all of them)')
    parser.add_argument('--size', action='append', type=int, choices=bench.SIZES,
                        help='Sweep only these chunk sizes N (repeatable; default: each mode\'s full sizes)')
    parser.add_argument('--chiplet', action='store_true',
                        help='Historical layout: 16 separate one-cell chips, legacy VC, 4-bit scalars')
    parser.add_argument('--transport-mode', choices=('legacy', 'hybrid'),
                        help="Override the fabric's VC transport")
    args = parser.parse_args()
    fabric = CHIPLETS if args.chiplet else FABRIC
    if args.transport_mode:
        fabric = replace(fabric, transport_mode=args.transport_mode)
    if not 1 <= args.jobs <= 3 or args.timeout <= 0:
        parser.error('jobs must be 1..3 and timeout must be positive')
    modes = {
        name: (dict(spec, sizes=[s for s in spec['sizes'] if s in args.size]) if args.size else spec)
        for name, spec in bench.MODES.items()
        if args.mode is None or name in args.mode
    }
    out, hardware = args.output.resolve(), args.work.resolve()
    out.mkdir(parents=True, exist_ok=False)
    snapshot(hardware)
    os.environ.update(DAM_BUILD_JOBS='8', DAM_MOCK_TENSOR_READS=mock_reads(ROOT), DAM_MOCK_TENSOR_WRITES='1')
    models = prepare_models(ROOT, fabric)
    driver = backend.ensure_driver(ROOT)
    provenance = dict(**fabric.topology, revision=(args.source_revision or subprocess.check_output(
        ['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip()),
        source_sha256={str(p.relative_to(ROOT)): backend.digest(p) for p in backend.source_files(ROOT)},
        model_sha256={key: backend.digest(model / 'node.so') for key, model in models.items()},
        driver_sha256=backend.digest(driver),
        model={key: str(model) for key, model in models.items()}, driver=str(driver),
        command=sys.argv, modes=sorted(modes), pmu=list(fabric.pmu), io=list(fabric.io),
        token_path='self-loop', token_loop='internal',
        self_loop_ranks=SELF_LOOP_RANK,
        scope_note='External token loops are out of scope (interconnect latency) and '
                   'are not measured. Every point below is an internal self loop, or -- for '
                   'passthrough -- a self-draining read path with no token stream at all.',
        harness_sha256={name: backend.digest(hardware / 'test' / name) for name in
                        ('run_throughput_sweep.py',)},
        payload_note=('Mocked tensor reads carry their byte addresses, so payload checks detect '
                      'lost, duplicated and reordered tiles.' if os.environ['DAM_MOCK_TENSOR_READS'] == 'address'
                      else 'Tensor reads are mocked to zero; payload/count checks cannot detect '
                           'reordering of identical zero tiles.'))
    write_json(out / 'provenance.json', provenance)
    bench.SAVE = fabric.save_pattern()
    raw_source = (hardware / bench.PROGRAM).read_text()
    lock, cancel = threading.Lock(), threading.Event()
    total = sum(len(spec['limits']) * len(spec['sizes']) for spec in modes.values())
    status = dict(state='running', total=total, completed=0, active=[], failures=[],
                  modes=sorted(modes), **fabric.topology)
    write_json(out / 'status.json', status)

    def run(mode, limit, size, point, group, results):
        name = f'{mode}/limit{limit}/n{size}'
        with lock:
            status['active'].append(name)
            write_json(out / 'status.json', status)
        try:
            start = time.monotonic()
            report = simulate(driver, models, point, args.timeout, cancel, fabric)
            with (point / fabric.log).open() as log:
                metrics = bench.measure(log, {port: bench.MODES[mode][port](size) for port in ('save', 'read')})
                log.seek(0)
                correctness = bench.validate_payloads(log, size, mode, scalar_width=fabric.scalar_bits)
                log.seek(0)
                boundaries = bench.validate_boundaries(log, size, mode)
            value = dict(tiles=size, token_loop='internal', **metrics,
                         payload_correctness=correctness, boundary_correctness=boundaries,
                         execution_cycles=report['execution_cycles'],
                         spill_transfers=report.get('spill_transfers'),
                         simulation_seconds=time.monotonic()-start)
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
                                   topology=fabric.topology, model_sha256=provenance['model_sha256'])
                    for size in spec['sizes']:
                        point = group / f'tiles_{size:04}'
                        point.mkdir()
                        program = place(apply_self_loop(
                            bench.parameterize(raw_source, size, limit, mode), mode), fabric)
                        encode(hardware, program, point, fabric)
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
