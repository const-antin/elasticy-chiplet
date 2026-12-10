import importlib.util
import json
import math
import subprocess
import sys
from pathlib import Path

import pytest


def load_runner():
    path = Path(__file__).parents[1] / "scripts" / 'sweep_chiplet_bandwidth.py'
    spec = importlib.util.spec_from_file_location('chiplet_sweep', path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_completed_cycle_count_requires_clean_terminal_marker():
    runner = load_runner()
    good = 'CHIPLET_EXECUTION_CYCLES=123\nChiplet test complete\n'
    assert runner.completed_cycles(good, 0) == 123
    for bad in (good.replace('Chiplet test complete', ''),
                good + 'ERROR: bad token\n', good + 'FAIL: invalid budget\n',
                good + 'SCHEDULER_STREAM_ID_OUT_OF_RANGE\n',
                good + 'CHIPLET_EXECUTION_CYCLES=999\n'):
        with pytest.raises(ValueError):
            runner.completed_cycles(bad, 0)
    with pytest.raises(ValueError):
        runner.completed_cycles(good, 1)


def test_output_validation_checks_count_and_payload(tmp_path):
    runner = load_runner()
    output = tmp_path / 'output.hex'
    output.write_text('01\n02\n')
    baseline = runner.output_fingerprints({output: 2})
    assert baseline[str(output)]['lines'] == 2
    with pytest.raises(ValueError):
        runner.output_fingerprints({output: 3})
    output.write_text('01\n03\n')
    assert runner.output_fingerprints({output: 2}) != baseline
    output.write_text('xx\n02\n')
    with pytest.raises(ValueError):
        runner.output_fingerprints({output: 2})


def test_frozen_artifacts_detect_mutation(tmp_path):
    runner = load_runner()
    artifact = tmp_path / 'instructions.hex'
    artifact.write_text('001\n')
    snapshot = runner.artifact_hashes([artifact])
    runner.verify_artifacts(snapshot)
    artifact.write_text('002\n')
    with pytest.raises(ValueError, match='changed'):
        runner.verify_artifacts(snapshot)


def test_instruction_source_rejects_stale_workload(tmp_path):
    runner = load_runner()
    source = tmp_path / 'encoded.hex'
    source.write_text('new program\n')
    installed = tmp_path / 'instructions.hex'
    installed.write_text('old program\n')
    with pytest.raises(ValueError, match='differs from the encoder output'):
        runner.verify_instruction_source(tmp_path, source)
    installed.write_bytes(source.read_bytes())
    runner.verify_instruction_source(tmp_path, source)


def test_plot_breaks_series_and_annotates_failed_sample(tmp_path, monkeypatch):
    runner = load_runner()
    rows = [
        {'credits': 1, 'period': 1, 'bypass': True, 'status': 'pass',
         'normalized_cycles': 1.0},
        {'credits': 1, 'period': 2, 'bypass': False, 'status': 'pass',
         'normalized_cycles': 1.02},
        {'credits': 1, 'period': 4, 'bypass': False, 'status': 'timeout',
         'normalized_cycles': ''},
        {'credits': 1, 'period': 8, 'bypass': False, 'status': 'pass',
         'normalized_cycles': 1.10},
    ]
    import matplotlib.pyplot as plt
    real_close = plt.close
    monkeypatch.setattr(plt, 'close', lambda figure: None)

    runner.plot_results(rows, tmp_path / 'plot.png')

    figure = plt.gcf()
    axis = figure.axes[0]
    rates = list(axis.lines[0].get_xdata())
    measurements = list(axis.lines[0].get_ydata())
    assert rates == [0.125, 0.25, 0.5]
    assert measurements[0] == pytest.approx(1.10)
    assert math.isnan(measurements[1])
    assert measurements[2] == pytest.approx(1.02)
    assert [(text.get_text(), text.xy[0], text.xycoords) for text in axis.texts] == [
        ('timeout', 0.25, ('data', 'axes fraction')),
    ]
    reference_lines = {line.get_label(): list(line.get_ydata()) for line in axis.lines[1:]}
    assert reference_lines == {
        '20% degradation': [1.2, 1.2],
        'Unthrottled baseline': [1, 1],
    }
    real_close(figure)


def test_cli_runs_frozen_executable_and_archives_fresh_output(tmp_path):
    # Real subprocess fixture tests orchestration, not the hardware datapath.
    exe = tmp_path / 'fixture_sim'
    exe.write_text(f'#!{sys.executable}\n'
        'from pathlib import Path\n'
        'Path("output.hex").write_text("01\\n02\\n")\n'
        'print("CHIPLET_EXECUTION_CYCLES=17")\n'
        'print("Chiplet test complete")\n')
    exe.chmod(0o755)
    instructions = tmp_path / 'instructions.hex'
    instructions.write_text('0\n')
    placement = tmp_path / 'placement.json'
    placement.write_text('{}')
    (tmp_path / 'output.hex').write_text('stale output preserved\n')
    results = tmp_path / 'results'
    script = Path(__file__).parents[1] / "scripts" / 'sweep_chiplet_bandwidth.py'
    proc = subprocess.run([sys.executable, str(script), '--executable', str(exe),
        '--run-dir', str(tmp_path), '--results', str(results), '--artifact', str(placement),
        '--output', 'output.hex:2', '--rates', ''], capture_output=True, text=True)
    assert proc.returncode == 0, proc.stdout + proc.stderr
    assert 'pass' in (results / 'sweep.csv').read_text()
    assert (results / '00/output_0_output.hex').read_text() == '01\n02\n'
    assert (results / 'previous_outputs/0_output.hex').read_text() == 'stale output preserved\n'
    manifest = json.loads((results / 'manifest.json').read_text())
    assert str(instructions.resolve()) in manifest['artifacts']
