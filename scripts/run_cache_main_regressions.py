#!/usr/bin/env python3
"""Compile and exercise the current main-source cache hierarchy locally."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    args = parser.parse_args()
    repo = Path(__file__).resolve().parents[1]
    hardware = repo / 'elasticy'
    out = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    obj = out / 'ring-stimulus.o'
    subprocess.run(['c++', '-fPIC', '-c', str(repo / 'scripts/fixtures/cache_passthrough_ring/ring_stimulus.cpp'), '-o', str(obj)], check=True)
    inputs = sorted([*hardware.joinpath('src').rglob('*.bsv'),
                     hardware / 'res/Include_Makefile.mk', hardware / 'res/gen_bsv_deps.py',
                     hardware / 'test/CachePassthroughRingMainTest.bsv',
                     repo / 'scripts/fixtures/cache_passthrough_ring/ring_stimulus.cpp'])
    source_before = {str(p.relative_to(repo)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    results = []
    commands = []
    for hints in (True, False):
        family = 'hints-on' if hints else 'hints-off'
        build = out / family
        command = ['make', 'b_compile_mono', 'b_link',
                   'TOPFILE=test/CachePassthroughRingMainTest.bsv',
                   'TOPMODULE=mkCachePassthroughRingMainTest',
                   f'BUILD_ROOT={build}', f'B_SIM_BUILD_DIR={build / "bsv"}', f'BIN_DIR={build / "bin"}',
                   'MEMORY_BACKEND=cache', 'NPROC=2',
                   'BSC_COMP_FLAGS=-aggressive-conditions -no-warn-action-shadowing -steps 400000000 -steps-max-intervals 80 +RTS -K3G -RTS -cpp',
                   'BSC_DEFS=-D SIM_SCALAR_BITS=4 -D CACHE_L1_TILES=512 -D CACHE_L2_TILES=512 -D CACHE_NO_FETCH_WA' + ('' if hints else ' -D CACHE_NO_DEALLOC'),
                   f'BSC_LINK_FLAGS=-parallel-sim-link 2 -Xc++ -O0 -Xl {obj}']
        commands.append(command)
        with (out / f'{family}-build.log').open('w') as log:
            subprocess.run(command, cwd=hardware, stdout=log, stderr=subprocess.STDOUT, check=True)
        binary = build / 'bin/mkCachePassthroughRingMainTest_b_sim'
        for mode in (0, 1):
            log_path = out / f'{family}-mode{mode}.log'
            with log_path.open('w') as log:
                run = subprocess.run([str(binary)], cwd=hardware,
                                     env=dict(os.environ, CACHE_RING_TEST_MODE=str(mode)),
                                     stdout=log, stderr=subprocess.STDOUT)
            content = log_path.read_text()
            leases = re.findall(r'RING_LEASE_PASS lease=(\d+) written=(\d+) received=(\d+) quiet=256 max_backlog=(\d+) requests=(\d+) responses=(\d+)', content)
            traffic = [json.loads(line.split('CACHE_TRAFFIC ', 1)[1])
                       for line in content.splitlines() if line.startswith('CACHE_TRAFFIC ')]
            zero_backing = bool(leases) and int(leases[-1][-2]) == 0
            ledger_ok = (not zero_backing or (hints and mode == 0 and len(traffic) == 1
                and traffic[0]['read_hits'] == 131586 and traffic[0]['read_misses'] == 0
                and traffic[0]['write_hits'] + traffic[0]['write_misses'] == 131586
                and traffic[0]['dirty_writebacks_to_l2'] == 0
                and traffic[0]['dirty_evictions'] == traffic[0]['dead_writebacks_dropped'] > 0))
            full_window = re.findall(r'RING_SINK_BACKPRESSURE_PASS written=(\d+) received=0 held_cycles=256', content)
            passed = (ledger_ok and run.returncode == 0 and
                      'CACHE_PASSTHROUGH_RING_PASS full_period=32768 leases=2' in content and
                      not re.search(r'FAIL|ERROR|\$fatal|timeout', content, re.I) and
                      len(leases) == 2 and
                      all(int(lease) == i and written == received == '65793' and requests == responses
                          for i, (lease, written, received, backlog, requests, responses) in enumerate(leases)) and
                      (mode == 0 or (len(full_window) == 2 and all(32768 <= int(n) <= 32769 for n in full_window))))
            results.append(dict(family=family, mode=mode, exit_code=run.returncode,
                                passed=passed, log=str(log_path), leases=leases,
                                zero_backing_ledger=traffic if zero_backing else None,
                                binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest()))
            print(f'{family} mode{mode}: {"PASS" if passed else "FAIL"}', flush=True)
    source_after = {str(p.relative_to(repo)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
    if source_before != source_after:
        raise RuntimeError('Hardware inputs changed during cache qualification')
    sources = ['elasticy/src/SMU/CachePMU.bsv', 'elasticy/src/Cache/L1Cache.bsv',
               'elasticy/src/Cache/CacheImports.bsv', 'elasticy/src/Cache/L2Banked.bsv',
               'elasticy/src/SMU/MemoryBackendIfc.bsv', 'elasticy/test/CachePassthroughRingMainTest.bsv']
    (out / 'result.json').write_text(json.dumps(dict(
        memory_backend='cache', cache_implementation='nonblocking-l1-banked-l2',
        commands=commands, cases=results, source_before=source_before, source_after=source_after,
        sources={name: hashlib.sha256((repo / name).read_bytes()).hexdigest() for name in sources},
        scope='Current nonblocking L1 and banked L2: two wraparound leases and sink backpressure. The full-window plateau is distinguished from lower-level backpressure in the log.'), indent=2) + '\n')
    if not all(case['passed'] for case in results):
        raise SystemExit(1)


if __name__ == '__main__':
    main()
