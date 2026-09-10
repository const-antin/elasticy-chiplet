#!/usr/bin/env python3
"""Run from the retained Lagos snapshot. Isolate instrumentation; reuse Bluesim.

Measures disjoint context elapsed times, not a critical-path decomposition.
By default 6x6 reuses the tiny workload's GRID_N=1 8x8 inputs. For another
GRID_N, --data-root supplies matching instructions and reader hex files for a
fixed placement contained within every tested mesh. Every output is validated.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile

ROOT = Path.cwd()
PROTO = ROOT / 'dam-bluesim-prototype'
EXPECTED = 'c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96'


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def instrument(source):
    source, tail = source.split('    let writer_group = epochs.clone();', 1)
    def replace(old, new):
        nonlocal source
        assert source.count(old) == 1, (old, source.count(old))
        source = source.replace(old, new)

    helper = '''
// Profiling only: per-context counters, no shared locks or per-call logging.
#[derive(Default, Serialize)]
struct BlockingProfile {
    ns: [[u64; 8]; 2],
    calls: [[u64; 8]; 2],
    loop_ns: [u64; 2],
}
macro_rules! measured {
    ($p:ident, $phase:expr, $kind:expr, $body:expr) => {{
        let t = Instant::now();
        let value = $body;
        $p.ns[$phase][$kind] += t.elapsed().as_nanos() as u64;
        $p.calls[$phase][$kind] += 1;
        value
    }};
}
'''
    replace('fn one() -> u32 {', helper + '\nfn one() -> u32 {')
    replace('\n                let mut begin = 0;', '\n                let mut profile = BlockingProfile::default();\n                let mut begin = 0;')
    replace('for cycle in begin..end {', 'for cycle in begin..end {\n                        let phase = usize::from(cycle > start_cycle);\n                        let cycle_t = Instant::now();')
    for old, kind in [
        ('control.peek()', 0), ('rx.peek()', 1),
        ('available(tx, time, &group, &mut report.pending_polls)?', 2),
        ('worker.step(opcode, words, &incoming, &ready)?', 3),
        ('input[*lane as usize].as_ref().unwrap().dequeue(time)?', 4),
        ('time.incr_cycles(1)', 6),
    ]:
        replace(old, f'measured!(profile, phase, {kind}, {old})')
    old = '''output[lane].as_ref().unwrap().enqueue(
                                    time,
                                    ChannelElement::new(time.tick() + 1, Flit(words.clone())),
                                )?'''
    replace(old, f'measured!(profile, phase, 5, {old})')
    replace('measured!(profile, phase, 6, time.incr_cycles(1));',
            'measured!(profile, phase, 6, time.incr_cycles(1));\n                        profile.loop_ns[phase] += cycle_t.elapsed().as_nanos() as u64;')
    replace('if group.arrive(index, begin, history)? {',
            'if measured!(profile, usize::from(end > start_cycle + 1), 7, group.arrive(index, begin, history)?) {')
    replace('worker.finish()?;', '''fs::write(cfg.run_dir.join(format!("blocking_{index}.json")), serde_json::to_vec(&profile)?)?;
                worker.finish()?;''')
    return source + '    let writer_group = epochs.clone();' + tail


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--grid-n', type=int, default=1)
    parser.add_argument('--data-root', type=Path, help='Directory containing prepared hex inputs for this GRID_N')
    args = parser.parse_args()
    if args.grid_n != 1 and args.data_root is None:
        parser.error('GRID_N other than 1 requires matching --data-root')
    sys.path.insert(0, str(ROOT / 'scripts'))
    import dam_backend
    session = Path(tempfile.mkdtemp(prefix=f'blocking-n{args.grid_n}-', dir=ROOT / 'results'))
    print(f'Results: {session}', flush=True)
    crate = session / 'driver'
    crate.mkdir()
    shutil.copytree(PROTO / 'src', crate / 'src')
    shutil.copytree(PROTO / 'dam', crate / 'dam', ignore=shutil.ignore_patterns('.git', 'target'))
    dam_manifest = crate / 'dam/Cargo.toml'
    dam_manifest.write_text(re.sub(r'\[\[bench\]\][^\[]*', '', dam_manifest.read_text()))
    manifest = (PROTO / 'Cargo.toml').read_text().replace('name = "dam-bluesim-demo"', 'name = "dam-blocking-profile"')
    (crate / 'Cargo.toml').write_text(manifest)
    shutil.copy2(PROTO / 'Cargo.lock', crate / 'Cargo.lock')
    (crate / 'src/fabric.rs').write_text(instrument((crate / 'src/fabric.rs').read_text()))
    subprocess.run(['cargo', '+1.88.0', 'build', '--release', '--offline', '--manifest-path', str(crate / 'Cargo.toml'), '--target-dir', str(PROTO / 'target')], check=True)
    model, = [p.parent for p in (PROTO / 'build/node-cache').glob('*/cache.json') if dam_backend.valid_cache(p.parent, p.parent.name) and json.loads((p.parent / 'model.json').read_text())['grid_n'] == args.grid_n]
    original = PROTO / 'target/release/dam-bluesim-demo'
    profiled = PROTO / 'target/release/dam-blocking-profile'
    artifacts = [model / name for name in dam_backend.artifact_names()] + [original, profiled]
    hashes = {str(p): digest(p) for p in artifacts}
    samples = []
    logical_baselines = {}
    for repetition in range(3):
        grids = [4, 6, 8] if repetition % 2 == 0 else [8, 6, 4]
        for n in grids:
            modes = ['baseline', 'profile'] if repetition % 2 == 0 else ['profile', 'baseline']
            for mode in modes:
                directory = session / f'{repetition + 1}-{n}x{n}-{mode}'
                data = directory / 'data'
                data.mkdir(parents=True)
                source = args.data_root or ROOT / f'example/out/dam_flow_n1_{8 if n == 6 else n}x{8 if n == 6 else n}/step'
                for p in source.glob('*.hex'):
                    if p.name != '23.hex':
                        shutil.copy2(p, data / p.name)
                config = dict(grid_x=n, grid_y=n, grid_n=args.grid_n, model=str(model / 'node'), instructions=str(data / 'instructions.hex'), data_dir=str(data), run_dir=str(directory), credits=1, period=1, bypass=False, max_cycles=1000000, epoch_cycles=256, quiet_cycles=20)
                cfg = directory / 'config.json'
                cfg.write_text(json.dumps(config))
                command = ['taskset', '-c', '0-71', str(original if mode == 'baseline' else profiled), 'fabric', str(cfg)]
                assert dam_backend.run_process(command, ROOT, directory / 'driver.log', 1800) == 0, directory
                assert not dam_backend.merge_logs(directory, directory / 'merged.log', n*n), directory
                assert digest(data / '23.hex') == EXPECTED, directory
                report = json.loads((directory / 'report.json').read_text())
                assert report['grid_n'] == args.grid_n and report['grid'] == [n, n]
                assert len(report['nodes']) == n*n
                assert len({v['pid'] for v in report['nodes']}) == n*n
                assert all(v['location_acknowledged'] and v['configs_written'] == 23 and v['simulated_cycles'] == report['simulated_cycles'] and v['start_cycle'] == report['start_cycle'] for v in report['nodes'])
                logical = {k: report[k] for k in ['simulated_cycles', 'start_cycle', 'global_done_cycle', 'boundary_transfers']}
                assert logical == logical_baselines.setdefault(n, logical)
                assert report['observed_quiet_cycles'] >= 20
                cpu = 0
                for i in range(n*n):
                    matches = re.findall(r'DAM_NODE_TIMING cpu_ns=(\d+)', (directory / f'chip_{i}.log').read_text())
                    assert len(matches) == 1
                    cpu += int(matches[0]) / 1e9
                sample = dict(grid=n, mode=mode, repetition=repetition + 1, run_dir=str(directory), wall_seconds=report['wall_seconds'], worker_cpu_seconds=cpu, **logical)
                if mode == 'profile':
                    counters = [json.loads((directory / f'blocking_{i}.json').read_text()) for i in range(n*n)]
                    sample['phase_ns'] = [[sum(c['ns'][p][k] for c in counters) for k in range(8)] for p in range(2)]
                    sample['phase_calls'] = [[sum(c['calls'][p][k] for c in counters) for k in range(8)] for p in range(2)]
                    sample['phase_loop_ns'] = [sum(c['loop_ns'][p] for c in counters) for p in range(2)]
                    assert all(sum(c['ns'][p][:7]) <= c['loop_ns'][p] for c in counters for p in range(2))
                samples.append(sample)
                (session / 'samples.json').write_text(json.dumps(samples, indent=2))
                print(f'PASS {n}x{n} {mode} {repetition + 1}: {report["wall_seconds"]:.3f}s', flush=True)
    assert hashes == {str(p): digest(p) for p in artifacts}
    summary = dict(validation='PASS', grid_n=args.grid_n, data_root=str(args.data_root) if args.data_root else None, affinity='0-71 (72 physical cores, no SMT)', categories=['control_peek', 'input_peek', 'output_available', 'worker_step', 'dequeue', 'enqueue', 'time_publish', 'epoch_arrive'], phases=['startup_through_start', 'after_start'], artifact_sha256=hashes, samples=samples)
    (session / 'summary.json').write_text(json.dumps(summary, indent=2) + '\n')
    print(f'SUMMARY {session / "summary.json"}', flush=True)


if __name__ == '__main__':
    main()
