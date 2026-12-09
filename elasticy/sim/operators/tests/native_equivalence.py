#!/usr/bin/env python3
"""Compare all transfer cycles, payloads and output images with a completed process run."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import shutil
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
from native_build import build_native, localize_files


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('config', type=Path, help='runtime.json from a completed process run')
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--threads', type=int, nargs='+', default=[1, 4, 8])
    args = parser.parse_args()
    if min(args.threads) < 1:
        parser.error('thread counts must be positive')
    config = json.loads(args.config.read_text())
    assert not config.get('native', False), 'supply a process-backend reference'
    reference = Path(config['run_dir'])
    expected = json.loads((reference/'result.json').read_text())
    assert expected['status'] == 'complete'
    models = sorted({node['model'] for node in config['nodes']})
    with ThreadPoolExecutor(max_workers=6) as pool:
        native = dict(zip(models, map(str, pool.map(build_native, models))))
    results = []
    for threads in args.threads:
        destination = args.out.resolve()/str(threads)
        destination.mkdir(parents=True, exist_ok=False)
        shutil.copytree(config['data_dir'], destination/'data')
        run = dict(config, run_dir=str(destination), data_dir=str(destination/'data'),
                   native=True, threads=threads, trace=True)
        nodes = [dict(node, model=native[node['model']]) for node in config['nodes']]
        # Derive layout parameters from the independently compiled model receipt.
        identity = json.loads(Path(models[0]).with_name('model.json').read_text())['identity']
        run['nodes'] = localize_files(nodes, destination/'data',
                                      identity['scalar_bits'], identity['pmu_sets'])
        path = destination/'runtime.json'
        path.write_text(json.dumps(run, indent=2)+'\n')
        start = time.perf_counter()
        with (destination/'runtime.log').open('w') as log:
            subprocess.run([str(ROOT/'runtime/target/release/elasticy-operators'), str(path)],
                           check=True, stdout=log, stderr=subprocess.STDOUT, timeout=180)
        command_secs = time.perf_counter()-start
        result = json.loads((destination/'result.json').read_text())
        for key in ['cycles', 'configuration_cycles', 'sent', 'received',
                    'full_port_cycles', 'peak_occupancy']:
            assert result[key] == expected[key], (key, result[key], expected[key])
        assert (destination/'trace.jsonl').read_bytes() == (reference/'trace.jsonl').read_bytes(), 'trace mismatch'
        for image in (destination/'data').glob('*.hex'):
            assert image.read_bytes() == (Path(config['data_dir'])/image.name).read_bytes(), image
        results.append(dict(command_wall_secs=command_secs, **result))
        print(f'PASS: {threads} threads, {result["cycles"]} cycles, exact trace/output match; {destination}', flush=True)
    (args.out/'comparison.json').write_text(json.dumps(dict(reference=str(reference), results=results), indent=2)+'\n')


if __name__ == '__main__':
    main()
