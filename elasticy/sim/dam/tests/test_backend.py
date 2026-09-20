import json
import subprocess
import time
from pathlib import Path
import sys
import pytest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import backend as dam
import cli as dam_cli

@pytest.fixture
def cache(tmp_path, monkeypatch):
    source = tmp_path / 'src/hardware.bsv'
    source.parent.mkdir()
    source.write_text('hardware v1')
    node = tmp_path / 'sim/dam/node'
    node.mkdir(parents=True)
    (node / 'native').mkdir()
    (node / 'native/node_bridge.cpp').write_text('bridge v1')
    (node / 'native/stackfix.c').write_text('stackfix v1')
    (node / 'NodeWorker.bsv').write_text('worker v1')
    (node / 'DamNodeProtocol.bsv').write_text('protocol v1')
    (node / 'DamHybridEdge.bsv').write_text('edge v1')
    monkeypatch.setattr(dam, 'tool_identity', lambda: {'compiler': 'test'})
    builds = []

    def build(repo, directory, grid_n, opt, scalar_bits=1, link_mode="ordinary", *, transport_mode='legacy', grid_x=2, grid_y=2):
        builds.append((grid_n, opt, transport_mode, grid_x, grid_y))
        for name in dam.artifact_names():
            (directory / name).write_text('compiled artifact')
        width, height = 2*grid_n+1, 2*grid_n+2
        hybrid = transport_mode == 'hybrid'
        (directory / 'model.json').write_text(json.dumps({
            'grid_n': grid_n, 'protocol_version': 4, 'scalar_bits': scalar_bits,
            'opt_level': opt, 'link_mode': link_mode, 'transport_mode': int(hybrid),
            'grid_x': grid_x, 'grid_y': grid_y, 'width': width, 'height': height,
            'lanes': (10 if hybrid else 4)*(width+height),
            'data_words': 43 if hybrid else 34, 'config_words': 256,
            'config_bits': 8192,
            'data_bits': 1364 if hybrid else 1086,
            'control_bits': 472 if hybrid else 1086,
            'data_vcs': 4 if hybrid else 0, 'data_depth': 2 if hybrid else 0,
            'control_depth': 2 if hybrid else 0, 'skid_slots': 4 if hybrid else 0,
            'artifact_sha256': {name: dam.digest(directory / name)
                                for name in dam.artifact_names() if name != 'model.json'},
        }))

    monkeypatch.setattr(dam, 'build_model', build)
    return tmp_path, source, builds

def test_cache_reuses_model_and_keeps_grid_n_variants_separate(cache):
    repo, _, builds = cache
    first = dam.ensure_model(repo, 1)
    assert dam.ensure_model(repo, 1) == first
    second = dam.ensure_model(repo, 2)
    assert second != first
    assert dam.valid_cache(first, first.name)
    assert dam.valid_cache(second, second.name)
    assert builds == [(1, 2, 'legacy', 2, 2), (2, 2, 'legacy', 2, 2)]

def test_cache_separates_transport_and_global_topology(cache):
    repo, _, builds = cache
    legacy = dam.ensure_model(repo, 1)
    hybrid = dam.ensure_model(repo, 1, transport_mode='hybrid')
    wide = dam.ensure_model(repo, 1, transport_mode='hybrid', grid_x=3, grid_y=2)
    tall = dam.ensure_model(repo, 1, transport_mode='hybrid', grid_x=3, grid_y=3)
    assert len({legacy, hybrid, wide, tall}) == 4
    assert dam.ensure_model(repo, 1, transport_mode='hybrid', grid_x=3, grid_y=2) == wide
    assert len(builds) == 4
    assert all(dam.valid_cache(path, path.name) for path in (legacy, hybrid, wide, tall))

@pytest.mark.parametrize('name', ['DamNodeProtocol.bsv', 'DamHybridEdge.bsv'])
def test_new_node_source_invalidates_cache(cache, name):
    repo, _, builds = cache
    first = dam.ensure_model(repo, 1, transport_mode='hybrid')
    source = repo / 'sim/dam/node' / name
    source.write_text(source.read_text() + '\nupdated')
    assert dam.ensure_model(repo, 1, transport_mode='hybrid') != first
    assert len(builds) == 2

