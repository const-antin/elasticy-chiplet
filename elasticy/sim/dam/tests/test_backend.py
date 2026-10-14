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

    def build(repo, directory, grid_n, opt, scalar_bits=1, link_mode="ordinary", *, transport_mode='legacy', grid_x=2, grid_y=2,
              design_path=None, node_class=None, cache_memory=False, l2_node=False, l2_bypass=False):
        builds.append((node_class or grid_n, opt, transport_mode, grid_x, grid_y))
        for name in dam.artifact_names():
            (directory / name).write_text('compiled artifact')
        width, height = 2*grid_n+1, 2*grid_n+2
        design, node = dam.load_build_design(design_path, node_class)
        if node:
            width, height = node.width, node.height
        hybrid = transport_mode == 'hybrid'
        spill_width, spill_height = dam.spill_size(design, node, transport_mode)
        metadata = {
            'grid_n': grid_n, 'protocol_version': 9, 'scalar_bits': scalar_bits,
            'opt_level': opt, 'link_mode': link_mode, 'transport_mode': int(hybrid),
            'grid_x': grid_x, 'grid_y': grid_y, 'width': width, 'height': height,
            'spill_width': spill_width, 'spill_height': spill_height,
            'lanes': (10 if hybrid else 4)*(width+height) + 14*(spill_width+spill_height),
            'data_words': 43 if hybrid else 35, 'config_words': 256,
            'config_bits': 8192,
            'data_bits': 1364 if hybrid else 1086,
            'control_bits': 472 if hybrid else 1086,
            'data_vcs': 4 if hybrid else 0, 'data_depth': 2 if hybrid else 0,
            'control_depth': 2 if hybrid else 0, 'skid_slots': 4 if hybrid else 0,
            'artifact_sha256': {name: dam.digest(directory / name)
                                for name in dam.artifact_names() if name != 'model.json'},
        }
        if design:
            metadata.update(node_class=node_class, design_fingerprint=design.fingerprint(),
                            design_mode=design.mode)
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
    ('protocol_version', 3), ('protocol_version', 4), ('transport_mode', 0), ('grid_x', 3),
    ('grid_y', 1), ('width', 9), ('height', 9), ('lanes', 44),
    ('data_words', 1), ('config_words', 0), ('data_bits', 0),
    ('control_bits', 2000), ('data_vcs', 1), ('control_depth', 1),
    ('skid_slots', 3),
])
def test_wrong_v5_descriptor_is_not_published(cache, monkeypatch, field, value):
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
    ('unknown', 2, 2), ('legacy', 0, 2), ('legacy', 43, 2),
    ('legacy', 2, 33),
])
def test_invalid_build_mode_or_topology_is_rejected_before_build(cache, mode, x, y):
    repo, _, builds = cache
    with pytest.raises(ValueError):
        dam.ensure_model(repo, 1, transport_mode=mode, grid_x=x, grid_y=y)
    assert not builds

@pytest.mark.parametrize(('options', 'model_name'), [
    ([], 'legacy-1-1'),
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
    assert set(result['models'].values()) == {str(tmp_path / model_name / 'node')}
    assert result['driver'] == str(tmp_path / 'driver')
    assert result['transport_mode'] == model_name.split('-')[0]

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
    for nx, ny, period, mode in [(2, 2, 1, None), (4, 2, 8, 'hybrid')]:
        config = {'grid_x': nx, 'grid_y': ny, 'grid_n': 1, 'data_dir': 'inputs',
                  'instructions': 'inputs/instructions.hex', 'run_dir': f'run-{nx}',
                  'credits': 2, 'period': period}
        if mode:
            config['transport_mode'] = mode
        path.write_text(json.dumps(config))
        assert dam.run_config(path, elasticy_root=repo)[0]
        assert json.loads(path.read_text()) == config  # User config is never rewritten.
    # Default is the non-chiplet design: a per-node plan, not one shared model.
    assert 'model' not in configs[0] and len(configs[0]['nodes']) == 4
    assert configs[0]['design_mode'] == 'non-chiplet' and configs[0]['bypass'] is True
    assert configs[1]['period'] == 8
    # Same local classes require distinct compiled transport/topology models.
    assert {entry['class'] for entry in configs[0]['nodes']} == \
        {entry['class'] for entry in configs[1]['nodes']}
    assert len(builds) == len(set(builds)) == 8
    assert all(build[2:] == ('hybrid', 4, 2) for build in builds[4:])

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
    # 64 node columns of n=1 is a 129-column chip: one past the coordinate space.
    path.write_text(json.dumps({'grid_x': 64, 'grid_y': 4, 'grid_n': 1}))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **k: pytest.fail('must validate before building'))
    with pytest.raises(ValueError, match='128x128'):
        dam.run_config(path)


def test_chiplet_mesh_keeps_the_looser_legacy_bound(tmp_path, monkeypatch):
    # Replicated tiles spend coordinates on per-chiplet IO rings, so a mesh that
    # fits as one chip can still overflow as chiplets.
    path = tmp_path / 'config.json'
    path.write_text(json.dumps({'grid_x': 16, 'grid_y': 33, 'grid_n': 1, 'chiplet': True}))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **k: pytest.fail('must validate before building'))
    with pytest.raises(ValueError, match='128x128'):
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


