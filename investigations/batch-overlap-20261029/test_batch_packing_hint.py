import json
import tempfile
from pathlib import Path
from batch_packing_hint import select_recent_hint
with tempfile.TemporaryDirectory() as t:
    root=Path(t);out=root/'example/out/direct_v5_b16_overlap1';old=str(root/'validation/direct-b2-overlap-v1-repaired-packing.json')
    def seed(b):
        hw=out.parent/f'direct_v5_b{b}_overlap1/hwsim';hw.mkdir(parents=True)
        data={'native-link-audit.json':{'all_cross_chiplet_neighbors':True},'generated-address-audit.json':{'passed':True},'spatial-attention-routes.json':{'validation':dict.fromkeys(('ownership','query_forwarding','reduction_edges','reduction_buffer_locality','kv_reader_ownership'),True)},'packing-snapshot.json.repaired.json':{'version':1,'score':{'overflow':0},'groups':[]}}
        for n,d in data.items():(hw/n).write_text(json.dumps(d))
        return hw/'packing-snapshot.json.repaired.json'
    assert select_recent_hint(root,out,16,old)==old
    p4=seed(4);assert select_recent_hint(root,out,16,old)==str(p4)
    p8=seed(8);assert select_recent_hint(root,out,16,old)==str(p8)
    assert select_recent_hint(root,out.parent/'direct_v5_b8_overlap1',8,old)==str(p4)
    assert select_recent_hint(root,out,16,'custom.json')=='custom.json'
    assert select_recent_hint(root,out.parent/'other_b16_overlap1',16,old)==old
    assert select_recent_hint(root,out.parent/'direct_v5_b16_overlap0',16,old)==old
    (p8.parent/'native-link-audit.json').write_text('{"all_cross_chiplet_neighbors":false}')
    assert select_recent_hint(root,out,16,old)==str(p4)
    (p4.parent/'spatial-attention-routes.json').write_text('{"validation":{}}')
    assert select_recent_hint(root,out,16,old)==old
print('PASS: audited nearest-batch selection, fallback, and explicit hint preservation')
