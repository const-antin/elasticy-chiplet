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
    results = []
    commands = []
    for hints in (True, False):
        family = 'hints-on' if hints else 'hints-off'
        build = out / family
        command = ['make', 'b_compile_mono', 'b_link',
                   'TOPFILE=test/CachePassthroughRingMainTest.bsv',
                   'TOPMODULE=mkCachePassthroughRingMainTest',
                   f'BUILD_ROOT={build}', 'NPROC=2',
                   'BSC_DEFS=-D SIM_SCALAR_BITS=4' + ('' if hints else ' -D CACHE_NO_DEALLOC'),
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
            passed = (run.returncode == 0 and
                      'CACHE_PASSTHROUGH_RING_PASS full_period=32768 leases=2' in content and
                      not re.search(r'FAIL|ERROR|\$fatal|timeout', content, re.I) and
                      len(leases) == 2 and
                      all(int(lease) == i and written == received == '65793' and int(requests) > 0 and requests == responses
                          for i, (lease, written, received, backlog, requests, responses) in enumerate(leases)) and
                      (mode == 0 or content.count('RING_SINK_BACKPRESSURE_PASS') == 2))
            results.append(dict(family=family, mode=mode, exit_code=run.returncode,
                                passed=passed, log=str(log_path), leases=leases,
                                binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest()))
            print(f'{family} mode{mode}: {"PASS" if passed else "FAIL"}', flush=True)
    sources = ['elasticy/src/SMU/CachePMU.bsv', 'elasticy/src/Cache/L1Cache.bsv',
               'elasticy/src/Cache/CacheImports.bsv', 'elasticy/test/CachePassthroughRingMainTest.bsv']
    (out / 'result.json').write_text(json.dumps(dict(
        commands=commands, cases=results,
        sources={name: hashlib.sha256((repo / name).read_bytes()).hexdigest() for name in sources},
        scope='Current blocking L1/L2: two wraparound leases and sink backpressure. The historical nonblocking full-window plateau and ordinary-overrun negative control are separate fixtures.'), indent=2) + '\n')
    if not all(case['passed'] for case in results):
        raise SystemExit(1)


if __name__ == '__main__':
    main()
