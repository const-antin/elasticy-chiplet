#!/usr/bin/env python3
"""Build/run real BSV + HBM3. Publish a source/config-bound gate only on success."""
import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path
from contract import fingerprint, require_pass, sha256, READERS
from audit_refresh import audit as audit_refresh

p = argparse.ArgumentParser()
p.add_argument('--ramulator', type=Path, required=True)
p.add_argument('--out', type=Path, required=True)
p.add_argument('--tiles', type=int, default=1024)
p.add_argument('--period-fs', type=int, default=1000000)
p.add_argument('--preset', default='hbm3')
p.add_argument('--rate')
p.add_argument('--org')
p.add_argument('--channels', type=int)
p.add_argument('--refresh', choices=('auto', 'per-bank', 'all-bank'), default='auto')
p.add_argument('--address-order', choices=('bank-column-sid', 'bank-sid-column'), default='bank-column-sid')
p.add_argument('--reuse-bsv', action='store_true', help='reuse source- and binary-hash-verified BSV build caches')
a = p.parse_args()
if a.tiles < 1024 or not 0 < a.period_fs < 2**32:
    p.error('at least 1024 tiles and a positive 32-bit fabric period required')
here = Path(__file__).resolve().parent
elasticy = here.parents[1]
root = a.ramulator.resolve()
out = a.out.resolve()
out.mkdir(parents=True, exist_ok=True)
(out/'gate.json').unlink(missing_ok=True)
actual = subprocess.check_output(['git', '-C', str(root), 'rev-parse', 'HEAD'], text=True).strip()
if actual != (here/'UPSTREAM_REVISION').read_text().strip():
    raise ValueError('Ramulator revision differs from pin')
env = dict(os.environ, GHCRTS=os.environ.get('GHCRTS', '-M4G -K3G -A16M -c0'), LC_ALL='C', LANG='C',
           RAMULATOR_FABRIC_PERIOD_FS=str(a.period_fs))
config = out/'hbm3.json'

def run(cmd, name, custom_env=None):
    print('Running', name, flush=True)
    with (out/(name+'.log')).open('w') as log:
        subprocess.run(list(map(str, cmd)), env=custom_env or env,
                       stdout=log, stderr=subprocess.STDOUT, cwd=out, check=True)
    return (out/(name+'.log')).read_text()

run([sys.executable, here/'memory_config.py', '--out', config, '--preset', a.preset,
     *(['--rate', a.rate] if a.rate else []), *(['--org', a.org] if a.org else []),
     *(['--channels', str(a.channels)] if a.channels is not None else []), '--refresh', a.refresh, '--address-order', a.address_order],
    'config', dict(env, PYTHONPATH=str(root/'python')))
env['ELASTICY_RAMULATOR_CONFIG'] = str(config)
cxx = os.environ.get('CXX', 'c++')
bsc = os.environ.get('BSC', 'bsc')
flags = ['-std=c++20', '-O2', '-fPIC', '-DFMT_CONSTEVAL=',
         '-I'+str(root/'src'), '-I'+str(root/'ext/fmt/include')]
run([cxx, *flags, '-c', here/'ramulator_io.cpp', '-o', out/'ramulator_io.o'], 'bridge-build')
libs = [out/'ramulator_io.o', '-L'+str(root), '-Wl,-rpath,'+str(root), '-lramulator']
run([cxx, *flags, here/'backend_test.cpp', *libs, '-o', out/'backend-test'], 'backend-build')
log = run([out/'backend-test'], 'backend-test')
assert 'RAMIO_BACKEND_PASS' in log
run([cxx, *flags, here/'throughput_reference.cpp', *libs, '-o', out/'reference'], 'reference-build')
run([cxx, *flags, '-DRAMIO_BSV_LINK', '-c', here/'backend_test.cpp', '-o', out/'test-support.o'], 'support-build')

paths = sorted({str(p.parent) for tree in ('src', 'res', 'bsc-contrib/Libraries')
                for p in (elasticy/tree).rglob('*.bsv')})
paths = [str(here), *paths, '+']

def bsv(top, directory, integrated=False, mock_objects=None):
    directory.mkdir(exist_ok=True)
    cache = directory/'build-cache.json'
    stamp = dict(top=top, sources=fingerprint(elasticy), ramulator_revision=actual)
    if a.reuse_bsv and cache.exists():
        saved = json.loads(cache.read_text())
        if (all(saved.get(k) == v for k, v in stamp.items()) and
                all((directory/name).is_file() and sha256(directory/name) == digest
                    for name, digest in saved.get('binaries', {}).items()) and
                set(saved.get('binaries', {})) == {'sim', 'sim.so'}):
            print('Reusing verified BSV build', top, flush=True)
            return directory/'sim'
    common = ['-sim', '-p', ':'.join(paths), '-bdir', directory,
              '-simdir', directory, '-info-dir', directory]
    defines = ['-cpp', '-Xcpp', '-Wno-invalid-pp-token', '-D', 'RAMULATOR_IO',
               '-D', 'SIM_SCALAR_BITS=1'] if integrated else []
    log = run([bsc, '-u', *common, *defines, '-g', top, here/(top[2:]+'.bsv')], top+'-build')
    if 'G0021' in log:
        raise RuntimeError('BSV has a never-firing rule')
    objects = list(mock_objects) if mock_objects is not None else [out/'ramulator_io.o']
    if not integrated and mock_objects is None:
        objects.append(out/'test-support.o')
    run([bsc, *common, '-e', top, '-Xc++', '-O1', '-L', root, '-l', 'ramulator',
         '-Xl', '-Wl,-rpath,'+str(root), '-o', directory/'sim', *objects], top+'-link')
    stamp['binaries'] = {name: sha256(directory/name) for name in ('sim', 'sim.so')}
    cache.write_text(json.dumps(stamp, indent=2)+'\n')
    return directory/'sim'

