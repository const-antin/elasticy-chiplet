import argparse
import json
import sys
from pathlib import Path

import pytest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import run_flow as flow


def parse(argv):
    parser = argparse.ArgumentParser()
    parser.add_argument('--fpga', action='store_true')
    parser.add_argument('--fabric', type=Path)
    flow.add_chiplet_arguments(parser)
    return flow.resolve_chiplets(parser.parse_args(argv), parser)


def test_options_select_consistent_compiler_and_hardware_topology():
    # Boundary bandwidth only exists between separate chiplets.
    config = parse(['--separate-chiplets', '--chiplet-grid-x', '4', '--chiplet-grid-y', '2',
                    '--chiplet-grid-n', '3', '--chiplet-traffic-cost', '7.5',
                    '--chiplet-credits', '2', '--chiplet-period', '8'])
    assert config.environment() == {
        'HWSIM_CHIPLET_MODE': '1', 'HWSIM_CHIPLET_GRID_X': '4',
        'HWSIM_CHIPLET_GRID_Y': '2', 'HWSIM_CHIPLET_GRID_N': '3',
        'HWSIM_INTERCHIP_TRAFFIC_COST': '7.5'}
    assert config.build_args() == ['BSC_DEFS=-D CHIPLET_SYSTEM -D CHIPLET_GRID_X=4 '
                                   '-D CHIPLET_GRID_Y=2 -D CHIPLET_GRID_N=3']
    assert config.bandwidth_hex().splitlines() == ['00000002', '00000008', '00000000'] * 64


def test_defaults_and_bypass():
    assert parse([]) is None
    assert parse(['--chiplets']) == flow.ChipletConfig()
    assert parse(['--chiplet-bypass']).bandwidth_hex().splitlines() == ['00000001'] * 96


def test_one_chip_is_the_default_and_places_on_a_design():
    config = parse(['--chiplets', '--chiplet-grid-x', '4', '--chiplet-grid-y', '4'])
    assert not config.separate
    environment = config.environment()
    assert 'HWSIM_CHIPLET_MODE' not in environment
    assert environment['HWSIM_INTERCHIP_TRAFFIC_COST'] == '0'
    design, path = config.resolved_design()
    assert Path(environment['HWSIM_DESIGN']) == path
    assert design.mode == 'non-chiplet'
    # The 4x4 mesh of n=1 nodes is the monolithic fabric, not a replicated tile.
    assert (design.width, design.height) == (9, 10)
    assert design.counts()['IO'] == 12
    # No package boundary to throttle (the table scales with the 4x4 mesh).
    assert config.bandwidth_hex().splitlines() == ['00000001'] * 384


def test_one_chip_rejects_boundary_bandwidth_settings():
    with pytest.raises(SystemExit):
        parse(['--chiplet-credits', '2', '--chiplet-period', '8'])


@pytest.mark.parametrize('flags', [
    ['--chiplet-grid-n', '0'], ['--chiplet-grid-x', '-1'],
    ['--chiplet-traffic-cost', 'nan'], ['--chiplet-traffic-cost', '-1'],
    ['--chiplet-period', '0'], ['--chiplet-credits', '-1'],
    ['--chiplets', '--fpga'], ['--chiplets', '--fabric', 'fabric.json'],
])
def test_invalid_options_fail_early(flags):
    with pytest.raises(SystemExit):
        parse(flags)


def test_pnr_and_dfsim_receive_options(tmp_path, monkeypatch):
    sd = flow.step_dir(tmp_path)
    sd.mkdir(parents=True)
    (sd / 'config.json').write_text(json.dumps({'stem': 'test'}))
    (sd / 'test.pb').touch()
    calls = []
    def run(cmd, **kwargs):
        calls.append((cmd, kwargs))
        return 1  # Stop before optional visualization subprocesses.
    monkeypatch.setattr(flow, 'run', run)
    config = flow.ChipletConfig(grid_n=3)
    flow.stage_pnr(tmp_path, False, chiplets=config)
    flow.stage_dfsim(tmp_path, chiplets=config)
    assert len(calls) == 2
    for _, kwargs in calls:
        assert config.environment().items() <= kwargs['env'].items()


def test_chiplet_elasticy_uses_fresh_instructions_and_production_top(tmp_path, monkeypatch):
    root = tmp_path / 'repo'
    elasticy = root / 'hardware'
    elasticy.mkdir(parents=True)
    out = root / 'example/out/test'
    graph = flow.compiler_dir(out) / 'graph'
    graph.mkdir(parents=True)
    (graph / 'PackedConfigs.bsv').touch()
    monkeypatch.setattr(flow, 'REPO_ROOT', root)
    calls = []
    def run(cmd, **kwargs):
        calls.append(cmd)
        if 'capture_file' in kwargs:
            assert (kwargs['cwd'] / 'instructions.hex').read_text() == 'fresh instructions\n'
            assert (kwargs['cwd'] / 'chiplet_bandwidth.hex').read_text() == flow.ChipletConfig(grid_n=3).bandwidth_hex()
            kwargs['capture_file'].write_text('CHIPLET_EXECUTION_CYCLES=42\nChiplet test complete\n')
        return 0
    monkeypatch.setattr(flow, 'run', run)
    def encode(packed, output, defs, env):
        assert packed == graph / 'PackedConfigs.bsv'
        assert env['ELASTICY_DESIGN']
        calls.append(defs)
        (elasticy / 'instructions.hex').write_text('fresh instructions\n')
        return 0
    monkeypatch.setattr(flow, 'encode_instructions', encode)
    assert flow.stage_elasticy(out, chiplets=flow.ChipletConfig(grid_n=3))[0]
    assert 'TOPFILE=src/System/ChipletSystem.bsv' in calls[1]
    assert 'TOPMODULE=mkChipletSystemTest' in calls[1]
    assert flow.ChipletConfig(grid_n=3).build_args()[0] in calls[0]
    assert flow.ChipletConfig(grid_n=3).build_args()[0] in calls[1]
    assert calls[2][0].endswith('/chiplets_2x2_n3_pmu/mkChipletSystemTest_b_sim')
