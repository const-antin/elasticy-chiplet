import importlib.util,json,sys,time,hashlib
from pathlib import Path
variant=sys.argv[1];d=Path('/tmp/pmu-whole-node-profile')/variant;build=d/'build';path=d/'source/elasticy/sim/dam/build/build_node.py'
spec=importlib.util.spec_from_file_location('frozen_build_node',path);module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)
artifacts=[build/'node',build/'node.so',build/'stackfix.dylib']
assert all(p.is_file() for p in artifacts), 'Missing compiled artifact; recovery never compiles'
start=time.time();compiled=module.descriptor(build,artifacts[2]);inputs=json.loads((build/'build_inputs.json').read_text())
assert (compiled['transport_mode'],compiled['grid_x'],compiled['grid_y'])==(inputs['transport_mode'],inputs['grid_x'],inputs['grid_y'])
sys.path.insert(0,str(d/'source/designs'));import design
selected=design.Design.load(d/'source/designs/monolithic-n4-4x4.json').node_classes()[inputs['node_class']][0]
assert (compiled['width'],compiled['height'])==(selected.width,selected.height)
model={**inputs,**compiled,'config_bits':inputs['config_bits'],'artifact_sha256':{p.name:module.sha256(p) for p in artifacts}}
(build/'model.json').write_text(json.dumps(model,indent=2)+'\n')
record={'abi_probe_passed':True,'recovery_seconds':time.time()-start,'no_rebuild':True,'original_result_preserved':True,'failure_classification':'Sandbox denied Unix socket bind after successful BSV and native link','peak_rss_status':'Unavailable: original /usr/bin/time sysctl denied; no fabricated replacement','descriptor':compiled}
(d/'abi-recovery.json').write_text(json.dumps(record,indent=2));print(json.dumps(record))
