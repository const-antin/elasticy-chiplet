from pathlib import Path
import importlib.util,json,os,sys
D=Path(__file__).resolve().parent;S=Path('/tmp/llama-r7-scaling-20261129/whole-tile-series-20261202');spec=importlib.util.spec_from_file_location('pipeline',S/'pipeline.py');p=importlib.util.module_from_spec(spec);spec.loader.exec_module(p)
n=int(sys.argv[1]);oc=p.O/str(n);run=Path((oc/'operators/latest-run.txt').read_text().strip());cfg=p.read(run/'runtime.json');assert cfg['threads']==64 and cfg['read_chiplets']==n
assert p.read(oc/'nested-inversion-audit.json')['status']=='passed'
entries={str(f.relative_to(oc)):f for f in (oc/'step').rglob('*') if f.is_file()}
for name in ['graph.json','OperatorConfigs.bsv']:entries['operators/'+name]=oc/'operators'/name
entries['export/graph_parsed.dot']=oc/'export/graph_parsed.dot';entries['input/runtime.json']=run/'runtime.json';entries['nested-inversion-audit.json']=oc/'nested-inversion-audit.json'
for f in (run/'data').rglob('*'):
 if f.is_file():entries['input/data/'+str(f.relative_to(run/'data'))]=f
assert p.sha(oc/'step/llama_parallel.pb')==p.read(S/'expected-graphs.json')[str(n)]
dest=p.RP+'/'+p.O.name+'/cases/'+str(n)
p.remote(f'''from pathlib import Path
import os,json
r=Path({dest!r});old=r.with_name(r.name+'-before-nested-inversion-20261203')
assert not old.exists()
if (r/'launch.json').exists():
 pid=json.loads((r/'launch.json').read_text())['pid']
 assert not Path('/proc/'+str(pid)).exists(), ('prior worker still exists',pid)
r.rename(old) if r.exists() else None
''')
p.deliver(entries,dest,oc/'input-delivery.tar.gz','input-ready.json')
p.save(oc/'prepared.json',dict(status='delivered',graph_sha256=p.sha(oc/'step/llama_parallel.pb'),nested_inversion_audit='passed'))
p.save(D/f'nested-export-{n}.json',dict(stage='delivered',n=n,run=str(run)))
print('delivered',n,flush=True)
