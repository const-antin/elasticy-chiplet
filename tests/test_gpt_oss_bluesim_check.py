"""Completion audit must reject a quiet simulator that skipped output work."""
import hashlib
import json
from pathlib import Path
import sys

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts'))
from check_gpt_oss_bluesim import check, expected_writers


def write_json(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(value))


@pytest.fixture
def run_fixture(tmp_path):
    out, run = tmp_path / 'out', tmp_path / 'run'
    run.mkdir()
    image = b'000014e6\n' + b'fixture\n' * 5350
    for path in [out / 'hwsim/encoder/instructions.hex', out / 'step/instructions.hex']:
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_bytes(image)
    write_json(out / 'hwsim/encoder-comparison.json',
               dict(instructions=5350, sha256=hashlib.sha256(image).hexdigest()))
    write_json(out / 'step/gpt_oss_layer_manifest.json', dict(
        config=dict(hidden_size=2880, intermediate_size=2880, num_attention_heads=64,
                    num_key_value_heads=8, head_dim=64, num_experts=128, experts_per_token=4),
        full_model_dimensions=True, context=2048, layer_index=1,
        expert_kernel=dict(tensor_parallel=64, expert_parallel=1, waves=4),
        streams=[dict(node_id=3858, category='activation_write', name='output')]))
    source = out / 'hwsim/graph/PackedConfigs.bsv'
    source.parent.mkdir()
    source.write_text('AddressStreamCfg{ direction: tagged Write {input_idx: 0}, '
                      'start: tagged Self, shape: vecFromListPad('
                      'Cons(0, Cons(0, Cons(0, Cons(0, Cons(0, Cons(1, Cons(1, Cons(2, Nil)))))))), 0), '
                      'stride: unused, file_path_id: 3858, scalar_metadata: False, '
                      'ragged: vecFromListPad(replicate(False), False), ragged_extents: unused }\n')
    nodes = [dict(index=i, location_acknowledged=True, configs_written=5350,
                  last_status=3, start_cycle=6000, simulated_cycles=6120,
                  sent=1, received=1) for i in range(64)]
    write_json(run / 'report.json', dict(grid=[8, 8], grid_n=4, instructions=5350,
               execution_cycles=100, start_cycle=6000, global_done_cycle=6100,
               simulated_cycles=6120, observed_quiet_cycles=20, nodes=nodes,
               boundary_transfers=64, cache_transfers=0))
    write_json(run / 'runtime-config.json', dict(data_dir=str(out / 'step'), memory_backend='pmu', cache_memory=False))
    (run / 'completion.log').write_text('CHIPLET_EXECUTION_CYCLES=100\nChiplet test complete\n')
    for i in range(64):
        (run / f'chip_{i}.log').write_text('')
    (run / 'chip_0.log').write_text(
        '[AW_TRACE CC:6097 file_path_id:3858 tensor_shape:1,1,2,0,0,0,0,0 st:0 end:0]\n'
        '[AW_TRACE CC:6098 file_path_id:3858 tensor_shape:1,1,2,0,0,0,0,0 st:1 end:0]\n'
        '[AW_END CC:6099 file_path_id:3858 tensor_shape:1,1,2,0,0,0,0,0 st:0 end:1]\n')
    return out, run


def test_valid_completion(run_fixture):
    result = check(*run_fixture)
    assert result['passed'] and result['output_tiles'] == 2


@pytest.mark.parametrize('fault', ['empty', 'missing_end', 'missing_tile', 'extra_tile',
                                 'after_end', 'duplicate_owner', 'wrong_shape', 'unknown_writer',
                                 'incomplete_config', 'missing_node', 'undrained', 'changed_image',
                                 'before_execution', 'after_completion'])
def test_false_completion_rejected(run_fixture, fault):
    out, run = run_fixture
    log = run / 'chip_0.log'
    lines = log.read_text().splitlines(keepends=True)
    if fault == 'empty': log.write_text('')
    elif fault == 'missing_end': log.write_text(''.join(lines[:2]))
    elif fault == 'missing_tile': log.write_text(''.join(lines[1:]))
    elif fault == 'extra_tile': log.write_text(lines[0] + ''.join(lines))
    elif fault == 'after_end': log.write_text(''.join(lines) + lines[0])
    elif fault == 'duplicate_owner': (run / 'chip_1.log').write_text(lines[0])
    elif fault == 'wrong_shape': log.write_text(''.join(lines).replace('1,1,2,', '1,2,1,'))
    elif fault == 'unknown_writer': log.write_text(''.join(lines).replace('3858', '9999'))
    elif fault == 'before_execution': log.write_text(''.join(lines).replace('CC:6097', 'CC:5999'))
    elif fault == 'after_completion': log.write_text(''.join(lines).replace('CC:6099', 'CC:6101'))
    elif fault == 'changed_image': (out / 'step/instructions.hex').write_text('different')
    else:
        report = json.loads((run / 'report.json').read_text())
        if fault == 'incomplete_config': report['nodes'][0]['configs_written'] -= 1
        if fault == 'missing_node': report['nodes'].pop()
        if fault == 'undrained': report['nodes'][0]['received'] = 0
        write_json(run / 'report.json', report)
    with pytest.raises(ValueError):
        check(out, run)


