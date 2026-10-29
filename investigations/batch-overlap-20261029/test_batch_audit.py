import json,tempfile
from pathlib import Path
from audit_live_topk import audit
with tempfile.TemporaryDirectory() as tmp:
 out=Path(tmp);(out/'step').mkdir();(out/'hwsim/graph').mkdir(parents=True);run=out/'run';run.mkdir()
 m=dict(batch_size=2,live_topk=dict(k=4,width=128,mock_file=9),streams=[dict(node_id=10,dispatch='runtime expert index')])
 (out/'step/gpt_oss_layer_manifest.json').write_text(json.dumps(m));(out/'step/9.hex').write_text(f'{15:064x}\n{30:064x}\n')
 (out/'hwsim/graph/PackedConfigs.bsv').write_text('direction: tagged Read start: tagged IndexedPulse shape: vecFromListPad(Cons(2, Nil), 0), stride: file_path_id: 10,')
 def log(early=False,missing=False,extra=False):
  lines=[]
  for request,mask in enumerate((15,30)):
   start=10+request*100;done=start+5
   lines.append(f'[TOPK_TRACE CC:{start} event:start k:4 width:128 override:1]')
   if not (missing and request==1):lines.append(f'[TOPK_TRACE CC:{done} event:result mask:{mask:064x}]')
   lines += [f'[AR_TRACE CC:{done-1 if early and request==1 and i==0 else done+i} file_path_id:10 address:{i*32} bits:256]' for i in range(8)]
  if extra:lines.append('[AR_TRACE CC:200 file_path_id:10 address:0 bits:256]')
  (run/'chip_0.log').write_text('\n'.join(lines))
 log();assert audit(out,run)['passed']
 for kw in ('early','missing','extra'):
  log(**{kw:True})
  try:audit(out,run)
  except AssertionError:pass
  else:raise AssertionError(f'{kw} should fail')
print('BATCH_TOPK_AUDIT_TESTS_PASS')