def uneven_design(tmp_path):
    path = tmp_path / 'uneven.json'
    path.write_text(json.dumps({'name': 'uneven', 'mode': 'non-chiplet',
                               'grid': [['IO', 'CU', 'Rsv'], ['MU', 'PMU', 'Rsv']],
                               'partition': {'col_widths': [1, 2], 'row_heights': [2]}}))
    return dam.design_modules().Design.load(path), path


def test_design_cache_checks_geometry_mode_topology_and_design_identity(cache):
    repo, _, builds = cache
    design, path = uneven_design(repo)
    key = design.nodes()[1].class_key()
    hybrid = dam.ensure_model(repo, 1, design_path=path, node_class=key,
                              transport_mode='hybrid', grid_x=99, grid_y=99)
    metadata = json.loads((hybrid / 'model.json').read_text())
    assert (metadata['width'], metadata['height'], metadata['grid_x'], metadata['grid_y']) == (2, 2, 2, 1)
    # Five hybrid planes, then six spill planes over the node's 3x1 slice.
    assert metadata['lanes'] == 40 + 14*(3+1)
    assert dam.ensure_model(repo, 1, design_path=path, node_class=key,
                             transport_mode='hybrid') == hybrid
    legacy = dam.ensure_model(repo, 1, design_path=path, node_class=key)
    assert legacy != hybrid
    # The same local class with a different number of remote source units
    # needs a new binary, because the global pending-request bound changes.
    data = json.loads(path.read_text())
    data['grid'][0][0] = 'Rsv'
    path.write_text(json.dumps(data))
    assert dam.ensure_model(repo, 1, design_path=path, node_class=key,
                             transport_mode='hybrid') != hybrid
    assert len(builds) == 3


def test_hybrid_design_links_use_each_endpoint_geometry(tmp_path):
    design, _ = uneven_design(tmp_path)
    legacy = dam.design_links(design, 'legacy')
    historical = [list(link) for link in design.links()]
    assert all(link in legacy for link in historical)
    assert len(legacy) == len(historical) + 2
    hybrid = dam.design_links(design, 'hybrid')
    # 20 transport links, then 12 spill links (six planes, one facing port).
    assert len(hybrid) == 34 and len({tuple(link) for link in hybrid}) == 34
    for plane in range(5):
        for row in range(2):
            assert [0, 2+row+plane*6, 1, row+plane*8] in hybrid
            assert [1, row+plane*8, 0, 2+row+plane*6] in hybrid
    # Spill planes follow the five hybrid planes: node 0's 1x1 slice meets
    # node 1's 3x1 slice at one row.
    for plane in range(7):
        assert [0, 5*6 + plane*4 + 1, 1, 5*8 + plane*8] in hybrid
        assert [1, 5*8 + plane*8, 0, 5*6 + plane*4 + 1] in hybrid


