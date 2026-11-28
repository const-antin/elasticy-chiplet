#!/usr/bin/env python3
"""Native local-file adapter checks for the asynchronous same-SRAM IO group."""
import argparse, hashlib, json, re
from pathlib import Path
import run_io_pmu_shared_storage as hw


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--skip-build', action='store_true')
    ap.add_argument('--build-dir', type=Path, default=Path('build/io-pmu-async-file'))
    args = ap.parse_args()
    hw.BUILD = args.build_dir
    # Keep a separate cache from the external-memory qualification.
    hw.DEFS = '-D SIM_SCALAR_BITS=16 -D IO_PMU_TRACE'
    root = hw.E / hw.BUILD
    root.mkdir(parents=True, exist_ok=True)
    top = 'mkIOPmuAsyncFileTest'
    source = 'test/SCU/Groups/IOPmuAsyncFileTest.bsv'
    if not args.skip_build:
        hw.build(top, source)
    cases = {}
    for mode, flags in [('fifo', []), ('linked', ['+linked'])]:
        log = hw.run(top, 'file-' + mode,
                     ['+mock-tensor-reads', '+mock-tensor-reads-address', *flags])
        assert 'PASS IO_PMU_ASYNC_FILE' in log
        stores = [int(c) for c in re.findall(
            r'DB_STORE cycle=(\d+) config=1 port=0 end=0', log)]
        assert len(stores) == 1024 and max(stores) < 2000
        cases[mode] = {'passed': True, 'future_frames_loaded_before_A_ready': 1024,
                       'exact_output_tiles': [64, 1024, 1], 'ends_per_context': 1}
    files = [source, 'src/SCU/elements/ReconfigurableIOUnit.bsv',
             'src/SCU/elements/AddressStream.bsv', 'src/SCU/elements/AddressStreamFile.bsv',
             'src/SCU/Groups/Reconfigurable_IO_3META_PMU.bsv', 'src/SMU/BSV_PMU.bsv']
    proof = {'scope': 'Native local file adapter; mocked tensor data with exact address-derived '
                     'payload/stop/End checks. No full-layer performance claim.',
             'cases': cases, 'definitions': hw.DEFS,
             'source_sha256': {f: hashlib.sha256((hw.E/f).read_bytes()).hexdigest() for f in files},
             'binary_sha256': hashlib.sha256((root/'bin'/f'{top}_b_sim.so').read_bytes()).hexdigest()}
    dest = root/'async-file-results.json'
    dest.write_text(json.dumps(proof, indent=2)+'\n')
    print(json.dumps({'passed': len(cases), 'result': str(dest)}, indent=2))


if __name__ == '__main__':
    main()
