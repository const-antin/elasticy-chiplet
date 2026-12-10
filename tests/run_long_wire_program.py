#!/usr/bin/env python3
"""Run an unchanged encoded Counter/Printer program on two fabric backends."""
import argparse
import hashlib
import json
import os
import re
from pathlib import Path
import shutil
import subprocess
import sys


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, required=True)
    parser.add_argument('--bsc-contrib', type=Path, required=True)
    parser.add_argument('--backend', choices=('baseline', 'hybrid'), required=True)
    parser.add_argument('--short', action='store_true')
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1]
    out = args.build_dir.resolve()
    out.mkdir(parents=True, exist_ok=True)
    # Separate caches: BSC -u alone does not track changed preprocessor flags.
    signature = {'backend': args.backend, 'short': args.short}
    stamp = out / 'variant.json'
    if stamp.exists() and json.loads(stamp.read_text()) != signature:
        raise SystemExit('Build directory belongs to another variant; use a new directory')
    stamp.write_text(json.dumps(signature))
    paths = {str(p.parent) for p in (root / 'elasticy/src').rglob('*.bsv')}
    paths.update(str(p.parent) for p in args.bsc_contrib.rglob('*.bsv'))
    paths.add(str(root / 'hardware/test/System'))
    common = [shutil.which('bsc') or 'bsc', '+RTS', '-K256M', '-RTS', '-sim', '-cpp',
              '-Xcpp', '-Wno-invalid-pp-token', '-aggressive-conditions',
              '-show-schedule', '-show-elab-progress', '-bdir', str(out),
              '-simdir', str(out), '-info-dir', str(out), '-p', '+:' + ':'.join(sorted(paths))]
    if args.short:
        common += ['-D', 'LONG_WIRE_SHORT']
    if args.backend == 'hybrid':
        common += ['-D', 'HYBRID_VC']
    env = dict(os.environ, LC_ALL='C', CXX=str(root / 'hardware/res/bsc_cxx_wrapper.sh'))

    def run(label, command):
        print(label, flush=True)
        (out / (label + '.command')).write_text('\n'.join(command) + '\n')
        log = out / (label + '.log')
        with log.open('w') as stream:
            result = subprocess.run(command, cwd=out, env=env, stdout=stream,
                                    stderr=subprocess.STDOUT, timeout=1800)
        text = log.read_text()
        if result.returncode or any(word in text for word in ('FAIL', 'FATAL', 'TIMEOUT')):
            raise SystemExit(f'{label} failed: {log}\n{text[-6000:]}')
        return text

    for name in ('LongWireConfigs', 'LongWireProgram'):
        top = 'mk' + name
        run(name + '-compile', common + ['-u', '-g', top,
            str(root / f'tests/fixtures/vc_transport/{name}.bsv')])
        objects = []
        if name == 'LongWireProgram':
            for source in sorted((root / 'elasticy/dpi').glob('*.c')):
                obj = out / (source.stem + '.o')
                run(source.stem + '-compile', ['cc', '-c', '-fPIC', '-O1',
                    str(source), '-o', str(obj)])
                objects += ['-Xl', str(obj)]
        run(name + '-link', common + ['-e', top, '-o', str(out / top),
            '-parallel-sim-link', '4', '-Xc++', '-O0', *objects])
        output = run(name + '-simulate', [str(out / top)])
    sys.path.insert(0, str(root / 'scripts'))
    from check_chiplet_throughput import analyze
    result = analyze(output)
    start = re.search(r'PROGRAM start cycle=(\d+) distance=(\d+)', output)
    done = re.search(r'isolated long-wire program\) cycle=(\d+)', output)
    if not start or not done:
        raise SystemExit('FAIL missing program timing markers')
    result['distance_hops'] = int(start[2])
    result['start_to_first_output_cycles'] = result['first_cycle'] - int(start[1])
    result['program_cycles_including_setup_close'] = int(done[1]) - int(start[1])
    if args.backend == 'baseline':
        accepts = [(int(n), int(c)) for n, c in re.findall(
            r'BASELINE_NIC_ACCEPT serial=(\d+) cycle=(\d+)', output)]
        if [n for n, _ in accepts] != list(range(514)):
            raise SystemExit('FAIL expected one original request and 513 NIC data accepts')
        payload_cycles = [c for _, c in accepts[1:]]
        result['source_nic_gap_cycles'] = sum(b-a-1 for a,b in zip(payload_cycles,payload_cycles[1:]))
        # Under an uninterrupted offered stream, the 15th data admission is the
        # first requiring a returned credit. This is an effective measured
        # credit-window reuse interval, not a physical wire-delay measurement.
        result['first_window_reuse_cycles'] = payload_cycles[14] - payload_cycles[0]
    result.update(signature)
    result['instructions_sha256'] = hashlib.sha256((out / 'instructions.hex').read_bytes()).hexdigest()
    (out / 'result.json').write_text(json.dumps(result, indent=2) + '\n')
    print(json.dumps(result, indent=2))
    if args.backend == 'hybrid' and not result['one_per_cycle']:
        raise SystemExit('FAIL hybrid program did not sustain one transfer/cycle')


if __name__ == '__main__':
    main()
