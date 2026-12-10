import gzip
import importlib.util
import json
from pathlib import Path
import sys
import types
import pytest

ROOT=Path(__file__).resolve().parents[1]
ASSETS=ROOT/'scripts/fixtures/cache_passthrough_ring'

def module(name):
    spec=importlib.util.spec_from_file_location('portable_'+name,ASSETS/(name+'.py'))
    value=importlib.util.module_from_spec(spec);spec.loader.exec_module(value);return value

def test_all_seven_actual_native_logs_reclassify():
    run=module('run_native');checks=module('ring_checks')
    receipt=json.loads((ASSETS/'evidence/native-seven.json').read_text())
    rows=[];original=None
    for row in receipt['cases']:
        text=gzip.decompress((ASSETS/'evidence'/row['log']).read_bytes()).decode()
        assert run.hashlib.sha256(text.encode()).hexdigest()==row['uncompressed_sha256']
        attempt=json.loads((ASSETS/'evidence'/row['attempt_receipt']).read_text())
        assert attempt['observed_return_code']==row['observed_return_code']==0
        assert attempt['return_code_known'] is True and attempt['log_sha256']==row['uncompressed_sha256']
        assert attempt['source_after']=='PASS'
        if original is None:original=text
        run.verify_warnings(text,original)
        rows.append(dict(kind=row['kind'],mode=row['mode'],**checks.check_log(text,row['kind'],row['mode'],row['observed_return_code'])))
    checks.check_inventory(rows)
    assert [row['status'] for row in rows].count('GREEN_PAYLOAD_END_DRAIN_PASS')==4

@pytest.mark.parametrize('fault',['exit','payload','counter','extra_warning'])
def test_native_success_rejects_corrupt_exit_payload_and_backing(fault):
    run=module('run_native');checks=module('ring_checks')
    original=gzip.decompress((ASSETS/'evidence/original-hints-on-0.log.gz').read_bytes()).decode()
    text=gzip.decompress((ASSETS/'evidence/current-hints-on-0.log.gz').read_bytes()).decode();code=0
    if fault=='exit':code=9
    if fault=='payload':text=text.replace('CACHE_PASSTHROUGH_RING_PASS','RING_TIMEOUT')
    if fault=='counter':text=text.replace('"read_hits":131586','"read_hits":131585')
    if fault=='extra_warning':text+='\nWarning: changed cache state\n'
    with pytest.raises(ValueError):
        run.verify_warnings(text,original);checks.check_log(text,'current-hints-on',0,code)

def test_archive_exact330_source_files(tmp_path):
    m=module('run_native');files=m.extract_source(ASSETS,tmp_path/'source')
    assert len(files)==330
    assert m.sha(tmp_path/'source/src/SMU/CachePMU.bsv')==m.sha(ASSETS/'CachePMU.original.bsv')
    next(iter(files))
    (tmp_path/'source/src/SMU/CachePMU.bsv').write_text('changed')
    with pytest.raises(ValueError):m.verify(files)

def test_tool_selection_preserves_cpp_symlink_and_bsc_path(tmp_path,monkeypatch):
    m=module('run_native');bin=tmp_path/'bin';bin.mkdir()
    (bin/'clang').write_text('compiler');(bin/'clang').chmod(0o755);(bin/'clang++').symlink_to('clang')
    (bin/'bsc').write_text('BSC');(bin/'bsc').chmod(0o755)
    monkeypatch.setenv('PATH',str(bin))
    cxx=m.select_tool('clang++');bsc=m.select_tool('bsc')
    assert cxx==bin/'clang++' and m.environment({'PATH':'old','CACHE_L1_TILES':'bad','DAM_X':'bad'},bsc,cxx)['PATH']==str(bin)+':old'
    assert 'CACHE_L1_TILES' not in m.environment({'CACHE_L1_TILES':'bad'},bsc,cxx)

def test_spawned_child_remains_owned_after_admission_bookkeeping_error(tmp_path,monkeypatch):
    m=module('run_native');events=[]
    class Child:
        pid=73
        def wait(self,timeout):events.append('wait');return 3
    class Admission:
        def launch(self,spawn,owner):spawn();raise OSError('postspawn bookkeeping')
    monkeypatch.setattr(m.subprocess,'Popen',lambda *a,**kw:Child())
    with pytest.raises(OSError,match='postspawn'):
        m.invoke(['test'],tmp_path,{},tmp_path/'run.log',{},Admission())
    receipt=json.loads((tmp_path/'run.attempt.json').read_text())
    assert events==['wait'] and receipt['observed_return_code']==3 and receipt['pid']==73

def test_queued_source_mutation_rejects_without_child(tmp_path,monkeypatch):
    m=module('run_native');source=tmp_path/'source';source.write_text('original');spawned=[]
    class Admission:
        def launch(self,spawn,owner):source.write_text('changed');return spawn()
    monkeypatch.setattr(m.subprocess,'Popen',lambda *a,**kw:spawned.append(True))
    with pytest.raises(ValueError,match='changed'):
        m.invoke(['test'],tmp_path,{},tmp_path/'run.log',{str(source):m.sha(source)},Admission())
    assert not spawned

def test_port_retires_after_payload_copy_preserves_crreg_order():
    text=(ROOT/'hardware/src/SMU/CachePMU.bsv').read_text()
    response=text.split('rule read_response',1)[1].split('endrule',1)[0]
    assert response.index('data_out_q.enq')<response.index('rg_pt_retired[0] <=')
    assert 'rg_pt_retired[1]' in text.split('rule store_tile',1)[1].split('endrule',1)[0]
    assert text.count('rg_pt_retired[1]')==1

@pytest.mark.parametrize('name',['CachePMU.fixed-tested.bsv','CachePassthroughRingHarness.bsv'])
def test_mutated_historical_asset_rejects_before_tool_or_native_launch(tmp_path,monkeypatch,name):
    import shutil
    m=module('run_native');assets=tmp_path/'assets';shutil.copytree(ASSETS,assets)
    (assets/name).write_text('changed candidate or harness')
    monkeypatch.setattr(m,'HERE',assets);commands=[]
    def unexpected(*args,**kwargs):commands.append(args);raise RuntimeError('native launch reached')
    monkeypatch.setattr(m.subprocess,'run',unexpected);monkeypatch.setattr(m.subprocess,'Popen',unexpected)
    bsc=tmp_path/'bsc';cxx=tmp_path/'clang++';bsc.write_text('fake');cxx.write_text('fake')
    with pytest.raises(ValueError,match='asset'):
        m.run(tmp_path/'out',bsc,cxx)
    assert not commands
