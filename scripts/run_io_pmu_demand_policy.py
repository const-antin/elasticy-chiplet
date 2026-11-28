#!/usr/bin/env python3
"""Native same-SRAM prefetch and per-tile PMU-credit regressions.

Run from the repository after installing this script and the three BSV fixtures.
These are component tests, not a full-layer MBU or shared-chiplet-budget proof.
--audit-qualification verifies an archived qualification without rebuilding or
claiming that its sources match the current repository.
"""
import argparse
import hashlib
import json
import re
import subprocess
from pathlib import Path

import run_io_pmu_async_phased as phase
from audit_pmu_tile_credits import audit as audit_credits

FIXTURES = {
    'group': ('mkIOPmuDemandPolicyTest', 'test/SCU/Groups/IOPmuDemandPolicyCreditTest.bsv'),
    'neighbor': ('mkPMUNeighborTileCreditTest', 'test/SMU/PMUNeighborTileCreditTest.bsv'),
    'parallel': ('mkPMUParallelTileCreditTest', 'test/SMU/PMUParallelTileCreditTest.bsv'),
}
GROUP_CASES = {
    'fifo': [], 'linked': ['+linked'], 'writer': ['+writer', '+mock-tensor-writes'],
    'short-same': ['+short', '+same-phase'], 'short-phased': ['+short'],
    'pool2': ['+pool2'], 'pool256': ['+pool256'],
    'single-credit': ['+pool2', '+single-credit'],
}
PATH_CASES = {'neighbor': [[], ['fast'], ['registered'], ['fast', 'registered']],
              'parallel': [[], ['fast']]}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify(name, text):
    assert not re.search(r'(?im)^FAIL(?:ED)?\b|^Error:|fatal|timeout|mismatch', text), name
    assert all(int(n) == 0 for n in re.findall(r'^Failures:\s*(\d+)\s*$', text, re.M)), name
    credits = audit_credits(text)
    if '/' not in name:
        if name in ('fifo', 'linked', 'writer', 'short-same', 'short-phased'):
            result = phase.verify(name, text)
        else:
            traffic = [json.loads(x) for x in re.findall(r'^MEMORY_TRAFFIC (.*)$', text, re.M)]
            assert len(traffic) == 1, name
            row = traffic[0]
            if name == 'single-credit':
                m = re.search(r'PASS_RELOAD_CREDIT_PER_TILE grants=(\d+) old_payload_outputs=(\d+) future_reads=(\d+)', text)
                assert m and tuple(map(int, m.groups())) == (1, 1, 1025)
                assert row['offchip_read_grants'] == row['storage_reload_read_tiles'] == row['offchip_reads'] == 1
                result = dict(passed=True, old_payload_outputs=1, future_reads=1025)
            else:
                repeats = {'pool2': 2, 'pool256': 256}[name]
                assert 'PASS IO_PMU_ASYNC_FULL_PAYLOAD' in text
                assert f'pooled=1 repeats={repeats}' in text
                assert (row['storage_spill_write_tiles'], row['storage_reload_read_tiles']) == (8, 8 * repeats)
                stores = re.findall(r'DB_STORE cycle=(\d+) config=1 port=\d+ end=0 occupied=(\d+)', text)
                assert sum(int(t) < 2000 for t, _ in stores) == 1024
                assert not re.search(r'^ASYNC_ALLOC .*small_requested=1', text, re.M)
                result = dict(passed=True, future_stores_before_old_input=1024,
                              old_output_tiles=8 * repeats, repeats=repeats)
            result['pmu_traffic'] = row
    else:
        kind, mode = name.split('/')
        m = re.search(r'^OFFCHIP_TRANSACTIONS stores=(\d+) reads=(\d+) eviction_writes=(\d+)$', text, re.M)
        assert m, name
        stores, reads, evictions = map(int, m.groups())
        if kind == 'neighbor':
            m = re.search(r'^PASS eviction credits local=(\d+) remote=(\d+) grants=(\d+)/(\d+) period=(\d+) cycles=(\d+)$', text, re.M)
            assert m, name
            local, remote, writes, grants, period, cycles = map(int, m.groups())
            assert reads == evictions == remote == 2 * (local - 1)
            assert grants >= reads and writes >= stores + evictions
        else:
            assert kind == 'parallel' and re.search(r'^PASSED$', text, re.M), name
            m = re.search(r'^PARALLEL_TILE_CREDITS grants=(\d+) outputs=(\d+)$', text, re.M)
            assert m, name
            grants, outputs = map(int, m.groups())
            assert reads == outputs == 16 and grants >= reads
        result = dict(passed=True, physical_reads=reads, grants=grants,
                      stores=stores, eviction_writes=evictions)
    result['credit_event_audit'] = credits
    return result