def test_one_chip_nodes_get_spill_lanes_and_placement(cache):
    repo, _, _ = cache
    path = dam.DESIGNS_DIR / 'monolithic-n4-4x4.json'
    design = dam.design_modules().Design.load(path)
    corner, bottom = design.nodes()[0], design.nodes()[-1]
    def model(node, mode):
        directory = dam.ensure_model(repo, 1, design_path=path, node_class=node.class_key(),
                                     transport_mode=mode)
        metadata = json.loads((directory / 'model.json').read_text())
        return metadata['spill_width'], metadata['spill_height'], metadata['lanes']
    # Data and credit, then six spill planes over the 3x2 / 3x3 slice.
    assert model(corner, 'legacy') == (3, 2, 4*6 + 14*5)
    assert model(bottom, 'legacy') == (3, 3, 4*5 + 14*6)
    # Hybrid keeps its five planes and gets the same spill planes after them.
    assert model(corner, 'hybrid') == (3, 2, 10*6 + 14*5)
    for mode in ('legacy', 'hybrid'):
        assert dam.spill_placement(design, bottom, mode) == {'spill_origin': [9, 6], 'spill_peers': 0b0101}
    legacy = dam.design_links(design, 'legacy')
    assert any(lane >= corner.lanes for node, lane, _, _ in legacy if node == 0)
    strides = [2*(node.width+node.height) for node in design.nodes()]
    spill = lambda links, planes: sorted((a, lane - planes*strides[a], b, other - planes*strides[b])
                                         for a, lane, b, other in links if lane >= planes*strides[a])
    assert spill(legacy, 2) == spill(dam.design_links(design, 'hybrid'), 5)
    chiplet = dam.design_modules().Design.load(dam.DESIGNS_DIR / 'chiplet-4x4-n1.json')
    assert dam.spill_size(chiplet, chiplet.nodes()[5], 'legacy') == (0, 0)
    assert dam.spill_placement(chiplet, chiplet.nodes()[5], 'legacy')['spill_peers'] == 0


def test_design_source_change_during_build_is_not_published(cache, monkeypatch):
    repo, _, _ = cache
    design, path = uneven_design(repo)
    key = design.nodes()[1].class_key()
    original = dam.build_model
    def change(*args, **kwargs):
        original(*args, **kwargs)
        data = json.loads(path.read_text())
        data['grid'][0][0] = 'Rsv'
        path.write_text(json.dumps(data))
    monkeypatch.setattr(dam, 'build_model', change)
    with pytest.raises(RuntimeError, match='changed during build'):
        dam.ensure_model(repo, 1, design_path=path, node_class=key,
                         transport_mode='hybrid')
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))


def test_design_lane_budget_is_checked_before_compilation(cache):
    repo, _, builds = cache
    path = repo / 'large.json'
    path.write_text(json.dumps({'grid': [['Rsv']*64 for _ in range(64)],
                               'partition': {'col_widths': [64], 'row_heights': [64]}}))
    design = dam.design_modules().Design.load(path)
    with pytest.raises(ValueError, match='1024 boundary lanes'):
        dam.ensure_model(repo, 1, design_path=path, node_class=design.nodes()[0].class_key(),
                         transport_mode='hybrid')
    assert not builds


@pytest.mark.parametrize(('field', 'value'), [('node_class', 'wrong'),
    ('design_fingerprint', 'wrong'), ('design_mode', 'chiplet'), ('width', True),
    ('spill_width', 0), ('spill_height', 5)])
def test_design_manifest_must_match_actual_design(cache, monkeypatch, field, value):
    repo, _, _ = cache
    design, path = uneven_design(repo)
    original = dam.build_model
    def wrong(*args, **kwargs):
        original(*args, **kwargs)
        manifest = args[1] / 'model.json'
        metadata = json.loads(manifest.read_text())
        metadata[field] = value
        manifest.write_text(json.dumps(metadata))
    monkeypatch.setattr(dam, 'build_model', wrong)
    with pytest.raises(ValueError, match='metadata'):
        dam.ensure_model(repo, 1, design_path=path, node_class=design.nodes()[0].class_key())
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))


@pytest.mark.parametrize('invalid', [[], None, 5, 'descriptor'])
def test_nonobject_manifest_is_not_published(cache, monkeypatch, invalid):
    repo, _, _ = cache
    original = dam.build_model
    def wrong(*args, **kwargs):
        original(*args, **kwargs)
        (args[1] / 'model.json').write_text(json.dumps(invalid))
    monkeypatch.setattr(dam, 'build_model', wrong)
    with pytest.raises(ValueError, match='descriptor'):
        dam.ensure_model(repo, 1)
    assert not list((repo / 'sim/dam/artifacts/node-cache').glob('*/cache.json'))


