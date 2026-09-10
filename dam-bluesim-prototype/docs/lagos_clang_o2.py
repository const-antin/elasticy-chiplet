#!/usr/bin/env python3
"""Recompile retained GRID_N=2 C++ with Clang O2; validate and benchmark on Lagos.

Run from the retained snapshot root. Never changes the original model/cache.
The new artifact is an experiment with explicit provenance, not a normal
ensure_model cache entry. Reuses BSC runtime libraries and the stack helper.
"""
from concurrent.futures import ThreadPoolExecutor, as_completed
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
import tempfile
import time


def digest(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--resume', type=Path, help='Resume linking after all compile results passed')
    args = parser.parse_args()
    root = Path.cwd()
    sys.path.insert(0, str(root / 'scripts'))
    import dam_backend
    proto = root / 'dam-bluesim-prototype'
    original = proto / 'build/node-cache/38284a633b52e6c17c807f571f4ca484a1b9f69add471fd056c008b700e56105'
    assert dam_backend.valid_cache(original, original.name)
    original_hashes = {name: digest(original / name) for name in dam_backend.artifact_names()}
    compiler = shutil.which('clang++')
    assert compiler
    runtime = Path('/home/hossfeld/bsc-2025.01.1-debian-12.9/lib/Bluesim')
    session = args.resume or Path(tempfile.mkdtemp(prefix='clang-o2-n2-', dir=root / 'results'))
    print(f'EXPERIMENT {session}', flush=True)
    model = session / 'model'
    src = model / 'cxx'
    src.mkdir(parents=True, exist_ok=bool(args.resume))
    for p in (original / 'cxx').iterdir():
        if p.suffix in ('.h', '.cxx'):
            shutil.copy2(p, src / p.name)
    bridge = proto / 'chiplets/native/node_bridge.cpp'
    shutil.copy2(bridge, src / 'node_bridge.cpp')
    sources = sorted([*src.glob('*.cxx'), src / 'node_bridge.cpp'])
    flags = ['-O2', '-fPIC', '-fbracket-depth=4096', '-D_FILE_OFFSET_BITS=64', '-I'+str(runtime), '-I'+str(src), '-Wno-unused', '-Wno-uninitialized']
    manifest = dict(compiler=compiler, compiler_version=subprocess.check_output([compiler, '--version'], text=True), flags=flags, jobs=72,
                    original_model=str(original), original_artifact_sha256=original_hashes,
                    source_sha256={p.name: digest(p) for p in src.iterdir() if p.suffix in ('.h', '.cxx', '.cpp')}, compile_results=[])
    build_start = time.monotonic()

    def compile_one(p):
        command = [compiler, *flags, *(['-std=c++17'] if p.suffix == '.cpp' else []), '-c', str(p), '-o', str(p.with_suffix('.o'))]
        started = time.monotonic()
        with p.with_suffix('.compile.log').open('w') as log:
            try:
                rc = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, timeout=3600).returncode
            except subprocess.TimeoutExpired:
                rc = 'timeout'
        return dict(source=p.name, command=command, exit_code=rc, seconds=time.monotonic()-started)

    if args.resume:
        saved = json.loads((session / 'build.json').read_text())
        for key in ['compiler_version', 'flags', 'original_artifact_sha256', 'source_sha256']:
            assert manifest[key] == saved[key], key
        manifest = saved
        assert len(manifest['compile_results']) == len(sources)
        assert all(p.with_suffix('.o').is_file() for p in sources)
    else:
        with ThreadPoolExecutor(max_workers=72) as pool:
            futures = [pool.submit(compile_one, p) for p in sources]
            for future in as_completed(futures):
                result = future.result()
                manifest['compile_results'].append(result)
                (session / 'build.json').write_text(json.dumps(manifest, indent=2))
                print(f'COMPILE {len(manifest["compile_results"])}/{len(sources)} {result["source"]}: {result["exit_code"]}, {result["seconds"]:.1f}s', flush=True)
    assert all(r['exit_code']==0 for r in manifest['compile_results']), f'Compilation failed: {session}'
    objects = [str(p.with_suffix('.o')) for p in sources]
    link = [compiler, '-shared', '-Wl,-z,defs', '-o', str(model / 'node.so'), *objects,
            '-Wl,--start-group', str(runtime / 'libbskernel.a'), str(runtime / 'libbsprim.a'),
            '-Wl,--end-group', '-lpthread', '-ldl', '-lm']
    with (session / 'link.log').open('w') as log:
        subprocess.run(link, stdout=log, stderr=subprocess.STDOUT, check=True, timeout=600)
    manifest['link_command'] = link
    manifest['build_or_resume_wall_seconds'] = time.monotonic()-build_start
    manifest['resumed_link'] = bool(args.resume)
    for name in ['node', 'stackfix.so']:
        shutil.copy2(original / name, model / name)
    metadata = json.loads((original / 'model.json').read_text())
    metadata.update(opt_level=2, cxx=compiler, experimental_build=str(session / 'build.json'))
    metadata['artifact_sha256'] = {name: digest(model / name) for name in ['node', 'node.so', 'stackfix.so']}
    (model / 'model.json').write_text(json.dumps(metadata, indent=2))
    manifest['optimized_artifact_sha256'] = {name: digest(model / name) for name in dam_backend.artifact_names()}
    (session / 'build.json').write_text(json.dumps(manifest, indent=2))
    print(f'BUILD PASS (resumed link: {bool(args.resume)})', flush=True)
    samples = []
    logical_by_grid = {}
    expected = 'c74c093f42b43c346ffab1a0ec4666ac96ea390727c56cd5e7f99a550f600e96'
    driver = proto / 'target/release/dam-bluesim-demo'
    driver_hash = digest(driver)
    modes = [(4, 'clang-o2', 0)] + [(8, mode, rep) for rep in range(1, 4)
              for mode in (['gcc-o0', 'clang-o2'] if rep % 2 else ['clang-o2', 'gcc-o0'])]
    for n, mode, repetition in modes:
        directory = session / f'{n}x{n}-{mode}-{repetition}'
        data = directory / 'data'
        data.mkdir(parents=True)
        for p in (root / 'inputs-grid-n2').glob('*.hex'):
            if p.name != '23.hex':
                shutil.copy2(p, data / p.name)
        selected = model if mode == 'clang-o2' else original
        cfg = dict(grid_x=n, grid_y=n, grid_n=2, model=str(selected / 'node'), instructions=str(data / 'instructions.hex'),
                   data_dir=str(data), run_dir=str(directory), credits=1, period=1, bypass=False,
                   max_cycles=1000000, epoch_cycles=256, quiet_cycles=20)
        path = directory / 'config.json'
        path.write_text(json.dumps(cfg))
        print(f'RUN {n}x{n} {mode} {repetition}', flush=True)
        assert dam_backend.run_process(['taskset', '-c', '0-71', str(driver), 'fabric', str(path)], root, directory / 'driver.log', 1800)==0, directory
        assert not dam_backend.merge_logs(directory, directory / 'merged.log', n*n), directory
        assert digest(data / '23.hex')==expected, directory
        report = json.loads((directory / 'report.json').read_text())
        assert report['grid']==[n,n] and report['grid_n']==2 and report['observed_quiet_cycles']>=20
        assert len(report['nodes'])==n*n and len({v['pid'] for v in report['nodes']})==n*n
        assert all(v['location_acknowledged'] and v['configs_written']==23 and v['start_cycle']==report['start_cycle'] and v['simulated_cycles']==report['simulated_cycles'] for v in report['nodes'])
        logical = {k: report[k] for k in ['simulated_cycles', 'start_cycle', 'global_done_cycle', 'boundary_transfers']}
        assert logical == logical_by_grid.setdefault(n, logical)
        assert report['global_done_cycle'] < report['simulated_cycles']
        assert (directory / 'completion.log').read_text().count('Chiplet test complete')==1
        samples.append(dict(grid=n, mode=mode, repetition=repetition, wall_seconds=report['wall_seconds'],
                            cycles_per_second=report['simulated_cycles']/report['wall_seconds'], run_dir=str(directory), output_sha256=expected, **logical))
        (session / 'samples.json').write_text(json.dumps(samples, indent=2))
        print(f'PASS {n}x{n} {mode}: {report["wall_seconds"]:.3f}s, {samples[-1]["cycles_per_second"]:.2f} cycles/s', flush=True)
    assert original_hashes=={name: digest(original / name) for name in dam_backend.artifact_names()}
    assert manifest['optimized_artifact_sha256']=={name: digest(model / name) for name in dam_backend.artifact_names()}
    assert digest(driver)==driver_hash
    medians = {mode: statistics.median(v['wall_seconds'] for v in samples if v['grid']==8 and v['mode']==mode) for mode in ['gcc-o0', 'clang-o2']}
    summary = dict(validation='PASS', build=manifest, samples=samples, median_wall_seconds=medians,
                   speedup=medians['gcc-o0']/medians['clang-o2'], affinity='0-71 (72 physical cores, no SMT)')
    (session / 'summary.json').write_text(json.dumps(summary, indent=2))
    print(f'SUMMARY {session / "summary.json"}', flush=True)


if __name__ == '__main__':
    main()
