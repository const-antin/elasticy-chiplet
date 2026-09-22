#!/usr/bin/env python3
"""Run focused synthesized-PMU regressions with shared scalar1 Bluesim/O0 artifacts.

Uses the existing non-passthrough MemoryUnit fixtures, so both the adapter and
its synthesized PMU instance are exercised. Run only after the core build has
released --build-dir; concurrent BSC writers to that directory are unsupported.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import time

ROOT = Path(__file__).resolve().parents[2]
HW = ROOT / 'elasticy'
CASES = {
    'read_ii1': ('PMUReadIssueIntervalTest', 'mkPMUReadIssueIntervalTest',
                 'PASSED: 511 back-to-back beats; read II reaches 1.'),
    'retirement': ('PMUTokenRetirementTest', 'mkPMUTokenRetirementTest',
                   'PASS: token retirement repeats=1 backpressure=0 outputs=128 and end'),
    'retirement_backpressure': ('PMUTokenRetirementTest', 'mkPMUTokenRetirementBackpressureTest',
                                'PASS: token retirement repeats=1 backpressure=1 outputs=128 and end'),
    'retirement_repeat': ('PMUTokenRetirementTest', 'mkPMUTokenRetirementRepeatTest',
                         'PASS: token retirement repeats=4 backpressure=1 outputs=512 and end'),
    'input_completion': ('PMUInputCompletionTest', 'mkPMUInputCompletionTest',
                         'PASS: accumulator consumed all input Ends before Shuffle reconfiguration'),
    'replay_order': ('PMUReplayOrderTest', 'mkPMUReplayOrderTest',
                     'PASS 768 replay outputs in order'),
    'accum_end': ('SynthPMUAccumEndRetirementTest', 'mkSynthPMUAccumEndRetirementTest',
                  'PASS: PMU End retirement close_cycle=6'),
}


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def manifest_digest(manifest):
    return hashlib.sha256(json.dumps(manifest, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def source_manifest(bsc):
    # Include every production/contrib BSV source, not only regex-discovered
    # imports: conditional imports and added helper packages must invalidate it.
    sources = {p for tree in ['src', 'res', 'bsc-contrib/Libraries']
               for p in (HW/tree).rglob('*.bsv')}
    sources.update(HW/'test'/f'{case[0]}.bsv' for case in CASES.values())
    return {'source_digests': {str(p.relative_to(ROOT)): digest(p) for p in sorted(sources)},
            'runner_sha256': digest(Path(__file__)), 'bsc_sha256': digest(Path(bsc)),
            'build': {'scalar_bits': 1, 'grid_n': 1, 'chiplet_system': True, 'native_opt_level': 0}}


def check_sources(manifest):
    for name, expected in manifest['source_digests'].items():
        if digest(ROOT/name) != expected:
            raise RuntimeError(f'source changed during test invocation: {name}')


def aggregate_results(regressions):
    """Keep independently fingerprinted source revisions in separate groups."""
    groups = {}
    paths = list(regressions.glob('*/result.json')) + list(regressions.glob('runs/*/*/result.json'))
    for path in sorted(paths):
        record = json.loads(path.read_text())
        identity = record.get('source_digest')
        provenance = record.get('provenance_status', 'legacy_missing_source_manifest')
        # Never silently turn unbound evidence into a source-matched result.
        key = (identity, provenance)
        group = groups.setdefault(key, {'source_digest': identity,
                                       'provenance_status': provenance, 'cases': []})
        group['cases'].append({**record, 'result_file': str(path.resolve())})
    result = {'schema_version': 2, 'source_groups': list(groups.values())}
    (regressions/'results.json').write_text(json.dumps(result, indent=2)+'\n')
    return result


def validate_output(output, marker):
    if re.search(r'\b(?:FAIL(?:ED)?|FATAL|MISMATCH)\b', output):
        raise RuntimeError('simulation reported failure')
    if marker not in output:
        raise RuntimeError(f'missing required success marker: {marker}')


def run(command, log, env, timeout):
    log.with_suffix('.command.txt').write_text(shlex.join(command) + '\n')
    with log.open('w') as stream:
        subprocess.run(command, cwd=ROOT, env=env, stdout=stream,
                       stderr=subprocess.STDOUT, check=True, timeout=timeout)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, default=Path(__file__).parent/'hardware-build/synth-pmu')
    parser.add_argument('--case', action='append', choices=CASES)
    parser.add_argument('--timeout', type=int, default=1800)
    parser.add_argument('--bsc', default=os.environ.get('BSC') or shutil.which('bsc'))
    args = parser.parse_args()
    if not args.bsc:
        parser.error('set BSC or pass --bsc')
    args.bsc = str(Path(shutil.which(args.bsc) or args.bsc).resolve())
    adapter = HW/'src/SCU/elements/ReconfigurableMemoryUnit.bsv'
    if not re.search(r'\bpmu\s*<-\s*mkSynthBSV_PMU\s*\(', adapter.read_text()):
        parser.error('MemoryUnit must instantiate mkSynthBSV_PMU; refusing old-core evidence')
    build = args.build_dir.resolve()
    build.mkdir(parents=True, exist_ok=True)
    manifest = source_manifest(args.bsc)
    identity = manifest_digest(manifest)
    regressions = build/'regressions'
    manifests = regressions/'manifests'
    manifests.mkdir(parents=True, exist_ok=True)
    manifest_path = manifests/f'{identity}.json'
    manifest_path.write_text(json.dumps(manifest, indent=2)+'\n')
    paths = sorted({str(p.parent) for tree in ['src', 'res', 'bsc-contrib/Libraries']
                    for p in (HW/tree).rglob('*.bsv')})
    common = [args.bsc, '+RTS', '-K3G', '-RTS', '-sim', '-cpp', '-Xcpp', '-Wno-invalid-pp-token',
              '-aggressive-conditions', '-steps', '20000000',
              '-D', 'CHIPLET_SYSTEM', '-D', 'CHIPLET_GRID_N=1', '-D', 'SIM_SCALAR_BITS=1',
              '-bdir', str(build), '-simdir', str(build), '-info-dir', str(build),
              '-p', ':'.join(['+', str(HW/'test'), *paths])]
    env = dict(os.environ, LC_ALL='C')
    for name in args.case or CASES:
        source, top, marker = CASES[name]
        output = regressions/'runs'/identity/name
        output.mkdir(parents=True, exist_ok=True)
        started = time.time()
        record = {'case': name, 'top': top, 'status': 'running', 'scalar_bits': 1,
                  'native_opt_level': 0, 'adapter_sha256': digest(adapter),
                  'source_digest': identity, 'source_manifest': str(manifest_path),
                  'provenance_status': 'pre_run_full_bsv_manifest',
                  'source_digests': {path: manifest['source_digests'][path] for path in (
                      'elasticy/src/SMU/SynthBSV_PMU.bsv', 'elasticy/src/SMU/BSV_PMU.bsv',
                      'elasticy/src/SCU/elements/ReconfigurableMemoryUnit.bsv', f'elasticy/test/{source}.bsv')},
                  'artifact_dir': str(output)}
        (output/'result.json').write_text(json.dumps(record, indent=2)+'\n')
        aggregate_results(regressions)
        try:
            check_sources(manifest)
            print(f'BUILD {name}', flush=True)
            run([*common, '-u', '-show-schedule', '-g', top, str(HW/'test'/f'{source}.bsv')],
                output/'compile.log', env, args.timeout)
            run([*common, '-e', top, '-Xc++', '-O0', '-Xc++', '-fbracket-depth=4096',
                 '-parallel-sim-link', '2', '-o', str(output/'test')],
                output/'link.log', env, args.timeout)
            core_source = build/'mkSynthBSV_PMU.cxx'
            core_bytes = core_source.read_bytes()
            record['synth_pmu_cpp'] = {'bytes': len(core_bytes), 'lines': core_bytes.count(b'\n')}
            print(f'CORE C++ {record["synth_pmu_cpp"]}', flush=True)
            # BSC declares submodule instances in the generated header.
            generated = build/f'{top}.h'
            if 'MOD_mkSynthBSV_PMU ' not in generated.read_text():
                raise RuntimeError('generated test does not contain the synthesized PMU boundary')
            run([str(output/'test')], output/'run.log', env, args.timeout)
            validate_output((output/'run.log').read_text(), marker)
            check_sources(manifest)
            record['status'] = 'passed'
        except Exception as exc:
            record.update(status='failed', error=str(exc))
        record['wall_seconds'] = time.time()-started
        (output/'result.json').write_text(json.dumps(record, indent=2)+'\n')
        aggregate_results(regressions)
        print(f"{record['status'].upper()} {name}: {record.get('error', marker)}", flush=True)
        if record['status'] != 'passed':
            raise SystemExit(1)


if __name__ == '__main__':
    main()
