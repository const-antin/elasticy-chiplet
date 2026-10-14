#!/usr/bin/env python3
"""Audit full GPT-OSS layer control completion on the TP64/EP1 8x8 n4 fabric.

Requires a successful DAM run plus all static native AddressWriter streams.
This does not validate tensor values or memory bandwidth. Synthetic tensor
payload runs are supported; accepted hardware writes must still be traced.
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import re

from analyze_cross_sim_io import _AW_TRACE_RE


def require(condition, message):
    if not condition:
        raise ValueError(message)


def expected_writers(source: Path, manifest: Path):
    stores = {int(s['node_id']): s for s in json.loads(manifest.read_text())['streams']
              if s['category'] in ('activation_write', 'kv_write', 'debug_write')}
    writers = {}
    for line in source.read_text().splitlines():
        if 'direction: tagged Write' not in line:
            continue
        require('start: tagged Self,' in line, 'only self-started writers supported')
        require('scalar_metadata: False,' in line, 'metadata writers unsupported')
        shape_text = re.search(r'shape: vecFromListPad\((.*?), stride:', line)
        ragged = re.search(r'ragged: vecFromListPad\((.*?), ragged_extents:', line)
        identity = re.search(r'file_path_id: (\d+),', line)
        require(shape_text and ragged and identity, 'unsupported native writer syntax')
        require('True' not in ragged[1], 'ragged writers unsupported')
        dims = [int(v) for v in re.findall(r'Cons\((\d+),', shape_text[1])]
        require(len(dims) == 8 and any(dims), 'invalid static writer shape')
        fid = int(identity[1])
        require(fid not in writers, f'duplicate writer {fid}')
        shape = [d for d in dims if d]
        writers[fid] = dict(shape=shape, tiles=math.prod(shape))
    require(writers and set(writers) == set(stores), 'native writers differ from STeP stores')
    for fid, writer in writers.items():
        writer['name'] = stores[fid]['name']
    return writers


def check(out: Path, run: Path, expected_context: int = 2048, expected_grid: int = 8, expected_grid_n: int = 4):
    chiplets = expected_grid * expected_grid
    report = json.loads((run / 'report.json').read_text())
    config = json.loads((run / 'runtime-config.json').read_text())
    require(config.get('memory_backend') == 'pmu' and not config.get('cache_memory'),
            'run did not select regular PMUs')
    require(report['grid'] == [expected_grid, expected_grid] and report['grid_n'] == expected_grid_n, 'wrong hardware grid')
    count = json.loads((out / 'hwsim/encoder-comparison.json').read_text())['instructions']
    manifest = json.loads((out / 'step/gpt_oss_layer_manifest.json').read_text())
    dimensions = dict(hidden_size=2880, intermediate_size=2880, num_attention_heads=64,
                      num_key_value_heads=8, head_dim=64, num_experts=128, experts_per_token=4)
    require(manifest.get('full_model_dimensions') is True
            and all(manifest.get('config', {}).get(k) == v for k, v in dimensions.items())
            and manifest.get('context') == expected_context and manifest.get('layer_index') == 1,
            'wrong full-layer dimensions or attention context')
    flash = manifest.get('flashdecode')
    if flash is not None:
        hp, sp = flash['head_parallel_degree'], flash['sequence_parallel_degree']
        require(hp in (1,2,4,8) and hp*sp == chiplets
                and flash['chiplet_count'] == chiplets and len(flash['engines']) == chiplets,
                'wrong spatial attention parallelism')
        routes = json.loads((out / 'hwsim/spatial-attention-routes.json').read_text())
        require(routes['schedule'] == flash, 'route audit uses a different attention schedule')
        require(all(routes['validation'].get(k) is True for k in
                    ('ownership','query_forwarding','reduction_edges',
                     'reduction_buffer_locality','kv_reader_ownership')),
                'spatial attention routes or KV ownership unverified')
        hashes = routes.get('source_hashes', {})
        for key, path in (
                ('manifest_sha256', out / 'step/gpt_oss_layer_manifest.json'),
                ('packed_source_sha256', out / 'hwsim/graph/PackedConfigs.bsv')):
            require(hashes.get(key) == hashlib.sha256(path.read_bytes()).hexdigest(),
                    f'spatial route audit is stale: {key}')
        encoder_info = json.loads((out / 'hwsim/encoder-comparison.json').read_text())
        require(encoder_info.get('packed_source_sha256') == hashes['packed_source_sha256'],
                'encoder and spatial route audit used different native programs')
    schedule = manifest.get('expert_kernel', {})
    require(schedule.get('tensor_parallel') == chiplets and schedule.get('expert_parallel') == 1
            and schedule.get('waves') == 4, 'wrong expert parallelism')
    require(type(count) is int and count > 0 and report['instructions'] == count,
            'wrong full-layer program')
    reference = out / 'hwsim/encoder/instructions.hex'
    actual = Path(config['data_dir']) / 'instructions.hex'
    encoded_lines = reference.read_text().splitlines()
    require(int(encoded_lines[0], 16) == count and len(encoded_lines) == count + 1,
            'encoded instruction count differs from verified program')
    expected_sha = json.loads((out / 'hwsim/encoder-comparison.json').read_text())['sha256']
    require(hashlib.sha256(reference.read_bytes()).hexdigest() == expected_sha,
            'verified encoder image changed')
    require(hashlib.sha256(actual.read_bytes()).hexdigest() == expected_sha,
            'executed program differs from verified encoding')
    require(report['execution_cycles'] > 0 and report['global_done_cycle'] > report['start_cycle'],
            'no execution interval')
    require(report['execution_cycles'] == report['global_done_cycle'] - report['start_cycle'],
            'inconsistent execution interval')
    require(report['observed_quiet_cycles'] == report['simulated_cycles'] - report['global_done_cycle']
            and report['observed_quiet_cycles'] >= config.get('quiet_cycles', 20),
            'missing quiet completion suffix')
    completion = (run / 'completion.log').read_text()
    require(re.findall(r'^CHIPLET_EXECUTION_CYCLES=(\d+)$', completion, re.M)
            == [str(report['execution_cycles'])]
            and completion.splitlines().count('Chiplet test complete') == 1,
            'missing or inconsistent completion markers')
    nodes = report['nodes']
    require(len(nodes) == chiplets and {n['index'] for n in nodes} == set(range(chiplets)),
            'missing or duplicate chiplet reports')
    for node in nodes:
        require(node['location_acknowledged'] and node['configs_written'] == count,
                f'chiplet {node["index"]} did not load the program')
        require(node['last_status'] & 2 and not node['last_status'] & 4,
                f'chiplet {node["index"]} did not finish idle')
        require(node['start_cycle'] == report['start_cycle']
                and node['simulated_cycles'] == report['simulated_cycles'],
                'chiplets did not execute the same interval')
    sent = sum(n['sent'] for n in nodes)
    require(sent > 0 and sent == sum(n['received'] for n in nodes)
            and sent == report['boundary_transfers'], 'missing or undrained boundary traffic')
    require(report['cache_transfers'] == 0, 'unexpected cache traffic')
    writers = expected_writers(out / 'hwsim/graph/PackedConfigs.bsv',
                               out / 'step/gpt_oss_layer_manifest.json')
    tiles, ends, owners = Counter(), Counter(), {}
    for node in nodes:
        path = run / f'chip_{node["index"]}.log'
        with path.open() as log:
            for line in log:
                require(not line.startswith('ERROR:') and 'Fatal:' not in line,
                        f'hardware error in {path}')
                match = _AW_TRACE_RE.search(line)
                if not match:
                    continue
                cycle, fid, shape, _, end = match.groups()
                require(report['start_cycle'] <= int(cycle) <= report['global_done_cycle'],
                        'output event outside execution interval')
                fid = int(fid)
                require(fid in writers, f'unexpected output writer {fid}')
                require(not ends[fid], f'writer {fid} emitted after End')
                require(owners.setdefault(fid, node['index']) == node['index'],
                        f'writer {fid} executed on multiple chiplets')
                require([int(d) for d in shape.split(',') if int(d)] == writers[fid]['shape'],
                        f'writer {fid} changed shape')
                if '[AW_END ' in line:
                    require(end == '1', f'invalid End for writer {fid}')
                    ends[fid] += 1
                else:
                    require(end == '0', f'invalid data event for writer {fid}')
                    tiles[fid] += 1
    for fid, writer in writers.items():
        require(tiles[fid] == writer['tiles'] and ends[fid] == 1,
                f'writer {fid}: {tiles[fid]}/{writer["tiles"]} tiles, {ends[fid]} Ends')
        writer.update(file_path_id=fid, observed_tiles=tiles[fid], end_count=ends[fid], chiplet=owners[fid])
    topk_audit = None
    if manifest.get('live_topk'):
        from audit_live_topk import audit as audit_topk
        topk_audit = audit_topk(out, run)
        (run/'live-topk-audit.json').write_text(json.dumps(topk_audit,indent=2)+'\n')
    return dict(passed=True, live_topk=topk_audit, scope='full-layer hardware control/transport completion; not numerical or HBM validation',
                run=str(run), grid=report['grid'], grid_n=report['grid_n'],
                instructions=count, execution_cycles=report['execution_cycles'],
                boundary_transfers=sent, output_tiles=sum(tiles.values()), sinks=list(writers.values()))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--out', type=Path, required=True)
    parser.add_argument('--run', type=Path, required=True)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    try:
        result = check(args.out, args.run)
    except (ValueError, OSError, KeyError) as exc:
        args.output.write_text(json.dumps(dict(passed=False, error=str(exc)), indent=2) + '\n')
        raise SystemExit(str(exc))
    args.output.write_text(json.dumps(result, indent=2) + '\n')
    print(f'PASS: 64 chiplets, {len(result["sinks"])} output streams, {result["output_tiles"]} tiles')


if __name__ == '__main__':
    main()
