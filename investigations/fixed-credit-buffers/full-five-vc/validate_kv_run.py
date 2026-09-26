"""Require completion and KV protocol counts; report fixed-window performance."""
import argparse,json
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('run',type=Path);p.add_argument('--expected-tiles',type=int,default=15104);a=p.parse_args()
result=json.loads((a.run/'result.json').read_text());assert result['status']=='PASS',result['status']
readers=json.loads((a.run/'readers.json').read_text())['readers'];selected=[]
for fid in [104,120]:
 rs=[r for r in readers if r['file_path_id']==fid];assert len(rs)==1,(fid,len(rs))
 r=rs[0];assert r['counts']=={'issue':a.expected_tiles,'response':a.expected_tiles,'output':a.expected_tiles,'end':1},(fid,r['counts'])
 selected.append({'file_id':fid,'counts':r['counts'],'first_issue':r['issue']['first_cycle'],'last_output':r['output']['last_cycle']})
window=json.loads((a.run/'reader-busy-window.json').read_text())
report={'status':'PASS','execution_cycles':result['report']['execution_cycles'],'readers':selected,'busy_window':window,'target_met_in_window':all(r['rates']['issue']>.9 and r['rates']['output']>.9 for r in window['readers']),'scope':'Control/metadata/count validation with mocked tensor arithmetic; not full numerical attention equivalence.'}
(a.run/'kv-validation.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report))
