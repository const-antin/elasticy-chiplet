"""Fail-closed full-layer gate for the IO-only HBM timing backend."""
import hashlib
import json
from pathlib import Path

READERS = (1, 2, 4, 8, 16)

def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def fingerprint(elasticy):
    root = Path(elasticy)
    paths = [root/'src/OffChip'/name for name in
             ('ChipletReadFabric.bsv', 'RamulatorEndpoint.bsv', 'IOReadMemory.bsv')]
    paths += [root/'sim/ramulator_io'/name for name in
              ('ramulator_io.cpp', 'ramulator_io.h', 'memory_config.py', 'hbm3_config.py', 'UPSTREAM_REVISION',
               'ReadFabricTest.bsv', 'TechnologyIOReadMemoryTest.bsv', 'IOReadMemoryTest.bsv', 'IOUnitMemoryTest.bsv', 'backend_test.cpp',
               'throughput_reference.cpp', 'run_tests.py', 'contract.py',
               'native_transaction_test.cpp', 'EndpointAdmissionTest.bsv', 'admission_model.cpp', 'audit_refresh.py')]
    paths += [root/'src/SCU/elements'/name for name in
              ('AddressStream.bsv', 'ReconfigurableIOUnit.bsv')]
    paths += [root/name for name in (
        'src/Types.bsv', 'src/Parameters.bsv', 'src/PathForId.bsv',
        'src/SCU/Configs.bsv', 'src/SCU/MetaInstructions.bsv',
        'src/SCU/Groups/Reconfigurable_Any.bsv', 'src/SMU/PMUTypes.bsv',
        'src/Misc/Transpose_tile.bsv', 'src/SCU/elements/AddressStreamFile.bsv')]
    return {str(p.relative_to(root)): sha256(p) for p in paths}

def require_pass(report, elasticy, config=None, period_fs=None, ramulator_root=None):
    r = json.loads(Path(report).read_text())
    if r.get('schema') != 2 or r.get('sources') != fingerprint(elasticy):
        raise ValueError('IO Ramulator throughput gate is missing or stale')
    keys = ('isolation_pass', 'clock_pass', 'backpressure_pass', 'bsv_ordering_pass',
            'io_adapter_pass', 'blocked_reader_progress_pass', 'io_wrapper_pass', 'admission_fairness_pass', 'refresh_coverage_pass')
    if not all(r.get(k) is True for k in keys):
        raise ValueError('IO Ramulator correctness gate failed')
    if config is not None and r.get('config_sha256') != sha256(config):
        raise ValueError('HBM configuration differs from tested configuration')
    if period_fs is not None and r.get('fabric_period_fs') != period_fs:
        raise ValueError('Fabric period differs from tested period')
    if ramulator_root is not None:
        memory_root = Path(ramulator_root)
        library = memory_root/('libramulator.dylib' if (memory_root/'libramulator.dylib').exists() else 'libramulator.so')
        if r.get('ramulator_library_sha256') != sha256(library):
            raise ValueError('Ramulator library differs from qualified library')
    rows = r.get('throughput', [])
    if sorted(x['readers'] for x in rows) != list(READERS):
        raise ValueError('IO Ramulator needs all five reader-count measurements')
    for row in rows:
        if row['bsv_cycles'] <= 0 or row['reference_cycles'] <= 0:
            raise ValueError('invalid measured cycle count')
        ratio = row['reference_cycles'] / row['bsv_cycles']
        if ratio < 0.95:
            raise ValueError(f"{row['readers']} readers: throughput is only {ratio:.3%} of reference")
    return r
