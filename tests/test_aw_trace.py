from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
import analyze_cross_sim_io as analysis


def test_separate_end_event_does_not_count_as_another_tile(tmp_path):
    log = tmp_path / 'hardware.log'
    log.write_text('[AW_TRACE CC:100 file_path_id:23 tensor_shape:1,1 st:4 end:0]\n'
                   '[AW_END CC:101 file_path_id:23 tensor_shape:1,1 st:0 end:1]\n')
    sinks = {}
    analysis.load_elasticy_log(log, sinks)
    sink = sinks[23]
    sink.dfsim_events = [analysis.TokenEvent(cycle=10, st=4, end=False, kind='Tile'),
                         analysis.TokenEvent(cycle=11, st=0, end=True, kind='End')]
    assert analysis.check_tile_counts(sink).passed
    assert analysis.check_token_counts(sink).passed
    assert analysis.check_elasticy_stop_sequence(sink).passed


def test_legacy_last_tile_end_flag_remains_a_tile(tmp_path):
    log = tmp_path / 'hardware.log'
    log.write_text('[AW_TRACE CC:100 file_path_id:23 tensor_shape:1,1 st:4 end:1]\n')
    sinks = {}
    analysis.load_elasticy_log(log, sinks)
    assert sinks[23].elasticy_events[0].kind == 'Tile'
    assert sinks[23].elasticy_events[0].end
