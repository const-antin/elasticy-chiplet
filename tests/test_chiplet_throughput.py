import importlib.util
from pathlib import Path

import pytest


def load_analyzer():
    spec = importlib.util.spec_from_file_location('throughput',
        Path(__file__).parents[1] / "scripts" / 'check_chiplet_throughput.py')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def printer_log(spacing=1):
    return '\n'.join(f'[CC: {100 + i * spacing}] Printer received message: '
        f'ChannelMessage {{ body: tagged Tag_Data {{ tagged Tag_Tile {i:0256x}, 0, 0 }} }}'
        for i in range(64)) + '\n[CC: 999] Printer received end token\nChiplet test complete\n'


def test_one_per_cycle_and_bubbles_are_distinguished():
    analyzer = load_analyzer()
    report = analyzer.analyze(printer_log(), expected_count=64, trim=8)
    assert report['transfers_per_cycle'] == 1
    assert report['one_per_cycle']
    slow = analyzer.analyze(printer_log(2), expected_count=64, trim=8)
    assert slow['transfers_per_cycle'] == .5
    assert not slow['one_per_cycle']


def test_missing_duplicate_and_wrong_data_are_not_throughput_passes():
    analyzer = load_analyzer()
    for log in (printer_log().replace('Chiplet test complete', ''),
                printer_log().replace(f'{10:0256x}', f'{11:0256x}'),
                printer_log().replace('Printer received message:', 'dropped:', 1)):
        with pytest.raises(ValueError):
            analyzer.analyze(log, expected_count=64, trim=8)


@pytest.mark.parametrize('bad_log', [
    pytest.param(lambda lines: [lines[64], *lines[:64], lines[65]],
                 id='end-before-data'),
    pytest.param(lambda lines: [*lines[:32], lines[64], *lines[32:64], lines[65]],
                 id='end-amid-data'),
    pytest.param(lambda lines: [lines[65], *lines[:65]],
                 id='completion-before-traffic'),
    pytest.param(lambda lines: [*lines[:64], lines[65], lines[64]],
                 id='completion-before-end'),
    pytest.param(lambda lines: [*lines, lines[65]],
                 id='duplicate-completion'),
])
def test_terminal_events_must_be_unique_and_follow_all_data(bad_log):
    analyzer = load_analyzer()
    lines = printer_log().splitlines()
    with pytest.raises(ValueError):
        analyzer.analyze('\n'.join(bad_log(lines)) + '\n', expected_count=64, trim=8)
