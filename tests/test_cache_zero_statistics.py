from pathlib import Path
import re
ROOT = Path(__file__).resolve().parents[1]

def test_every_statistics_division_uses_nonzero_divisor():
    for name, helper in [("L1Cache", "cacheStatsDenominator"), ("L2Cache", "l2StatsDenominator"), ("OffChipMemory", "offChipStatsDenominator")]:
        text = (ROOT / "hardware/src/Cache" / (name + ".bsv")).read_text()
        assert "(* noinline *)\nfunction UInt#(32) " + helper in text
        assert "return count == 0 ? 1 : count;" in text
        for block in re.findall(r"method Action displayStats\b.*?endmethod", text[text.index("module mk"):], re.S):
            for divisor in re.findall(r" / ([A-Za-z_][A-Za-z_0-9]*)", block):
                assert divisor == helper, (name, divisor)

import importlib.util
import pytest
SPEC = importlib.util.spec_from_file_location('stats_runner', ROOT / 'scripts/run_cache_zero_statistics.py')
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)

@pytest.mark.parametrize('code,text', [(None,'CACHE_ZERO_STATISTICS_PASS'),(-8,''),(0,''),(0,'CACHE_ZERO_STATISTICS_PASS\nFATAL'),(0,'CACHE_ZERO_STATISTICS_PASS\nCACHE_ZERO_STATISTICS_PASS')])
def test_native_result_requires_observed_exit_and_exact_marker(code,text):
    with pytest.raises(ValueError):
        RUNNER.classify(code,text)

def test_native_success():
    RUNNER.classify(0,'CACHE_ZERO_STATISTICS_PASS\n')

def test_tool_preserves_cxx_driver_symlink(tmp_path,monkeypatch):
    binary=tmp_path/'clang';binary.write_text('#!/bin/sh\n');binary.chmod(0o755)
    driver=tmp_path/'clang++';driver.symlink_to(binary)
    monkeypatch.setenv('PATH',str(tmp_path))
    assert RUNNER.executable('clang++') == driver

@pytest.mark.parametrize('message',['Fatal: worker failed','ERROR bad statistics'])
def test_mixed_case_native_failure_rejected(message):
    with pytest.raises(ValueError):
        RUNNER.classify(0,'CACHE_ZERO_STATISTICS_PASS\n'+message+'\n')

def test_compiler_environment_is_pinned(tmp_path,monkeypatch):
    library=tmp_path/'lib';(library/'Libraries').mkdir(parents=True)
    for name in ['BLUESPECDIR','BLUETCLLIBPATH','LD_PRELOAD','DYLD_INSERT_LIBRARIES','DAM_CACHE_HINTS','BSC_CXX_WRAPPER']:
        monkeypatch.setenv(name,'foreign')
    env=RUNNER.tool_environment(tmp_path/'bin/bsc',tmp_path/'clang++',tmp_path/'clang',library)
    assert env['CXX']==str(tmp_path/'clang++')
    assert env['CC']==str(tmp_path/'clang')
    assert env['BLUESPECDIR']==str(library)
    assert env['BLUETCLLIBPATH']==str(library/'tcllib')
    assert not any(key in env for key in ['LD_PRELOAD','DYLD_INSERT_LIBRARIES','DAM_CACHE_HINTS','BSC_CXX_WRAPPER'])