def test_design_builder_uses_actual_topology_and_local_setup_capacity(tmp_path, monkeypatch):
    from build import build_node
    design, path = uneven_design(tmp_path)
    node = design.nodes()[1]
    output = tmp_path / 'build'
    commands = []
    def compile_fake(command, **kwargs):
        commands.append(command)
        if '-u' in command:
            (output / 'bsv/BSV_PMU.bo').write_text('compiled PMU package')
        if '-o' in command:
            artifact = Path(command[command.index('-o')+1])
            artifact.write_text('fake artifact')
            if artifact.name == 'node':
                artifact.with_suffix('.so').write_text('fake model')
    monkeypatch.setenv('BSC', '/fake/bsc')
    monkeypatch.setattr(build_node.subprocess, 'run', compile_fake)
    monkeypatch.setattr(build_node, 'descriptor', lambda *args: {
        'width': 2, 'height': 2, 'transport_mode': 1, 'grid_x': 2, 'grid_y': 1,
        'spill_width': 3, 'spill_height': 1})
    monkeypatch.setattr(sys, 'argv', ['build_node', '--design', str(path),
        '--node-class', node.class_key(), '--transport-mode', 'hybrid',
        '--grid-x', '99', '--grid-y', '99', '--build-dir', str(output)])
    build_node.main()
    elaboration = next(command for command in commands if '-u' in command)
    assert 'CHIPLET_GRID_X=2' in elaboration and 'CHIPLET_GRID_Y=1' in elaboration
    assert not any(arg.startswith('HYBRID_SYSTEM_SOURCE_SLOTS=') for arg in elaboration)
    assert 'NODE_LAYOUT' in elaboration
    assert 'typedef 2 LAYOUT_IC_WIDTH;' in (output / 'layout/NodeLayout.bsv').read_text()
    manifest = json.loads((output / 'model.json').read_text())
    assert manifest['protocol_version'] == 9
    assert manifest['node_class'] == node.class_key()


@pytest.mark.parametrize('mode', ['hybrid', 'legacy'])
def test_zero_source_design_is_rejected_early_only_for_hybrid(tmp_path, monkeypatch, capsys, mode):
    from build import build_node
    path = tmp_path / 'switches-only.json'
    path.write_text(json.dumps({'grid': [['Rsv']],
                               'partition': {'col_widths': [1], 'row_heights': [1]}}))
    output = tmp_path / 'build'
    commands = []
    def compile_fake(command, **kwargs):
        commands.append(command)
        raise RuntimeError('legacy reached compiler')
    monkeypatch.setenv('BSC', '/fake/bsc')
    monkeypatch.setattr(build_node.subprocess, 'run', compile_fake)
    monkeypatch.setattr(sys, 'argv', ['build_node', '--design', str(path),
        '--transport-mode', mode, '--build-dir', str(output)])
    if mode == 'hybrid':
        with pytest.raises(SystemExit) as error:
            build_node.main()
        assert error.value.code == 2
        assert 'hybrid designs require at least one resource unit (source ports)' in capsys.readouterr().err
        assert not commands and not output.exists()
    else:
        with pytest.raises(RuntimeError, match='legacy reached compiler'):
            build_node.main()
        assert len(commands) == 1


def test_local_memory_read_cap_has_separate_model_identity(cache, monkeypatch):
    repo, _, _ = cache
    monkeypatch.delenv('DAM_LOCAL_MEMORY_READ_TILES', raising=False)
    default = dam.model_identity(repo, 1, 2)
    monkeypatch.setenv('DAM_LOCAL_MEMORY_READ_TILES', '1')
    capped = dam.model_identity(repo, 1, 2)
    assert default != capped
    assert capped['local_memory_read_tiles_per_cycle'] == 1
    for bad in ('0', '-1', '65', 'not-a-number'):
        monkeypatch.setenv('DAM_LOCAL_MEMORY_READ_TILES', bad)
        with pytest.raises(ValueError):
            dam.model_identity(repo, 1, 2)


@pytest.fixture
def prebuilt_design(cache, monkeypatch):
    import shutil
    repo, _, _ = cache
    design, path = uneven_design(repo)
    models = {}
    monkeypatch.setenv('DAM_LOCAL_MEMORY_READ_TILES', '1')
    for key in design.node_classes():
        cached = dam.ensure_model(repo, 1, design_path=path, node_class=key,
                                  transport_mode='hybrid')
        directory = repo / 'prebuilt' / key
        shutil.copytree(cached, directory)
        (directory / 'cache.json').unlink()
        p = directory / 'model.json'
        metadata = json.loads(p.read_text())
        metadata.update(cache_memory=False, local_memory_read_tiles_per_cycle=1)
        p.write_text(json.dumps(metadata))
        models[key] = str(directory.relative_to(repo))
    manifest = repo / 'prebuilt.json'
    manifest.write_text(json.dumps({'design_fingerprint': design.fingerprint(), 'models': models}))
    return design, manifest