def archived(root):
    manifest = json.loads((root / 'manifest.json').read_text())
    for name, digest in manifest.items():
        assert sha(root / name) == digest, ('archive hash mismatch', name)
    logs = {name: root / 'candidate' / (name + '.log') for name in GROUP_CASES}
    for kind, modes in PATH_CASES.items():
        fixture = FIXTURES[kind][0][2:]
        for flags in modes:
            mode = '-'.join(flags) or 'sparse'
            logs[kind + '/' + mode] = root / 'reload-paths' / fixture / (mode + '.log')
    return logs


def inputs():
    result = phase.inputs()
    for _, name in FIXTURES.values():
        result['source_sha256'][name] = sha(phase.hw.E / name)
    result['verifier_sha256'] = {name: sha(Path(__file__).parent / name) for name in
        ('run_io_pmu_demand_policy.py', 'audit_pmu_tile_credits.py',
         'run_io_pmu_async_phased.py', 'run_io_pmu_shared_storage.py', 'audit_io_prefetch_issue.py')}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-dir', type=Path, default=Path('build/io-pmu-demand-policy'))
    parser.add_argument('--skip-build', action='store_true')
    parser.add_argument('--audit-qualification', type=Path)
    parser.add_argument('--report', type=Path)
    args = parser.parse_args()
    if args.audit_qualification:
        assert not args.skip_build, '--skip-build is for repository builds'
        logs = archived(args.audit_qualification)
        provenance = dict(archived_qualification=str(args.audit_qualification.resolve()),
                          manifest_sha256=sha(args.audit_qualification / 'manifest.json'),
                          current_repository_sources_verified=False)
    else:
        hw = phase.hw
        hw.BUILD = (hw.E / args.build_dir).resolve()
        hw.BUILD.mkdir(parents=True, exist_ok=True)
        hw.DEFS += phase.DEFINES
        before = inputs()
        stamp = hw.BUILD / 'demand-policy-build.json'
        binaries = {kind: hw.BUILD / 'bin' / (top + '_b_sim.so')
                    for kind, (top, _) in FIXTURES.items()}
        if args.skip_build:
            old = json.loads(stamp.read_text())
            assert old['inputs'] == before, 'source or verifier drift'
            assert old['binaries'] == {k: sha(p) for k, p in binaries.items()}, 'stale binaries'
        else:
            for top, source in FIXTURES.values():
                hw.build(top, source)
            assert inputs() == before, 'sources changed during build'
            stamp.write_text(json.dumps(dict(inputs=before,
                binaries={k: sha(p) for k, p in binaries.items()}), indent=2) + '\n')
        logs = {}
        modes = [('group', name, flags + ['+trace-memory-addresses']) for name, flags in GROUP_CASES.items()]
        modes += [(kind, kind + '/' + ('-'.join(flags) or 'sparse'), ['+' + f for f in flags])
                  for kind, variants in PATH_CASES.items() for flags in variants]
        for kind, name, flags in modes:
            top = FIXTURES[kind][0]
            log = hw.BUILD / (name.replace('/', '-') + '.log')
            with log.open('w') as stream:
                subprocess.run([str(hw.BUILD / 'bin' / (top + '_b_sim')), *flags],
                               cwd=hw.E, stdout=stream, stderr=subprocess.STDOUT, check=True, timeout=180)
            logs[name] = log
        assert inputs() == before, 'sources changed during tests'
        provenance = dict(build_stamp_sha256=sha(stamp), current_repository_sources_verified=True,
                          sram=phase.footprint(hw.BUILD))
    results = {name: dict(verify(name, path.read_text()), log_sha256=sha(path)) for name, path in logs.items()}
    assert len(results) == 14
    report = dict(scope=__doc__, cases=results, provenance=provenance,
                  full_layer_proven=False, shared_chiplet_budget_proven=False,
                  next_pending_retry_coverage_proven=False)
    dest = args.report or (phase.hw.BUILD / 'demand-policy-results.json' if not args.audit_qualification else None)
    if dest:
        dest.write_text(json.dumps(report, indent=2) + '\n')
    print(json.dumps(dict(passed=len(results), report=str(dest) if dest else None,
                          current_repository_sources_verified=provenance['current_repository_sources_verified']), indent=2))


if __name__ == '__main__':
    main()