@pytest.mark.parametrize(('field', 'value'), [
    ('protocol_version', 3), ('transport_mode', 0), ('grid_x', 3),
    ('grid_y', 1), ('width', 9), ('height', 9), ('lanes', 44),
    ('data_words', 1), ('config_words', 0), ('data_bits', 0),
    ('control_bits', 2000), ('data_vcs', 1), ('control_depth', 1),
    ('skid_slots', 3),
])
def test_wrong_v4_descriptor_is_not_published(cache, monkeypatch, field, value):
    repo, _, _ = cache
    original = dam.build_model
    def wrong(*args, **kwargs):
        original(*args, **kwargs)
        manifest = args[1] / 'model.json'
        metadata = json.loads(manifest.read_text())
        metadata[field] = value
        manifest.write_text(json.dumps(metadata))
    monkeypatch.setattr(dam, 'build_model', wrong)
    with pytest.raises(ValueError, match='metadata|descriptor'):
        dam.ensure_model(repo, 1, transport_mode='hybrid', grid_x=2, grid_y=2)
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))

@pytest.mark.parametrize(('field', 'value'), [
    ('config_words', 1),
    ('config_bits', 4096),
])
def test_inconsistent_config_envelope_is_not_published(cache, monkeypatch, field, value):
    repo, _, _ = cache
    original = dam.build_model
    def wrong(*args, **kwargs):
        original(*args, **kwargs)
        manifest = args[1] / 'model.json'
        metadata = json.loads(manifest.read_text())
        metadata[field] = value
        manifest.write_text(json.dumps(metadata))
    monkeypatch.setattr(dam, 'build_model', wrong)
    with pytest.raises(ValueError, match='config'):
        dam.ensure_model(repo, 1)
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))

def test_wrong_manifest_artifact_hash_is_not_published(cache, monkeypatch):
    repo, _, _ = cache
    original = dam.build_model
    def wrong(*args, **kwargs):
        original(*args, **kwargs)
        manifest = args[1] / 'model.json'
        metadata = json.loads(manifest.read_text())
        metadata['artifact_sha256']['node'] = '0'*64
        manifest.write_text(json.dumps(metadata))
    monkeypatch.setattr(dam, 'build_model', wrong)
    with pytest.raises(ValueError, match='artifact'):
        dam.ensure_model(repo, 1)
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))

@pytest.mark.parametrize(('mode', 'x', 'y'), [
    ('unknown', 2, 2), ('legacy', 0, 2), ('legacy', 22, 2),
    ('legacy', 2, 17),
])
def test_invalid_build_mode_or_topology_is_rejected_before_build(cache, mode, x, y):
    repo, _, builds = cache
    with pytest.raises(ValueError):
        dam.ensure_model(repo, 1, transport_mode=mode, grid_x=x, grid_y=y)
    assert not builds

@pytest.mark.parametrize(('options', 'model_name'), [
    ([], 'legacy-2-2'),
    (['--transport-mode', 'hybrid', '--grid-x', '3', '--grid-y', '4'], 'hybrid-3-4'),
])
def test_cli_build_forwards_mode_and_topology(monkeypatch, capsys, tmp_path, options, model_name):
    def model(repo, grid_n, opt, scalar, link, **kwargs):
        return tmp_path / f"{kwargs['transport_mode']}-{kwargs['grid_x']}-{kwargs['grid_y']}"
    monkeypatch.setattr(dam_cli.backend, 'ensure_model', model)
    monkeypatch.setattr(dam_cli.backend, 'ensure_driver', lambda repo: tmp_path / 'driver')
    monkeypatch.setattr(sys, 'argv', ['dam', 'build', *options])
    dam_cli.main()
    result = json.loads(capsys.readouterr().out)
    assert result == {'model': str(tmp_path / model_name / 'node'),
                      'driver': str(tmp_path / 'driver')}

