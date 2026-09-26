"""Run a pre-edited PackedConfigs with baseline protobuf and strict completion checks.

Encoder writes a shared elasticy/instructions.hex, so launch this serially.
"""
import argparse,json,os,shutil,sys,time
from pathlib import Path
from sweep import ROOT,DESIGN,ENVIRONMENT,artifact,sha,run,write_manifest,collect,check
p=argparse.ArgumentParser();p.add_argument('baseline',type=Path);p.add_argument('point',type=Path);p.add_argument('--tiles',type=int,nargs=3,default=[1024,128,256]);a=p.parse_args()
base=a.baseline.resolve();out=a.point.resolve();tiles=tuple(a.tiles)
assert not (out/'hwsim/dam').exists(), 'fresh variant required'
config=out/'hwsim/graph/PackedConfigs.bsv';check(config)
shutil.copytree(base/'step',out/'step',dirs_exist_ok=True)
(out/'step/instructions.hex').unlink(missing_ok=True)
env=dict(os.environ,**ENVIRONMENT,MMU_GEMM_SIZE='1024',**{'MMU_TILE_'+axis:str(value) for axis,value in zip('MKN',tiles)})
manifest=dict(schema_version=1,state='hardware_pending',started_at_unix=time.time(),size_mkn=[1024]*3,logical_tile_mkn=list(tiles),environment={k:v for k,v in env.items() if k in ENVIRONMENT or k.startswith(('HWSIM_','DAM_','MMU_'))},host_opt_level=0,producer=dict(pnr_sha256=sha(ROOT/'hwsim/target/release/pnr'),design_sha256=sha(DESIGN),program_source_sha256=sha(ROOT/'example/programs/mmu_three_buffer_spatial.py'),run_flow_source_sha256=sha(ROOT/'scripts/run_flow.py'),placement_override=True,baseline_manifest=artifact(base/'invocation-manifest.json'),placement_script=artifact(Path(__file__).with_name('tail_placement.py'))),artifacts=dict(pb=artifact(out/'step/mmu_three_buffer_spatial.pb'),packed_configs=artifact(config)))
write_manifest(out,manifest)
run([sys.executable,'scripts/run_flow.py','mmu_three_buffer_spatial','-e','--chiplet-grid-x','4','--chiplet-grid-y','4','--chiplet-grid-n','1','--design','monolithic-n4-4x4','--elasticy-backend','dam','--dam-scalar-bits','1','--dam-max-cycles','1000000','--dam-opt-level','0','--dam-timeout-secs','7200','--out-dir',str(out)],out/'hardware.log',env,21600)
runs=list((out/'hwsim/dam').glob('run-*'));assert len(runs)==1
r=runs[0].resolve();manifest['run_dir']=str(r)
manifest['artifacts'].update(instructions=artifact(out/'step/instructions.hex'),report=artifact(r/'report.json'),runtime_config=artifact(r/'runtime-config.json'),completion_log=artifact(r/'completion.log'),hardware_log=artifact(out/'hwsim/elasticy_bluesim.log'))
manifest['state']='hardware_completed';write_manifest(out,manifest)
x=collect(out,1024,tiles);(out/'result.json').write_text(json.dumps(x,indent=2)+'\n');print('COMPLETED',x['execution_cycles'],flush=True)
