import importlib.util
from pathlib import Path
import pytest

ROOT = Path(__file__).resolve().parents[1]
HERE = ROOT / 'investigations/pmu-parallel256'

def parser():
    spec=importlib.util.spec_from_file_location('parallel256_parser', HERE/'verify_native.py')
    module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module);return module

def actual_log():
    return (HERE/'evidence/ordinary-native.log').read_text()

def test_accepted_actual_4096_native_records_are_reparsed():
    assert parser().classify(0, actual_log())['tiles'] == 4096

@pytest.mark.parametrize('code', [None, 1, -8, False])
def test_unknown_nonzero_and_boolean_exit_cannot_be_admitted(code):
    with pytest.raises(ValueError): parser().classify(code, actual_log())

def test_fatal_cannot_be_hidden_behind_success_marker():
    with pytest.raises(ValueError): parser().classify(0, actual_log()+'\nFatal: late failure\n')

def test_missing_actual_end_is_rejected():
    text='\n'.join(line for line in actual_log().splitlines() if 'OUT: STANDALONE END TOKEN' not in line)
    with pytest.raises(ValueError): parser().classify(0, text)

def test_corrupted_actual_origin_is_rejected():
    text=actual_log().replace('OUT[0]: idx=0 ', 'OUT[0]: idx=1 ', 1)
    assert text != actual_log()
    with pytest.raises(ValueError): parser().classify(0, text)