def test_build_model_passes_mode_and_topology_to_compiler(monkeypatch, tmp_path):
    commands = []
    monkeypatch.setattr(dam.subprocess, 'run', lambda command, **kwargs: commands.append(command))
    dam.build_model(tmp_path, tmp_path / 'output', 2, 3, transport_mode='hybrid',
                    grid_x=4, grid_y=5)
    command, = commands
    assert command[command.index('--transport-mode')+1] == 'hybrid'
    assert command[command.index('--grid-x')+1] == '4'
    assert command[command.index('--grid-y')+1] == '5'

def test_changed_hardware_and_corrupt_artifact_trigger_rebuild(cache):
    repo, source, builds = cache
    original = dam.ensure_model(repo, 1)
    (original / 'node.so').write_text('corrupted')
    assert dam.ensure_model(repo, 1) == original
    source.write_text('hardware v2')
    assert dam.ensure_model(repo, 1) != original
    assert len(builds) == 3

def test_malformed_cache_record_triggers_rebuild(cache):
    repo, _, builds = cache
    directory = dam.ensure_model(repo, 1)
    (directory / 'cache.json').write_text('[]')
    assert dam.ensure_model(repo, 1) == directory
    assert len(builds) == 2

def test_failed_build_is_never_published(cache, monkeypatch):
    repo, _, _ = cache

    def fail(*args, **kwargs):
        raise RuntimeError('compiler failed')

    monkeypatch.setattr(dam, 'build_model', fail)
    with pytest.raises(RuntimeError, match='compiler failed'):
        dam.ensure_model(repo, 1)
    parent = repo / 'sim/dam/artifacts/node-cache'
    assert not list(parent.glob('*/cache.json'))
    assert not [p for p in parent.iterdir() if p.is_dir()]

def test_source_change_during_build_is_not_published(cache, monkeypatch):
    repo, source, _ = cache
    original = dam.build_model
    def change(*args, **kwargs):
        original(*args, **kwargs)
        source.write_text('changed during compilation')
    monkeypatch.setattr(dam, 'build_model', change)
    with pytest.raises(RuntimeError, match='changed during build'):
        dam.ensure_model(repo, 1)
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))

def test_log_merging_preserves_analysis_events_and_hardware_failures(tmp_path):
    event = '[AW_TRACE CC:123 file_path_id:7 tensor_shape:1,2 st:1 end:1]\n'
    (tmp_path / 'chip_0.log').write_text(event + 'FAIL: hardware error\n')
    errors = dam.merge_logs(tmp_path, tmp_path / 'combined.log', 1)
    text = (tmp_path / 'combined.log').read_text()
    assert event in text
    assert errors == ['FAIL: hardware error']
    assert 'ERROR: FAIL: hardware error' in text

@pytest.mark.parametrize('sidecar', ['driver.log', 'completion.log'])
def test_log_merging_detects_errors_outside_worker_logs(tmp_path, sidecar):
    (tmp_path / 'chip_0.log').write_text('worker exited normally\n')
    (tmp_path / sidecar).write_text('ERROR: incomplete simulation\n')
    assert dam.merge_logs(tmp_path, tmp_path / 'combined.log', 1)

def test_timeout_kills_worker_even_when_driver_exits_on_term(tmp_path):
    heartbeat = tmp_path / 'heartbeat'
    worker = tmp_path / 'worker.py'
    worker.write_text('''import signal, time, sys
signal.signal(signal.SIGTERM, signal.SIG_IGN)
with open(sys.argv[1], 'a', buffering=1) as log:
    while True:
        log.write('alive\\n')
        time.sleep(0.02)
''')
    parent = tmp_path / 'parent.py'
    parent.write_text('''import subprocess, sys, time
subprocess.Popen([sys.executable, sys.argv[1], sys.argv[2]])
time.sleep(60)
''')
    with pytest.raises(subprocess.TimeoutExpired):
        dam.run_process([sys.executable, str(parent), str(worker), str(heartbeat)],
                        tmp_path, tmp_path / 'driver.log', 0.5)
    size = heartbeat.stat().st_size
    assert size > 0
    time.sleep(0.1)
    assert heartbeat.stat().st_size == size


