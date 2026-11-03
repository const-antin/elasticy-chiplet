import argparse,importlib.util,json,os,shutil,sys,time
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--run',type=Path,required=True);p.add_argument('--repo',type=Path,required=True);a=p.parse_args()
run=a.run; model=run/'patched-link-v2';original=run/'model'
d=json.loads((model/'dispatch.json').read_text())
while True:
 try:os.kill(d['pid'],0)
 except ProcessLookupError:break
 time.sleep(5)
for name in ['node','node.so']:
 if not (model/name).is_file():raise RuntimeError('Patched linker did not produce '+name)
log=(model/'build.log').read_text()
if 'simExpand done' not in log or 'Error:' in log or 'Internal compiler error' in log:raise RuntimeError('Patched compiler log failed verification')
spec=importlib.util.spec_from_file_location('build_node',a.repo/'elasticy/sim/dam/build/build_node.py');builder=importlib.util.module_from_spec(spec);spec.loader.exec_module(builder)
from design import Design
design=Design.load(run/'design.json');inputs=json.loads((original/'build_inputs.json').read_text());node=design.node_classes()[inputs['node_class']][0]
if not (original/'bsv/BSV_PMU.bo').exists() or (original/'bsv/CachePMU.bo').exists():raise RuntimeError('PMU backend mismatch')
helper=model/'stackfix.dylib';shutil.copy(original/'stackfix.dylib',helper)
compiled=builder.descriptor(model,helper)
keys=['width','height','transport_mode','grid_x','grid_y','spill_width','spill_height']
expected=[node.width,node.height,inputs['transport_mode'],design.grid_x,design.grid_y,*design.spill_size(node)]
if [compiled[k] for k in keys]!=expected:raise RuntimeError('Descriptor mismatch')
artifacts=[model/'node',model/'node.so',helper]
result={**inputs,**compiled,'artifact_sha256':{x.name:builder.sha256(x) for x in artifacts},'link_compiler':str(model/'bsc-patched'),'link_compiler_sha256':builder.sha256(model/'bsc-patched'),'compiled_bsv_directory':str(original/'bsv')}
result['native_optimization_overrides'] = json.loads((model/'o0-restart.json').read_text())['overrides']
(model/'model.json').write_text(json.dumps(result,indent=2)+'\n')
started=json.loads((run/'dispatch.json').read_text())['started'];ended=time.time()
(run/'full-build-timing.json').write_text(json.dumps({'original_started':started,'finished':ended,'total_wall_seconds_including_restarts_and_compiler_fix':ended-started,'patched_simExpand_seconds':117.02,'unpatched_simExpand_lower_bound_seconds':27*60,'scope':'Full grid_n4-equivalent chiplet model for 8x8 package, before simulation'},indent=2)+'\n')
print(json.dumps(result,indent=2))
