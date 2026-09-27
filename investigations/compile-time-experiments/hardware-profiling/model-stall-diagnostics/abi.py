from pathlib import Path
import importlib.util,sys,json,hashlib
root=Path(sys.argv[1]);prod=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/new-models-main-integration');spec=importlib.util.spec_from_file_location('build_node',prod/'elasticy/sim/dam/build/build_node.py');m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m)
compiled=m.descriptor(root,root/'stackfix.dylib');model=json.loads((root/'model.json').read_text());assert all(compiled[k]==model[k] for k in compiled)
for name in model['artifact_sha256']:model['artifact_sha256'][name]=m.sha256(root/name)
(root/'model.json').write_text(json.dumps(model,indent=2));record=json.loads((root/'instrumentation.json').read_text());source=Path(record['production_cache']);before=json.loads((root/'production-manifest.json').read_text());assert all(hashlib.sha256((source/k).read_bytes()).hexdigest()==v for k,v in before.items());record.update(ABI_passed=True,production_hashes_still_identical=True);(root/'instrumentation.json').write_text(json.dumps(record,indent=2));print(json.dumps({'class':model['node_class'],'ABI_passed':True,'source_unchanged':True,'diagnostic':str(root)}))
