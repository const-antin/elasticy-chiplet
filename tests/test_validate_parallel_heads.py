"""Compiler-emitted parallel geometry must match the physical PMU head tables."""
import importlib.util
from pathlib import Path
import re
import pytest

ROOT = Path(__file__).resolve().parents[1]

def validator():
    spec=importlib.util.spec_from_file_location('parallel_validator',ROOT/'elasticy/res/validate_program.py')
    value=importlib.util.module_from_spec(spec);spec.loader.exec_module(value);return value

def errors(n=4,m=1,rows=256,cols=4,mode='Linear_To_Blocked',storage=4096):
    v=validator()
    emitted=f'''tagged Tag_Bufferize BufferizeConfig {{ rank:1, storage_limit:{storage},
        repeat_cfg: RepeatConfig {{ count:0, rank:1, promotes:False }},
        parallel: tagged Valid ParallelConfig {{ n:{n}, m:{m}, rows_per_mgroup:{rows},
        cols_per_chunk:{cols}, mode:{mode} }} }}'''
    buffers=v.parse_bufferize_configs(emitted)
    assert len(buffers)==1 and buffers[0]['parallel_rows_per_mgroup']==rows
    return v.check_parallel_configs([{'line':1,'name':'real_parallel_geometry','bufferize_configs':buffers}])

def test_actual_256_row_four_chunk_geometry_is_accepted():
    assert errors()==[]

def test_blocked_to_linear_256_heads_is_accepted():
    assert errors(n=256,rows=4,cols=1,mode='Blocked_To_Linear')==[]

@pytest.mark.parametrize('kwargs',[
    {'m':2}, {'rows':257}, {'n':256,'m':2,'rows':1,'mode':'Blocked_To_Linear'},
    {'n':257,'rows':1,'mode':'Blocked_To_Linear'}, {'rows':0}, {'m':0},
    {'storage':255},
])
def test_overcapacity_invalid_and_undersized_storage_remain_rejected(kwargs):
    assert errors(**kwargs)

def test_matrix_capacity_diagnostic_tracks_physical_256_entry_table():
    failures=errors(m=2)
    assert any('512' in error and '256-entry layout table' in error for error in failures)

def test_validator_head_capacity_matches_hardware_parameter():
    text=(ROOT/'elasticy/src/Parameters.bsv').read_text()
    physical=int(re.search(r'typedef\s+(\d+)\s+MAX_PARALLEL_HEADS;',text).group(1))
    assert validator().MAX_PARALLEL_HEADS==physical==256
