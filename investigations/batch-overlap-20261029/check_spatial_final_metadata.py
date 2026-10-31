"""Regression on saved real placements: final IDs and complete query sinks."""
from pathlib import Path
import json,sys,tempfile
root=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(root/'scripts'))
from spatial_attention_routes import extract
for case in ('demand_b8_overlap0','direct_v5_b2_overlap1'):
    out=root/'example/out'/case
    manifest=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())
    schedule=manifest.get('flashdecode',manifest.get('attention',manifest))
    streams=manifest.get('streams',manifest.get('readers'))
    result=extract(schedule,out/'hwsim',streams)
    assert len(result['query_trees'])==8
    assert len(result['reduction_routes'])==56
    with tempfile.TemporaryDirectory(dir=root/'validation') as tmp:
        dest=Path(tmp)
        for path in (out/'hwsim').iterdir():
            if path.name!='packing-final-details.json':(dest/path.name).symlink_to(path)
        packing=json.loads((out/'hwsim/packing-final-details.json').read_text())
        missing=result['query_trees'][0]['receivers'][0]['id']
        for group in packing:group['nodes']=[n for n in group['nodes'] if n['id']!=missing]
        (dest/'packing-final-details.json').write_text(json.dumps(packing))
        try:extract(schedule,dest,streams)
        except AssertionError as e:
            assert str(e) in ('missing query buffer receiver','incomplete query forwarding'),str(e)
        else:raise AssertionError('missing query receiver was not detected')
    print(case,'PASS; missing receiver rejected')
