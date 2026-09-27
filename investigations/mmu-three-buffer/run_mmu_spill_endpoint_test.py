#!/usr/bin/env python3
"""Compile and run the three embedded endpoint loan/return regression.

Use a private build directory, or a completed matching node cache. Never share
its build directory with an active compiler. Default case checks page loans;
--large checks 2304-tile embedded replay, neighbor traffic and HBM fallback.
"""
import argparse, hashlib, json, os, pathlib, re, shutil, subprocess
ROOT = pathlib.Path(__file__).resolve().parents[2]
HW = ROOT / 'elasticy'

def digest(path): return hashlib.sha256(path.read_bytes()).hexdigest()

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--bsc', default=shutil.which('bsc'))
    parser.add_argument('--build-dir', type=pathlib.Path, required=True)
    parser.add_argument('--timeout', type=int, default=1800)
    parser.add_argument('--large', action='store_true', help='2304-tile borrower+lender replay and HBM fallback')
    args = parser.parse_args()
    build = args.build_dir.resolve(); build.mkdir(parents=True, exist_ok=True)
    sources = sorted(p for tree in ('src', 'res', 'bsc-contrib/Libraries')
                     for p in (HW / tree).rglob('*.bsv'))
    top = 'mkMMUEmbeddedLargeSpillTest' if args.large else 'mkMMUSpillEndpointTest'
    fixture = HW/('test/MMUEmbeddedLargeSpillTest.bsv' if args.large else 'test/MMUSpillEndpointTest.bsv')
    marker = 'PASS embedded 2304 tile spill payload/stop/End' if args.large else 'PASS embedded MMU three endpoint loan/return forwarding'
    manifest = {str(p.relative_to(ROOT)): digest(p) for p in [*sources, fixture]}
    (build/'spill-source-manifest.json').write_text(json.dumps(manifest, indent=2)+'\n')
    paths = sorted({str(p.parent) for p in sources})
    common = [args.bsc, '+RTS', '-K3G', '-RTS', '-sim', '-cpp', '-Xcpp',
              '-Wno-invalid-pp-token', '-aggressive-conditions', '-steps', '20000000',
              '-D', 'CHIPLET_SYSTEM', '-D', 'CHIPLET_GRID_N=1', '-D', 'SIM_SCALAR_BITS=1',
              '-bdir', str(build), '-simdir', str(build), '-info-dir', str(build),
              '-p', ':'.join(['+', str(HW/'test'), *paths])]
    env = dict(os.environ, LC_ALL='C')
    def run(command, name):
        (build/f'{name}.command.json').write_text(json.dumps(command, indent=2)+'\n')
        with (build/f'{name}.log').open('w') as out:
            subprocess.run(command, cwd=ROOT, env=env, stdout=out,
                           stderr=subprocess.STDOUT, timeout=args.timeout, check=True)
    run([*common, '-u', '-g', top, str(fixture)], 'spill-compile')
    run([*common, '-e', top, '-Xc++', '-O0',
         '-Xc++', '-fbracket-depth=4096', '-parallel-sim-link', '2', '-o', str(build/'spill-test')], 'spill-link')
    header = (build/f'{top}.h').read_text()
    if 'MOD_mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors ' not in header:
        raise RuntimeError('MMU synthesized boundary missing')
    mmu_header = (build/'mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors.h').read_text()
    if mmu_header.count('MOD_mkSynthBSV_PMU ') != 3:
        raise RuntimeError('three synthesized PMU storage boundaries required')
    run([str(build/'spill-test')], 'spill-run')
    log = (build/'spill-run.log').read_text()
    if marker not in log or '(R0002)' in log or 'FAIL' in log:
        raise RuntimeError('endpoint runtime validation failed')
    if 'ENDPOINT_CONFIG_APPLIED' not in log:
        raise RuntimeError('MMU configuration did not run')
    after_config = log.split('ENDPOINT_CONFIG_APPLIED', 1)[1]
    if 'Dequeuing from empty fifo' in after_config:
        raise RuntimeError('empty FIFO dequeue after configuration')
    bootstrap_warnings = log.split('ENDPOINT_CONFIG_APPLIED', 1)[0].count('Dequeuing from empty fifo')
    if args.large:
        counters = re.findall(r'OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+)', log)
        if not any(int(stores) > 0 and int(reads) > 0 for stores, reads in counters):
            raise RuntimeError('large fixture did not prove off-chip write/read fallback')
    for relative, sha in manifest.items():
        if digest(ROOT/relative) != sha: raise RuntimeError(f'source changed during run: {relative}')
    (build/'spill-result.json').write_text(json.dumps({'passed': True, 'source_manifest': manifest,
        'large_stream_fallback_validated': args.large, 'pre_configuration_empty_fifo_warnings': bootstrap_warnings}, indent=2)+'\n')
    print(marker)

if __name__ == '__main__': main()