def test_standalone_relative_paths_mesh_and_bandwidth_use_exact_topology(cache, monkeypatch):
    repo, _, builds = cache
    data = repo / 'inputs'
    data.mkdir()
    (data / 'instructions.hex').write_text('00000000\n')
    monkeypatch.setattr(dam, 'ensure_driver', lambda root: repo / 'driver')
    configs = []

    def execute(command, cwd, log_path, timeout):
        config = json.loads(Path(command[-1]).read_text())
        configs.append(config)
        assert cwd == data
        assert Path(config['instructions']) == data / 'instructions.hex'
        directory = Path(config['run_dir'])
        for i in range(config['grid_x'] * config['grid_y']):
            (directory / f'chip_{i}.log').write_text('[AW_END CC:10 end:1]\n')
        (directory / 'report.json').write_text(json.dumps({
            'grid': [config['grid_x'], config['grid_y']], 'grid_n': 1,
            'observed_quiet_cycles': 20, 'global_done_cycle': 100,
            'simulated_cycles': 256, 'execution_cycles': 80}))
        (directory / 'completion.log').write_text('CHIPLET_EXECUTION_CYCLES=80\nChiplet test complete\n')
        log_path.write_text('driver finished\n')
        return 0

    monkeypatch.setattr(dam, 'run_process', execute)
    path = repo / 'config.json'
    for nx, ny, period, mode in [(2, 2, 1, None), (4, 8, 8, 'hybrid')]:
        config = {'grid_x': nx, 'grid_y': ny, 'grid_n': 1, 'data_dir': 'inputs',
                  'instructions': 'inputs/instructions.hex', 'run_dir': f'run-{nx}',
                  'credits': 2, 'period': period}
        if mode:
            config['transport_mode'] = mode
        path.write_text(json.dumps(config))
        assert dam.run_config(path, elasticy_root=repo)[0]
        assert json.loads(path.read_text()) == config  # User config is never rewritten.
    assert configs[0]['model'] != configs[1]['model']
    assert configs[1]['period'] == 8
    assert builds == [(1, 2, 'legacy', 2, 2), (1, 2, 'hybrid', 4, 8)]
    config['model'] = configs[0]['model']
    path.write_text(json.dumps(config))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **kw: pytest.fail('explicit model must not build'))
    assert dam.run_config(path, elasticy_root=repo)[0]


def test_standalone_rejects_oversized_mesh_before_build(tmp_path, monkeypatch):
    path = tmp_path / 'config.json'
    path.write_text(json.dumps({'grid_x': 16, 'grid_y': 17, 'grid_n': 1}))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **kw: pytest.fail('must validate before building'))
    with pytest.raises(ValueError, match='coordinates'):
        dam.run_config(path)

def test_scalar_and_link_settings_have_separate_cache_entries(cache):
    repo, _, _ = cache
    identities = [dam.model_identity(repo, 1, 2, bits, link)
                  for bits, link in [(1, 'ordinary'), (4, 'ordinary'), (1, 'symbolic')]]
    assert len({json.dumps(x, sort_keys=True) for x in identities}) == 3


def test_wrong_scalar_build_is_not_published(cache, monkeypatch):
    repo, _, _ = cache
    original = dam.build_model
    def wrong(*args, **kwargs):
        original(*args, **kwargs)
        manifest = args[1] / 'model.json'
        metadata = json.loads(manifest.read_text())
        metadata['scalar_bits'] = 4
        manifest.write_text(json.dumps(metadata))
    monkeypatch.setattr(dam, 'build_model', wrong)
    with pytest.raises(ValueError, match='metadata does not match'):
        dam.ensure_model(repo, 1)
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))


def test_force_rebuild_refreshes_valid_cache_and_preserves_it_on_failure(cache, monkeypatch):
    repo, _, builds = cache
    directory = dam.ensure_model(repo, 1)
    assert dam.ensure_model(repo, 1, force_rebuild=True) == directory
    assert len(builds) == 2
    assert dam.valid_cache(directory, directory.name)
    assert dam.ensure_model(repo, 1) == directory
    assert len(builds) == 2

    def fail(*args, **kwargs):
        raise RuntimeError('compiler failed')

    monkeypatch.setattr(dam, 'build_model', fail)
    with pytest.raises(RuntimeError, match='compiler failed'):
        dam.ensure_model(repo, 1, force_rebuild=True)
    assert dam.valid_cache(directory, directory.name)