# Admission fairness is a deterministic BSV arbitration test with a mock queue,
# separate from the real HBM throughput measurements below.
run([cxx, *flags, '-c', here/'admission_model.cpp', '-o', out/'admission-model.o'], 'admission-model-build')
admission = bsv('mkEndpointAdmissionTest', out/'admission', mock_objects=[out/'admission-model.o'])
if 'RAMIO_ADMISSION_PASS' not in run([admission], 'admission-fairness'):
    raise RuntimeError('shared-controller admission fairness failed')
sim = bsv('mkReadFabricTest', out)
rows = []
for n in READERS:
    count = max(a.tiles, 16384//n)  # >=8 MiB per case, including multiple refresh periods.
    ref = run([out/'reference', n, count], f'reference-{n}')
    refcc = int(re.search(r'cycles=(\d+)', ref)[1])
    measured = run([sim], f'bsv-{n}', dict(env, RAMIO_TEST_READERS=str(n),
                   RAMIO_TEST_TILES=str(count), RAMIO_TEST_STALL='0'))
    m = re.search(r'RAMIO_BSV_PASS readers=(\d+) tiles=(\d+) cycles=(\d+)', measured)
    stats = re.search(r'RAMIO_STATS cycles=(\d+) bursts=(\d+) returns=(\d+)', measured)
    expected = n*count
    if (not m or int(m[2]) != expected or not stats or
            int(stats[2]) != expected*16 or int(stats[3]) != expected*16):
        raise RuntimeError('missing completion or incorrect physical burst count')
    cc = int(m[3])-256  # Completion-tag initialization, before first issue.
    row = dict(readers=n, tiles=expected, bsv_cycles=cc, reference_cycles=refcc,
               ratio=refcc/cc, gbps=expected*512/cc*1000000/a.period_fs)
    rows.append(row)
    print(row, flush=True)
    (out/'measurements.json').write_text(json.dumps(rows, indent=2)+'\n')
log = run([sim], 'bsv-backpressure', dict(env, RAMIO_TEST_READERS='16',
          RAMIO_TEST_TILES='512', RAMIO_TEST_STALL='2000000'))
if 'RAMIO_BSV_PASS' not in log:
    raise RuntimeError('backpressure/progress test did not finish')

adapter_dir = out/'adapter'
adapter = bsv('mkTechnologyIOReadMemoryTest', adapter_dir, integrated=True)
regions = []
for fid, metadata in ((7, True), (8, False)):
    bits = 32 if metadata else 256
    path = adapter_dir/f'{fid}.hex'
    path.write_text(''.join(f'{(4096 if metadata else 8192)+i:0{bits//4}x}\n' for i in range(200)))
    regions.append(dict(chiplet=0, file_id=fid, base=0 if metadata else 4096,
                        size=4096 if metadata else 200*512, simulation_scalar_bits=1,
                        metadata=metadata, synthetic=False, path=str(path)))
layout = adapter_dir/'layout.json'
layout.write_text(json.dumps(dict(regions=regions)))
log = run([adapter], 'io-adapter', dict(env, ELASTICY_IO_LAYOUT=str(layout)))
if 'RAMIO_IO_ADAPTER_PASS' not in log:
    raise RuntimeError('IO adapter payload/reconfiguration test did not finish')
wrapper = bsv('mkIOUnitMemoryTest', out/'wrapper', integrated=True)
log = run([wrapper], 'io-wrapper', dict(env, ELASTICY_IO_LAYOUT=str(layout)))
if 'RAMIO_IO_WRAPPER_PASS' not in log:
    raise RuntimeError('IO wrapper/credit-bypass test did not finish')
refresh_audit = audit_refresh(config, out/'reference', out/'refresh-audit', env)
library = root/('libramulator.dylib' if (root/'libramulator.dylib').exists() else 'libramulator.so')
report = dict(schema=2, ramulator_library_sha256=sha256(library), ramulator_revision=actual, sources=fingerprint(elasticy), config_sha256=sha256(config),
              fabric_period_fs=a.period_fs, isolation_pass=True, clock_pass=True,
              backpressure_pass=True, bsv_ordering_pass=True, io_adapter_pass=True,
              blocked_reader_progress_pass=True, io_wrapper_pass=True, admission_fairness_pass=True, refresh_coverage_pass=True, refresh_mode=refresh_audit['mode'], throughput=rows,
              scope=f'IO timing/control; BF16 traffic; real {a.preset}; no PMU spill or BF16 arithmetic proof')
report_path = out/'candidate-gate.json'
report_path.write_text(json.dumps(report, indent=2)+'\n')
require_pass(report_path, elasticy, config, a.period_fs)
report_path.rename(out/'gate.json')
print('IO_RAMULATOR_GATE_PASS', out/'gate.json')
