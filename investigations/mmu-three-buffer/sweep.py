"""Compile, verify, run and collect the new-group-only spatial GEMM sweep.

Run from any directory with Python 3.11 after building hwsim/target/release/pnr.
DAM tensor payloads are mocked; arithmetic is already a hardware timing stub.
Completion and tile counts are required; these runs are not numerical tests.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from verify_groups import check

ROOT = Path(__file__).resolve().parents[2]
DESIGN = ROOT / 'designs/monolithic-n4-4x4.json'
DEFAULT_TILES = [(32, 32, 32), (32, 64, 64), (64, 64, 64), (64, 64, 128)]
ENVIRONMENT = {'DAM_MOCK_TENSOR_READS': '1', 'DAM_MOCK_TENSOR_WRITES': '1',
               'DAM_BUILD_JOBS': '2', 'CARGO_NET_OFFLINE': 'true',
               'HWSIM_DESIGN': str(DESIGN), 'PYTHON': sys.executable}


def sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


MANIFEST = 'invocation-manifest.json'


def write_manifest(out, manifest):
    path = out/MANIFEST
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(manifest, indent=2)+'\n')
    temporary.replace(path)


def artifact(path):
    return {'path': str(path.resolve()), 'sha256': sha(path)}


def validate_manifest(out, size, tiles):
    """Collection is bound to one successfully launched invocation, never newest files."""
    manifest = json.loads((out/MANIFEST).read_text())
    if manifest.get('size_mkn') != [size]*3 or manifest.get('logical_tile_mkn') != list(tiles):
        raise ValueError('invocation manifest size/tiles do not match requested collection')
    if manifest.get('state') != 'hardware_completed':
        raise ValueError('invocation has no bound successfully completed hardware run')
    for name in ('pb', 'packed_configs', 'instructions', 'report', 'runtime_config', 'hardware_log', 'completion_log'):
        entry = manifest['artifacts'][name]
        if sha(Path(entry['path'])) != entry['sha256']:
            raise ValueError(f'invocation artifact changed: {name}')
    # Roofline placement uses this design; do not reinterpret an old run with a new design.
    if sha(DESIGN) != manifest['producer']['design_sha256']:
        raise ValueError('design changed since invocation')
    for name, expected in [('pb', out/'step/mmu_three_buffer_spatial.pb'),
                           ('packed_configs', out/'hwsim/graph/PackedConfigs.bsv'),
                           ('instructions', out/'step/instructions.hex')]:
        if Path(manifest['artifacts'][name]['path']).resolve() != expected.resolve():
            raise ValueError(f'invocation artifact belongs to a different output: {name}')
    runtime_path = Path(manifest['artifacts']['runtime_config']['path'])
    runtime = json.loads(runtime_path.read_text())
    if Path(runtime['instructions']).resolve() != (out/'step/instructions.hex').resolve():
        raise ValueError('runtime instruction path does not match invocation')
    report_path = Path(manifest['artifacts']['report']['path'])
    if runtime_path.parent != report_path.parent or report_path.parent.resolve() != Path(manifest['run_dir']).resolve():
        raise ValueError('report and runtime config do not belong to bound run')
    return manifest, runtime


def io_work(configs):
    """Shape-derived issued IO tiles, distributed across actual DAM partitions."""
    sys.path.insert(0, str(ROOT / 'designs'))
    from design import Design
    design = Design.load(DESIGN)
    nodes = design.nodes()
    work = []
    for gid, body in re.findall(r'ReconfigurableIO_3META_Config config_(\d+) = .*?\{\n(.*?)\n\s*\};', configs.read_text(), re.S):
        io = re.search(r'^    io1: (.*),$', body, re.M)
        if not io or 'Tag_AddressStream' not in io[1]:
            continue
        text = io[1]
        if 'scalar_metadata: True' in text:
            continue
        direction = 'read' if 'direction: tagged Read ' in text else 'write'
        shape = text.split('shape: vecFromListPad(', 1)[1].split(', stride:', 1)[0]
        dimensions = [int(n) for n in re.findall(r'Cons\((\d+),', shape) if int(n)]
        tiles = math.prod(dimensions)
        xy = list(map(int, re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)', body).groups()))
        node = next(n for n in nodes if n.x0 <= xy[0] < n.x0+n.width and n.y0 <= xy[1] < n.y0+n.height)
        work.append({'group_id': int(gid), 'direction': direction, 'physical_tiles': tiles,
                     'bf16_bytes': tiles*512, 'placement_xy': xy, 'dam_node_xy': [node.cx, node.cy]})
    assert sum(w['direction'] == 'read' for w in work) == 8, 'need four input and four shared weight readers'
    assert sum(w['direction'] == 'write' for w in work) == 1, 'need one final writer'
    return work


def roofline(size, tiles, configs, cycles):
    work = io_work(configs)
    reads = sum(w['bf16_bytes'] for w in work if w['direction'] == 'read')
    writes = sum(w['bf16_bytes'] for w in work if w['direction'] == 'write')
    m, k, n = tiles
    assert reads == 2*size*size*(size//(4*n) + size//m), (reads, size, tiles)
    assert writes == 2*size*size
    per_node = {}
    for w in work:
        node = ','.join(map(str, w['dam_node_xy']))
        pair = per_node.setdefault(node, {'read': 0, 'write': 0})
        pair[w['direction']] += w['bf16_bytes']
    flops = 2*size**3
    peak = 16*2*16**3
    ideal_memory_cycles = max(reads/1024, writes/512)
    enforced_memory_cycles = max(max(w['read']/1024, w['write']/512) for w in per_node.values())
    return {'useful_flops': flops, 'useful_flops_per_cycle': flops/cycles,
            'compute_peak_flops_per_cycle': peak, 'compute_utilization': flops/cycles/peak,
            'compute_min_cycles': flops/peak,
            'shape_derived_io_read_bf16_bytes': reads, 'shape_derived_io_write_bf16_bytes': writes,
            'arithmetic_intensity_flops_per_bf16_byte': flops/(reads+writes),
            'intended_single_pool_memory_min_cycles': ideal_memory_cycles,
            'implemented_partition_pools_memory_min_cycles': enforced_memory_cycles,
            'implemented_roof_flops_per_cycle': flops/max(flops/peak, enforced_memory_cycles),
            'memory_scope_note': 'DAM currently refills 2 read + 1 write credits independently per partition. Shape-derived IO excludes any external PMU spills; embedded MMU PMUs reject spills.',
            'io_groups': work, 'io_bytes_by_dam_node': per_node}


def run(command, log, env, timeout):
    with log.open('w') as out:
        proc = subprocess.run(command, cwd=ROOT, env=env, stdout=out, stderr=subprocess.STDOUT, timeout=timeout)
    if proc.returncode:
        raise RuntimeError(f'command exited {proc.returncode}; see {log}')


def collect(out, size, tiles):
    manifest, runtime = validate_manifest(out, size, tiles)
    config = Path(manifest['artifacts']['packed_configs']['path'])
    groups = check(config)
    report_file = Path(manifest['artifacts']['report']['path'])
    report = json.loads(report_file.read_text())
    log = Path(manifest['artifacts']['hardware_log']['path'])
    writes = ends = 0
    errors = []
    for line in log.open(errors='replace'):
        writes += line.startswith('[AW_TRACE ')
        ends += line.startswith('[AW_END ')
        if re.search(r'(^ERROR:|\bFATAL\b|\bFAIL:)', line):
            errors.append(line.strip())
    assert not errors, errors[:5]
    assert writes == (size//16)**2, f'output tile count {writes} != {(size//16)**2}'
    assert ends == 1, f'writer End count {ends} != 1'
    assert report['grid'] == [4,4] and report['grid_n'] == 1
    assert report['observed_quiet_cycles'] >= 20
    cycles = report['execution_cycles']
    completion = Path(manifest['artifacts']['completion_log']['path']).read_text()
    assert re.findall(r'^CHIPLET_EXECUTION_CYCLES=(\d+)$',completion,re.M) == [str(cycles)]
    assert completion.splitlines().count('Chiplet test complete') == 1
    result = {'status': 'completed', 'size_mkn': [size]*3, 'logical_tile_mkn': list(tiles),
              'physical_tile': [16,16], 'spatial_grid_kn': [4,4], 'design': str(DESIGN),
              'scalar_bits': 1, 'mock_tensor_reads': True, 'mock_tensor_writes': True,
              'host_opt_level': runtime.get('opt_level'),
              'execution_cycles': cycles, 'output_tiles': writes, 'writer_ends': ends,
              'mapping': groups, 'report_file': str(report_file),
              'roofline': roofline(size, tiles, config, cycles),
              'provenance': {**manifest['producer'],
                             **{name+'_sha256': entry['sha256'] for name, entry in manifest['artifacts'].items()},
                             'invocation_manifest': str(out/MANIFEST),
                             'environment': manifest['environment'],
                             'dam_node_models': [dict(node, model_cache_key=Path(node['model']).parent.name)
                                                 for node in runtime['nodes']]},
              'dam_report': report}
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--size', type=int, default=1024)
    parser.add_argument('--tiles', nargs=3, type=int, action='append', help='repeat M K N triples; defaults to four points')
    parser.add_argument('--timeout', type=int, default=7200)
    parser.add_argument('--opt-level', type=int, choices=range(4), default=0,
                        help='host C++ optimization (default matches make lightning)')
    parser.add_argument('--build-allowance', type=int, default=14400,
                        help='additional host seconds allowed for uncached hardware builds')
    parser.add_argument('--collect-only', action='store_true')
    parser.add_argument('--out-root', type=Path, default=ROOT/'example/out/mmu-three-buffer/sweep')
    args = parser.parse_args()
    root = args.out_root.resolve()
    root.mkdir(parents=True, exist_ok=True)
    results = []
    for tiles in args.tiles or DEFAULT_TILES:
        tiles = tuple(tiles)
        out = root / ('m%d_k%d_n%d' % tiles)
        out.mkdir(parents=True, exist_ok=True)
        result_path = out/'result.json'
        env = dict(os.environ, **ENVIRONMENT, MMU_GEMM_SIZE=str(args.size),
                   **{'MMU_TILE_'+axis:str(v) for axis,v in zip('MKN',tiles)})
        started = time.time()
        try:
            if not args.collect_only:
                # Invalidate any previous invocation before even reading producer files.
                write_manifest(out, {'state': 'starting', 'size_mkn': [args.size]*3,
                                     'logical_tile_mkn': list(tiles)})
                manifest = {'schema_version': 1, 'state': 'compiling',
                            'started_at_unix': started, 'size_mkn': [args.size]*3,
                            'logical_tile_mkn': list(tiles),
                            'environment': {key: value for key, value in env.items()
                                            if key in ENVIRONMENT or key.startswith(('HWSIM_', 'DAM_', 'MMU_'))},
                            'host_opt_level': args.opt_level,
                            'producer': {'pnr_sha256': sha(ROOT/'hwsim/target/release/pnr'),
                                         'design_sha256': sha(DESIGN),
                                         'program_source_sha256': sha(ROOT/'example/programs/mmu_three_buffer_spatial.py'),
                                         'run_flow_source_sha256': sha(ROOT/'scripts/run_flow.py')},
                            'artifacts': {}}
                write_manifest(out, manifest)
                print(f'START {args.size}^3 tile={tiles}', flush=True)
                run([sys.executable, 'scripts/run_flow.py', 'mmu_three_buffer_spatial', '-c', '--out-dir', str(out)], out/'compile.log', env, 180)
                run([str(ROOT/'hwsim/target/release/pnr'), '--pb', str(out/'step/mmu_three_buffer_spatial.pb'), '--out-dir', str(out/'hwsim')], out/'pnr.log', env, 180)
                check(out/'hwsim/graph/PackedConfigs.bsv')
                manifest['artifacts'] = {'pb': artifact(out/'step/mmu_three_buffer_spatial.pb'),
                                         'packed_configs': artifact(out/'hwsim/graph/PackedConfigs.bsv')}
                manifest['state'] = 'hardware_pending'
                prior_runs = set((out/'hwsim/dam').glob('run-*'))
                write_manifest(out, manifest)
                run([sys.executable, 'scripts/run_flow.py', 'mmu_three_buffer_spatial', '-e',
                     '--chiplet-grid-x','4','--chiplet-grid-y','4','--chiplet-grid-n','1',
                     '--design','monolithic-n4-4x4','--elasticy-backend','dam',
                     '--dam-scalar-bits','1','--dam-max-cycles','1000000',
                     '--dam-opt-level',str(args.opt_level),
                     '--dam-timeout-secs',str(args.timeout),'--out-dir',str(out)],
                    out/'hardware.log', env, args.timeout+args.build_allowance)
                new_runs = set((out/'hwsim/dam').glob('run-*')) - prior_runs
                if len(new_runs) != 1:
                    raise ValueError(f'expected one new DAM run, found {len(new_runs)}')
                run_dir = new_runs.pop().resolve()
                manifest['run_dir'] = str(run_dir)
                manifest['artifacts'].update({
                    'instructions': artifact(out/'step/instructions.hex'),
                    'report': artifact(run_dir/'report.json'),
                    'runtime_config': artifact(run_dir/'runtime-config.json'),
                    'completion_log': artifact(run_dir/'completion.log'),
                    'hardware_log': artifact(out/'hwsim/elasticy_bluesim.log')})
                manifest['state'] = 'hardware_completed'
                write_manifest(out, manifest)
            result = collect(out, args.size, tiles)
        except (Exception, KeyboardInterrupt) as exc:
            result = {'status': 'failed', 'size_mkn': [args.size]*3, 'logical_tile_mkn': list(tiles), 'error': str(exc)}
        result['host_elapsed_seconds'] = time.time()-started
        result_path.write_text(json.dumps(result, indent=2)+'\n')
        results.append(result)
        (root/'results.json').write_text(json.dumps(results, indent=2)+'\n')
        print(f"{result['status'].upper()} tile={tiles}: {result.get('execution_cycles', result.get('error'))}", flush=True)
        if result['status'] != 'completed':
            raise SystemExit(1)
    (root/'results.json').write_text(json.dumps(results, indent=2)+'\n')


if __name__ == '__main__':
    main()
