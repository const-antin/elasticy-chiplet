from pathlib import Path
import hashlib
import importlib.util
import json
import subprocess
import pytest
ROOT = Path(__file__).resolve().parents[1]
ASSET = ROOT/'investigations/cache-l2-grant-v7-review'
SPEC = importlib.util.spec_from_file_location('grant_repro',ASSET/'test_l2_credit_protocol.py')
RUNNER = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(RUNNER)

def test_foreign_v6_or_main_source_is_rejected(tmp_path):
    with pytest.raises(ValueError,match='exact corrected v7'):
        RUNNER.verify_v7_sources(tmp_path)

def test_versioned_patch_recreates_all_three_executed_sources(tmp_path):
    data=json.loads((ASSET/'evidence.json').read_text())
    for name,identities in data['source_overlay'].items():
        rel='hardware/sim/dam/node/'+name
        original=(ASSET/'original-v7'/name).read_bytes()
        assert hashlib.sha256(original).hexdigest()==identities['before']
        target=tmp_path/rel;target.parent.mkdir(parents=True,exist_ok=True);target.write_bytes(original)
    subprocess.run(['git','apply','--unsafe-paths',str(ASSET/'v7-grant-decode.patch')],cwd=tmp_path,check=True)
    for name,identities in data['source_overlay'].items():
        assert hashlib.sha256((tmp_path/'hardware/sim/dam/node'/name).read_bytes()).hexdigest()==identities['after']

def test_native_six_masks_are_exact_not_grant_counts():
    data=json.loads((ASSET/'bridge-green-result.json').read_text())
    assert data['status']=='PASS' and len(data['checks'])==6
    for row in data['checks']:
        assert (row['reads'],row['writes'])==(row['actual_reads'],row['actual_writes'])


def test_mutated_review_harness_rejected_before_native(tmp_path,monkeypatch):
    import shutil
    copied=tmp_path/'asset';shutil.copytree(ASSET,copied)
    (copied/'CacheGrantProtocolHarness.bsv').write_text('foreign')
    monkeypatch.setattr(RUNNER,'__file__',str(copied/'test_l2_credit_protocol.py'))
    with pytest.raises(ValueError,match='Review asset changed'):
        RUNNER.verify_assets()

def test_asset_manifest_contains_only_portable_source_inputs():
    data=json.loads((ASSET/'asset-manifest.json').read_text())
    assert all('__pycache__' not in name and not name.endswith(('.pyc','.o','.so')) for name in data['files'])
    RUNNER.verify_assets()
