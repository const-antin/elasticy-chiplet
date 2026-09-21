import json
import subprocess
import time
from pathlib import Path
import sys
import pytest
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import backend as dam

@pytest.fixture
def cache(tmp_path, monkeypatch):
    source = tmp_path / 'hardware.bsv'
    source.write_text('hardware v1')
    monkeypatch.setattr(dam, 'source_files', lambda repo, design_build=False: [source])
    monkeypatch.setattr(dam, 'tool_identity', lambda: {'compiler': 'test'})
    builds = []

    def build(repo, directory, grid_n, opt, scalar_bits=1, link_mode="ordinary",
              design_path=None, node_class=None):
        builds.append((grid_n, opt) if design_path is None else (node_class, opt))
        for name in dam.artifact_names():
            (directory / name).write_text('compiled artifact')
        metadata = {'grid_n': grid_n, 'protocol_version': 5, 'scalar_bits': scalar_bits,
                    'opt_level': opt, 'link_mode': link_mode}
        if design_path is not None:
            import design as design_lib
            loaded = design_lib.Design.load(design_path)
            node = loaded.node_classes()[node_class][0]
            metadata |= {'node_class': node_class, 'design_fingerprint': loaded.fingerprint(),
                         'width': node.width, 'height': node.height, 'lanes': node.lanes}
        (directory / 'model.json').write_text(json.dumps(metadata))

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
    assert builds == [(1, 2), (2, 2)]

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

    def fail(*args):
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
    def change(*args):
        original(*args)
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


def test_standalone_relative_paths_mesh_and_bandwidth_reuse(cache, monkeypatch):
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
    for nx, ny, period in [(2, 2, 1), (4, 2, 8)]:
        config = {'grid_x': nx, 'grid_y': ny, 'grid_n': 1, 'data_dir': 'inputs',
                  'instructions': 'inputs/instructions.hex', 'run_dir': f'run-{nx}',
                  'credits': 2, 'period': period}
        path.write_text(json.dumps(config))
        assert dam.run_config(path, elasticy_root=repo)[0]
        assert json.loads(path.read_text()) == config  # User config is never rewritten.
    # Default is the non-chiplet design: a per-node plan, not one shared model.
    assert 'model' not in configs[0] and len(configs[0]['nodes']) == 4
    assert configs[0]['design_mode'] == 'non-chiplet' and configs[0]['bypass'] is True
    assert configs[1]['period'] == 8
    # Both meshes are two node rows tall, so every class is shared and cached.
    assert {entry['class'] for entry in configs[0]['nodes']} == \
        {entry['class'] for entry in configs[1]['nodes']}
    assert len(builds) == len(set(builds)) == 4

    # An explicit precompiled model is a uniform fabric, i.e. the chiplet design.
    uniform = Path(configs[0]['nodes'][0]['model'])
    config |= {'model': str(uniform), 'chiplet': True}
    path.write_text(json.dumps(config))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **k: pytest.fail('explicit model must not build'))
    assert dam.run_config(path, elasticy_root=repo)[0]


def test_explicit_model_requires_a_uniform_chiplet_fabric(tmp_path):
    path = tmp_path / 'config.json'
    path.write_text(json.dumps({'grid_x': 2, 'grid_y': 2, 'grid_n': 1,
                                'model': str(tmp_path / 'node')}))
    with pytest.raises(ValueError, match='uniform chiplet fabric'):
        dam.run_config(path)


def test_standalone_rejects_oversized_mesh_before_build(tmp_path, monkeypatch):
    path = tmp_path / 'config.json'
    # 32 node columns of n=1 is a 65-column chip: one past the coordinate space.
    path.write_text(json.dumps({'grid_x': 32, 'grid_y': 4, 'grid_n': 1}))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **k: pytest.fail('must validate before building'))
    with pytest.raises(ValueError, match='64x64'):
        dam.run_config(path)


def test_chiplet_mesh_keeps_the_looser_legacy_bound(tmp_path, monkeypatch):
    # Replicated tiles spend coordinates on per-chiplet IO rings, so a mesh that
    # fits as one chip can still overflow as chiplets.
    path = tmp_path / 'config.json'
    path.write_text(json.dumps({'grid_x': 16, 'grid_y': 17, 'grid_n': 1, 'chiplet': True}))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **k: pytest.fail('must validate before building'))
    with pytest.raises(ValueError, match='64x64'):
        dam.run_config(path)

def test_scalar_and_link_settings_have_separate_cache_entries(cache):
    repo, _, _ = cache
    identities = [dam.model_identity(repo, 1, 2, bits, link)
                  for bits, link in [(1, 'ordinary'), (4, 'ordinary'), (1, 'symbolic')]]
    assert len({json.dumps(x, sort_keys=True) for x in identities}) == 3


def test_wrong_scalar_build_is_not_published(cache, monkeypatch):
    repo, _, _ = cache
    original = dam.build_model
    def wrong(*args):
        original(*args)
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

    def fail(*args):
        raise RuntimeError('compiler failed')

    monkeypatch.setattr(dam, 'build_model', fail)
    with pytest.raises(RuntimeError, match='compiler failed'):
        dam.ensure_model(repo, 1, force_rebuild=True)
    assert dam.valid_cache(directory, directory.name)