def test_reject_unsupported_dynamic_writer(run_fixture):
    out, _ = run_fixture
    source = out / 'hwsim/graph/PackedConfigs.bsv'
    source.write_text(source.read_text().replace('tagged Self', 'tagged Input'))
    with pytest.raises(ValueError, match='self-started'):
        expected_writers(source, out / 'step/gpt_oss_layer_manifest.json')


def test_updated_buffered_instruction_count(run_fixture):
    out, run = run_fixture
    count = 5484
    image = f'{count:08x}\n'.encode() + b'fixture\n' * count
    for path in [out / 'hwsim/encoder/instructions.hex', out / 'step/instructions.hex']:
        path.write_bytes(image)
    write_json(out / 'hwsim/encoder-comparison.json',
               dict(instructions=count, sha256=hashlib.sha256(image).hexdigest()))
    report = json.loads((run / 'report.json').read_text())
    report['instructions'] = count
    for node in report['nodes']:
        node['configs_written'] = count
    write_json(run / 'report.json', report)
    assert check(out, run)['instructions'] == count


@pytest.mark.parametrize('fault', ['reduced_dimensions', 'windowed', 'short_context', 'expert_parallel'])
def test_reject_wrong_layer_scope(run_fixture, fault):
    out, run = run_fixture
    path = out / 'step/gpt_oss_layer_manifest.json'
    manifest = json.loads(path.read_text())
    if fault == 'reduced_dimensions': manifest['config']['hidden_size'] = 128
    elif fault == 'windowed': manifest['layer_index'] = 0
    elif fault == 'short_context': manifest['context'] = 17
    else: manifest['expert_kernel']['expert_parallel'] = 4
    write_json(path, manifest)
    with pytest.raises(ValueError):
        check(out, run)


@pytest.mark.parametrize('fault', [None, 'schedule', 'manifest_hash', 'native_hash',
                                   'encoder_source', 'buffer_detour', 'wrong_parallelism'])
def test_spatial_completion_requires_matching_verified_routes(run_fixture, fault):
    out, run = run_fixture
    manifest_path = out / 'step/gpt_oss_layer_manifest.json'
    manifest = json.loads(manifest_path.read_text())
    flash = dict(head_parallel_degree=8, sequence_parallel_degree=8,
                 chiplet_count=64, engines=list(range(64)))
    if fault == 'wrong_parallelism': flash['sequence_parallel_degree'] = 4
    manifest['flashdecode'] = flash
    write_json(manifest_path, manifest)
    source = out / 'hwsim/graph/PackedConfigs.bsv'
    native_hash = hashlib.sha256(source.read_bytes()).hexdigest()
    routes = dict(schedule=dict(flash), validation={k:True for k in
                  ('ownership', 'query_forwarding', 'reduction_edges',
                   'reduction_buffer_locality', 'kv_reader_ownership')},
                  source_hashes=dict(manifest_sha256=hashlib.sha256(manifest_path.read_bytes()).hexdigest(),
                                     packed_source_sha256=native_hash))
    info_path = out / 'hwsim/encoder-comparison.json'
    info = json.loads(info_path.read_text())
    info['packed_source_sha256'] = native_hash
    if fault == 'schedule': routes['schedule']['local_chunks'] = 99
    if fault == 'manifest_hash': routes['source_hashes']['manifest_sha256'] = 'stale'
    if fault == 'native_hash': routes['source_hashes']['packed_source_sha256'] = 'stale'
    if fault == 'encoder_source': info['packed_source_sha256'] = 'different'
    if fault == 'buffer_detour': routes['validation']['reduction_buffer_locality'] = False
    write_json(info_path, info)
    write_json(out / 'hwsim/spatial-attention-routes.json', routes)
    if fault is None:
        assert check(out, run)['passed']
    else:
        with pytest.raises(ValueError):
            check(out, run)


def test_explicit_128k_context_scope(run_fixture):
    out, run = run_fixture
    path = out / 'step/gpt_oss_layer_manifest.json'
    manifest = json.loads(path.read_text())
    manifest['context'] = 131072
    write_json(path, manifest)
    assert check(out, run, expected_context=131072)['passed']
    with pytest.raises(ValueError):
        check(out, run)
