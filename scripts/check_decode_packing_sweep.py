#!/usr/bin/env python3
"""Fresh default-policy decode sweep against an isolated, frozen DAM hardware build.

Run with the step_tl Python environment. The hardware snapshot must contain
Makefile/src/res/dpi/bsc-contrib, model/{node,node.so,model.json,stackfix.dylib},
and elasticy-dam. No repository hardware files are written. Each case retains
its inputs, compiler output, configuration, metrics and compressed full traces.
"""
import argparse
import concurrent.futures
import gzip
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tarfile
import threading
import time

import numpy as np

ROOT = Path(__file__).resolve().parents[1]
OC = re.compile(rb'\[OC_CREDIT\] cc=(\d+) rd_grants=(\d+) rd_stalls=(\d+) wr_grants=(\d+) wr_stalls=(\d+)')


def sha(path):
    with path.open('rb') as source:
        return hashlib.file_digest(source, 'sha256').hexdigest()


def write_json(path, value):
    temporary = path.with_suffix(path.suffix + '.tmp')
    temporary.write_text(json.dumps(value, indent=2) + '\n')
    temporary.replace(path)


def run(command, cwd, env, log, timeout):
    started = time.monotonic()
    with log.open('w') as stream:
        stream.write(json.dumps({'argv': list(map(str, command)), 'cwd': str(cwd)}) + '\n')
        stream.flush()
        child = subprocess.Popen(list(map(str, command)), cwd=cwd, env=env,
                                 stdout=stream, stderr=subprocess.STDOUT,
                                 start_new_session=True)
        try:
            rc = child.wait(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(child.pid, signal.SIGTERM)
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(child.pid, signal.SIGKILL)
                child.wait()
            raise RuntimeError(f'timeout after {timeout}s: {log}')
    if rc:
        raise RuntimeError(f'exit {rc}: {log}')
    return round(time.monotonic() - started, 3)


def counters(case, done):
    rows, last_events = [], 0
    for path in sorted((case / 'sim').glob('chip_*.log')):
        final = None
        with path.open('rb') as stream:
            for line in stream:
                if b'[OC_CREDIT]' in line:
                    match = OC.search(line)
                    if match:
                        final = list(map(int, match.groups()))
                last_events += line.count(b'is_last=1')
        if final is None:
            raise RuntimeError(f'missing credit counters: {path}')
        if final[0] < done:
            raise RuntimeError(f'counter sample predates completion: {path}')
        rows.append(dict(chip=path.stem, sample_cycle=final[0],
                         rd_grants=final[1], rd_stalls=final[2],
                         wr_grants=final[3], wr_stalls=final[4]))
    if len(rows) != 16:
        raise RuntimeError(f'expected 16 chip reports, got {len(rows)}')
    return rows, last_events


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out-dir', type=Path, required=True)
    parser.add_argument('--hardware-snapshot', type=Path, required=True)
    parser.add_argument('--batch', type=int, default=32)
    parser.add_argument('--jobs', type=int, default=2)
    parser.add_argument('--timeout', type=int, default=3600)
    parser.add_argument('--max-cycles', type=int, default=2000000)
    args = parser.parse_args()
    output = args.out_dir.resolve()
    hardware = args.hardware_snapshot.resolve()
    output.mkdir(parents=True, exist_ok=False)
    (output / 'tools').mkdir()
    pnr = output / 'tools/pnr'
    shutil.copy2(ROOT / 'hwsim/target/release/pnr', pnr)
    shutil.copy2(__file__, output / 'tools/sweep.py')
    clean = {k: v for k, v in os.environ.items()
             if not k.startswith(('ELASTICY_', 'HWSIM_', 'DAM_', 'FD_', 'MASK_'))}
    clean.update(LC_ALL='C', LANG='C', PYTHONUNBUFFERED='1')
    fabric = dict(HWSIM_CHIPLET_GRID_X='4', HWSIM_CHIPLET_GRID_Y='4', HWSIM_CHIPLET_GRID_N='1')
    imports = (hardware / 'src/System/ModernHeteroSystemImports.bsv').read_text()
    peak = int(re.search(r'typedef\s+(\d+)\s+OFFCHIP_READ_REFILL_PER_CYCLE', imports)[1])
    sources = {}
    for directory in ['hwsim/src', 'step_tl/src', 'step_tl/end_to_end', 'example/programs']:
        for path in sorted((ROOT / directory).rglob('*')):
            if path.is_file() and path.suffix in ('.rs', '.py', '.proto'):
                sources[str(path.relative_to(ROOT))] = sha(path)
    with tarfile.open(output / 'compiler-sources.tar.gz', 'w:gz') as archive:
        for name in sources:
            archive.add(ROOT / name, arcname=name)
    hardware_hashes = {str(p.relative_to(hardware)): sha(p)
                       for p in sorted((hardware / 'src').rglob('*.bsv'))}
    for name in ['model/node', 'model/node.so', 'model/model.json', 'model/stackfix.dylib', 'elasticy-dam']:
        hardware_hashes[name] = sha(hardware / name)
    manifest = dict(batch=args.batch, scales=[1, 2, 4], chunks=[1, 2, 4, 8, 16],
                    naive=True, grid=[4, 4], grid_n=1, scalar_bits=4,
                    packing_seed=42, packing_proposals=20000,
                    placement_seed=42, placement_proposals_per_phase=50000,
                    hardware_snapshot=str(hardware), hardware_sha256=hardware_hashes,
                    compiler_sources_sha256=sources, pnr_sha256=sha(pnr),
                    read_refill_per_pool=peak, offchip_pools=16,
                    mock_tensor_reads=True, mock_tensor_writes=True,
                    max_cycles=args.max_cycles, timeout_seconds=args.timeout,
                    python=sys.executable,
                    git_head=subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=ROOT, text=True).strip())
    write_json(output / 'manifest.json', manifest)
    results, lock = {}, threading.Lock()

    def publish(row):
        with lock:
            results[row['case']] = row
            write_json(output / 'results.json', results)
            lines = ['# Default-policy decode packing sweep', '',
                     f'Batch {args.batch}; scale 1/2/4; 4x4 GRID_N=1 chiplets; seed 42; default search budgets.',
                     'Hardware snapshot and compiler hashes: `manifest.json`. Every row is a fresh first attempt.', '',
                     '| Scale | Config | Status | Cycles | KV tiles walked | Cycles/tile | Reads/tile | Read util (modeled pools) | Read stall |',
                     '|---:|---|---|---:|---:|---:|---:|---:|---:|']
            for key in sorted(results, key=lambda k: (results[k]['scale'], results[k]['chunks'] or 0)):
                r = results[key]
                def fmt(k, percent=False):
                    value = r.get(k)
                    return '—' if value is None else f'{value:,.2f}' + ('%' if percent else '')
                lines.append(f"| {r['scale']} | {r['config']} | {r['status']} | {r.get('cycles', '—')} | {r.get('tiles_walked', '—')} | {fmt('cycles_per_tile')} | {fmt('reads_per_tile')} | {fmt('read_util_percent', True)} | {fmt('read_stall_percent', True)} |")
            lines += ['', 'Cycles exclude configuration startup. KV tiles walked is the per-request sum, before replication over heads, as in the historical tables.',
                      f'Read utilization = total grants / ({16 * peak} × execution cycles): 16 independent pools at {peak} grants/cycle each. This is modeled aggregate utilization, **not chip-wide HBM utilization** (issue #49).',
                      'Grant/stall counters are sampled after global completion; the final quiet suffix exceeds their 1,024-cycle reporting interval.',
                      'Hardware completion checks use mocked tensor payloads and do not validate numerical attention results.',
                      'Historical single-pool utilization and timings are not directly comparable to this chiplet backend.',
                      'Full chip traces are gzip-compressed after extraction. Failures retain logs and are never replaced by successful retries.']
            (output / 'results.md').write_text('\n'.join(lines) + '\n')
        print(f"{row['case']}: {row['status']} cycles={row.get('cycles', '-')} {row.get('error', '')}", flush=True)

    def simulate(case, row, env):
        try:
            config = dict(scalar_bits=4, grid_x=4, grid_y=4, grid_n=1,
                          instructions=str(case / 'step/instructions.hex'), data_dir=str(case / 'step'),
                          run_dir=str(case / 'sim'), model=str(hardware / 'model/node'),
                          credits=1, period=1, bypass=False, max_cycles=args.max_cycles,
                          epoch_cycles=256, quiet_cycles=1100)
            write_json(case / 'runtime.json', config)
            run([hardware / 'elasticy-dam', 'fabric', case / 'runtime.json'], ROOT,
                dict(env, DAM_MOCK_TENSOR_READS='1', DAM_MOCK_TENSOR_WRITES='1'),
                case / 'simulation.log', args.timeout)
            report = json.loads((case / 'sim/report.json').read_text())
            if 'Chiplet test complete' not in (case / 'simulation.log').read_text():
                raise RuntimeError('runtime returned without completion marker')
            rows, last_events = counters(case, report['global_done_cycle'])
            cycles = report['execution_cycles']
            grants = sum(r['rd_grants'] for r in rows)
            stalls = sum(r['rd_stalls'] for r in rows)
            row.update(status='PASS', cycles=cycles, global_done_cycle=report['global_done_cycle'],
                       simulated_cycles=report['simulated_cycles'],
                       wall_seconds=report['wall_seconds'], counters=rows, rd_grants=grants,
                       rd_stalls=stalls, wr_grants=sum(r['wr_grants'] for r in rows),
                       wr_stalls=sum(r['wr_stalls'] for r in rows), scan_last_events=last_events,
                       cycles_per_tile=cycles / row['tiles_walked'],
                       reads_per_tile=grants / row['tiles_walked'],
                       read_util_percent=100 * grants / (16 * peak * cycles),
                       read_stall_percent=100 * stalls / (grants + stalls) if grants + stalls else 0,
                       boundary_transfers=report['boundary_transfers'])
        except Exception as error:
            row.update(status='SIMULATION_FAIL', error=str(error))
        # Preserve full traces without allowing the sweep to exhaust disk space.
        for path in sorted((case / 'sim').glob('chip_*.log')):
            with path.open('rb') as source, gzip.open(str(path) + '.gz', 'wb', compresslevel=1) as target:
                shutil.copyfileobj(source, target, 1024 * 1024)
            path.unlink()
        write_json(case / 'result.json', row)
        publish(row)

    futures = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        for scale in [1, 2, 4]:
            for chunks in [None, 1, 2, 4, 8, 16]:
                label = f's{scale}_' + (f'c{chunks}' if chunks else 'naive')
                case = output / label
                case.mkdir()
                program = 'dynamic_combined_elasticy_fa' if chunks else 'dynamic_combined_elasticy'
                row = dict(case=label, scale=scale, chunks=chunks,
                           config=f'FA C={chunks}' if chunks else 'naive', status='COMPILING')
                env = dict(clean, ELASTICY_BATCH=str(args.batch), ELASTICY_SCALE_SEQ=str(scale),
                           ELASTICY_FLASH_DECODE_CHUNKS=str(chunks or 1))
                publish(row.copy())
                try:
                    row['compile_seconds'] = run([sys.executable, ROOT / 'scripts/run_flow.py', program,
                        '-c', '--out-dir', case], ROOT, env, case / 'compile.log', 300)
                    pb = case / f'step/{program}.pb'
                    row['pnr_seconds'] = run([pnr, '--pb', pb, '--out-dir', case / 'hwsim'],
                        ROOT / 'hwsim', dict(env, **fabric), case / 'pnr.log', 300)
                    pc = case / 'hwsim/graph/PackedConfigs.bsv'
                    if not pc.is_file():
                        raise RuntimeError('PnR emitted no PackedConfigs.bsv')
                    plan = case / 'step/dfsim_reader_hex_plan.json'
                    if not plan.is_file():
                        raise RuntimeError('PnR emitted no reader hex plan')
                    run([sys.executable, ROOT / 'scripts/run_flow.py', program, '-x', '--out-dir', case],
                        ROOT, env, case / 'hex.log', 300)
                    if not list((case / 'step').glob('*.hex')):
                        raise RuntimeError('no input hex generated')
                    # These benchmark programs name the KV-length metadata generator 91.
                    lengths = np.load(case / 'step/MetadataGen_91.npy').astype(np.int64)
                    if lengths.shape != (args.batch,) or np.any(lengths <= 0):
                        raise RuntimeError('unexpected KV-length metadata')
                    row['tiles_walked'] = int(lengths.sum())
                    row['kv_lengths'] = lengths.tolist()
                    if chunks and np.any(lengths % chunks):
                        raise RuntimeError('KV metadata not divisible by chunk count')
                    pnr_log = (case / 'pnr.log').read_text()
                    packed = re.search(r'Packing: seed=(\d+), proposals=(\d+), groups=(\d+), overflow=(\d+)', pnr_log)
                    if not packed or tuple(map(int, packed.groups()[:2])) != (42, 20000) or int(packed[4]):
                        raise RuntimeError('packing did not use default seed/budget or exceeded capacity')
                    row['groups'] = int(packed[3])
                    row['phases'] = json.loads((case / 'hwsim/placement_phases.json').read_text())
                    # Encoder build/run is serial because instructions.hex is a build output.
                    row['encode_seconds'] = run(['make', 'lightning', f'TOPFILE={pc}',
                        'TOPMODULE=mkPackedConfigsSmoke', 'BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=4 -D CHIPLET_GRID_Y=4 -D CHIPLET_GRID_N=1 -D SIM_SCALAR_BITS=4',
                        'NPROC=4'], hardware, clean, case / 'encode.log', 600)
                    shutil.copyfile(hardware / 'instructions.hex', case / 'step/instructions.hex')
                    row['artifacts_sha256'] = {str(p.relative_to(case)): sha(p) for p in
                        [pb, pc, case / 'hwsim/graph/bluesim_channel_map.json', *sorted((case / 'step').glob('*.hex'))]}
                    row['status'] = 'SIMULATING'
                    publish(row.copy())
                    futures.append(pool.submit(simulate, case, row, env))
                except Exception as error:
                    row.update(status='PREPARATION_FAIL', error=str(error))
                    write_json(case / 'result.json', row)
                    publish(row)
        for future in concurrent.futures.as_completed(futures):
            future.result()
    print(f'Finished: {sum(r["status"] == "PASS" for r in results.values())}/{len(results)} passed. {output / "results.md"}', flush=True)
    return 0 if all(r['status'] == 'PASS' for r in results.values()) else 1


if __name__ == '__main__':
    sys.exit(main())
