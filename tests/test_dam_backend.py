import json
from pathlib import Path
from types import SimpleNamespace
import sys
import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import dam_backend as dam
import run_flow as flow


def test_dam_stage_keeps_encoder_but_skips_monolithic_build(tmp_path, monkeypatch):
    repo = tmp_path / 'repo'
    (repo / 'hardware').mkdir(parents=True)
    (repo / 'hardware/instructions.hex').write_text('00000000\n')
    out = repo / 'out'
    graph = out / 'hwsim/graph'
    graph.mkdir(parents=True)
    (graph / 'PackedConfigs.bsv').touch()
    monkeypatch.setattr(flow, 'REPO_ROOT', repo)
    calls = []
    monkeypatch.setattr(flow, 'run', lambda cmd, **kw: calls.append(cmd) or 0)
    monkeypatch.setattr(dam, 'run', lambda *args, **kw: (True, out / 'hwsim/elasticy_bluesim.log'))
    assert flow.stage_elasticy(out, chiplets=flow.ChipletConfig(), backend='dam')[0]
    assert len(calls) == 1
    assert 'TOPMODULE=mkPackedConfigsSmoke' in calls[0]
    assert any('SIM_SCALAR_BITS=1' in arg for arg in calls[0])


def test_dam_dispatch_rejects_incompatible_modes_before_build(tmp_path, monkeypatch):
    monkeypatch.setattr(flow, 'run', lambda *a, **k: pytest.fail('must reject before invoking make'))
    assert not flow.stage_elasticy(tmp_path, backend='dam')[0]
    assert not flow.stage_elasticy(tmp_path, backend='dam', fpga=True,
                                  chiplets=flow.ChipletConfig())[0]


def test_parent_prepares_inputs_and_delegates_to_elasticy(tmp_path, monkeypatch):
    repo = tmp_path / 'repo'
    elasticy = repo / 'hardware'
    elasticy.mkdir(parents=True)
    (elasticy / 'instructions.hex').write_text('00000000\n')
    calls = []
    def run_config(path, **kwargs):
        config = json.loads(path.read_text())
        calls.append((config, kwargs))
        assert Path(config['instructions']).read_text() == '00000000\n'
        assert Path(config['data_dir'], 'chiplet_bandwidth.hex').exists()
        assert 'model' not in config  # Standalone backend owns model selection/caching.
        return True, kwargs['log_path']
    monkeypatch.setattr(dam, 'load_backend', lambda root: SimpleNamespace(run_config=run_config))
    # Boundary bandwidth is a chiplet-only setting, so this case is separate chiplets.
    chiplets = flow.ChipletConfig(grid_x=4, grid_y=8, credits=2, period=8, separate=True)
    assert dam.run(repo / 'out', chiplets, repo_root=repo, timeout_secs=90)[0]
    config, kwargs = calls[0]
    assert (config['grid_x'], config['grid_y'], config['credits'], config['period']) == (4, 8, 2, 8)
    assert config['chiplet'] is True
    assert kwargs['elasticy_root'] == elasticy
    assert kwargs['timeout_secs'] == 90
    assert kwargs['log_path'] == repo / 'out/compiler/elasticy_bluesim.log'


def test_backend_loads_from_elasticy_checkout():
    root = Path(__file__).resolve().parents[1] / 'hardware'
    backend = dam.load_backend(root)
    assert Path(backend.__file__) == root / 'sim/dam/backend.py'


def test_nondefault_scalar_width_reaches_encoder_and_runtime(tmp_path, monkeypatch):
    repo = tmp_path / 'repo'
    (repo / 'hardware').mkdir(parents=True)
    (repo / 'hardware/instructions.hex').write_text('00000000\n')
    out = repo / 'out'
    (out / 'hwsim/graph').mkdir(parents=True)
    (out / 'hwsim/graph/PackedConfigs.bsv').touch()
    monkeypatch.setattr(flow, 'REPO_ROOT', repo)
    calls = []
    delegated = []
    monkeypatch.setattr(flow, 'run', lambda cmd, **kw: calls.append(cmd) or 0)
    monkeypatch.setattr(dam, 'run', lambda *args, **kw: delegated.append(kw) or (True, None))
    assert flow.stage_elasticy(out, chiplets=flow.ChipletConfig(), backend='dam',
                              dam_scalar_bits=4, dam_opt_level=1, dam_link_mode='symbolic')[0]
    assert any('SIM_SCALAR_BITS=4' in arg for arg in calls[0])
    assert delegated[0]['scalar_bits'] == 4
    assert delegated[0]['opt_level'] == 1
    assert delegated[0]['link_mode'] == 'symbolic'


def test_scalar_variants_use_separate_encoder_build_directories(tmp_path, monkeypatch):
    repo = tmp_path / 'repo'
    (repo / 'hardware').mkdir(parents=True)
    (repo / 'hardware/instructions.hex').write_text('00000000\n')
    out = repo / 'out'
    (out / 'hwsim/graph').mkdir(parents=True)
    (out / 'hwsim/graph/PackedConfigs.bsv').touch()
    monkeypatch.setattr(flow, 'REPO_ROOT', repo)
    calls = []
    monkeypatch.setattr(flow, 'run', lambda cmd, **kw: calls.append(cmd) or 0)
    monkeypatch.setattr(dam, 'run', lambda *args, **kw: (True, None))
    for bits in (1, 4, 1):
        assert flow.stage_elasticy(out, chiplets=flow.ChipletConfig(), backend='dam', dam_scalar_bits=bits)[0]
    dirs = [next(arg for arg in cmd if arg.startswith('B_SIM_BUILD_DIR=')) for cmd in calls]
    assert dirs[0] == dirs[2] and dirs[0] != dirs[1]