def test_prebuilt_design_accepts_all_validated_classes_without_cache(prebuilt_design):
    design, manifest = prebuilt_design
    models = dam.load_prebuilt_design_models(manifest, design, 1, 2, 1, 'ordinary', 'hybrid')
    assert set(models) == set(design.node_classes())
    assert all(not (p / 'cache.json').exists() for p in models.values())


@pytest.mark.parametrize('change', ['missing_class', 'wrong_design', 'wrong_grid',
                                   'cache_backend', 'wrong_read_rate', 'corrupt_binary',
                                   'missing_hash'])
def test_prebuilt_design_rejects_mismatched_or_corrupt_models(prebuilt_design, change):
    design, manifest = prebuilt_design
    selected = json.loads(manifest.read_text())
    key = next(iter(selected['models']))
    directory = manifest.parent / selected['models'][key]
    p = directory / 'model.json'
    metadata = json.loads(p.read_text())
    if change == 'missing_class': del selected['models'][key]
    elif change == 'wrong_design': selected['design_fingerprint'] = 'wrong'
    elif change == 'wrong_grid': metadata['grid_x'] += 1
    elif change == 'cache_backend': metadata['cache_memory'] = True
    elif change == 'wrong_read_rate': metadata['local_memory_read_tiles_per_cycle'] = 2
    elif change == 'corrupt_binary': (directory / 'node.so').write_text('corrupted')
    elif change == 'missing_hash': del metadata['artifact_sha256']['node.so']
    p.write_text(json.dumps(metadata))
    manifest.write_text(json.dumps(selected))
    with pytest.raises(ValueError):
        dam.load_prebuilt_design_models(manifest, design, 1, 2, 1, 'ordinary', 'hybrid')


@pytest.mark.parametrize('selection', ['config', 'environment'])
@pytest.mark.parametrize('tamper', [False, True])
def test_run_config_uses_prebuilt_models_and_rechecks_artifacts(prebuilt_design, monkeypatch, selection, tamper):
    design, manifest = prebuilt_design
    repo = manifest.parent
    config = {'grid_x': design.grid_x, 'grid_y': design.grid_y, 'grid_n': 1,
              'design': str(repo / 'uneven.json'), 'transport_mode': 'hybrid',
              'data_dir': str(repo), 'instructions': str(repo / 'instructions.hex'),
              'run_dir': str(repo / 'run-prebuilt')}
    if selection == 'config': config['prebuilt_models'] = manifest.name
    else: monkeypatch.setenv('DAM_PREBUILT_MODELS', str(manifest))
    path = repo / 'run-config.json'
    path.write_text(json.dumps(config))
    monkeypatch.setattr(dam, 'ensure_model', lambda *a, **kw: pytest.fail('prebuilt run rebuilt a model'))
    monkeypatch.setattr(dam, 'ensure_driver', lambda root: repo / 'driver')
    selected = json.loads(manifest.read_text())['models']

    def execute(command, cwd, log_path, timeout):
        runtime = json.loads(Path(command[-1]).read_text())
        assert len(runtime['nodes']) == design.grid_x * design.grid_y
        for node in runtime['nodes']:
            assert Path(node['model']).parent == repo / selected[node['class']]
        assert runtime['links'] == dam.design_links(design, 'hybrid')
        run = Path(runtime['run_dir'])
        for i in range(len(runtime['nodes'])): (run / f'chip_{i}.log').write_text('worker done\n')
        (run / 'report.json').write_text(json.dumps({'grid': [design.grid_x, design.grid_y],
            'grid_n': 1, 'observed_quiet_cycles': 20, 'global_done_cycle': 100,
            'simulated_cycles': 256, 'execution_cycles': 80}))
        (run / 'completion.log').write_text('CHIPLET_EXECUTION_CYCLES=80\nChiplet test complete\n')
        log_path.write_text('driver finished\n')
        if tamper: (Path(runtime['nodes'][0]['model']).parent / 'node.so').write_text('changed during run')
        return 0

    monkeypatch.setattr(dam, 'run_process', execute)
    ok, log = dam.run_config(path, elasticy_root=repo)
    assert ok is not tamper
    if tamper: assert 'artifacts changed during execution' in log.read_text()
