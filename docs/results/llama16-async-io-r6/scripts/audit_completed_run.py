"""Audit a terminal physical run; never start, restart, or modify simulations.

A successful process exit is necessary but not sufficient. Unknown IO gaps leave
four_state_proof_pass false and produce exit2 with all diagnostic artifacts saved.
"""
import argparse,datetime,hashlib,json,math,traceback,sys
from pathlib import Path
from audit_endpoint import audit as audit_endpoint
from writer_count_revision import correct as correct_writer_counts
from audit_addresses_and_spills import audit as audit_addresses
from audit_prefetch_gaps import audit as audit_gaps

def read(p):return json.loads(p.read_text())
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for chunk in iter(lambda:f.read(1<<20),b''):h.update(chunk)
 return h.hexdigest()
def save(p,d):p.write_text(json.dumps(d,indent=2)+'\n')
def validate_completion(c,r):
 assert r['grid']==[c['grid_x'],c['grid_y']]
 assert r['grid_n']==c['grid_n'] and r['fifo_latency_cycles']==c['fifo_latency_cycles']
 assert r['offchip_read_refill']==c['offchip_read_refill']==1
 assert r['offchip_write_refill']==c['offchip_write_refill']==1
 assert r['credits']==c['credits']==1 and r['period']==c['period']==1
 assert r['bypass']==c['bypass']==False
 assert r['observed_quiet_cycles']>=c['quiet_cycles']>0,'missing final quiet suffix'
 assert r['simulated_cycles']-r['global_done_cycle']==r['observed_quiet_cycles']
 assert r['global_done_cycle']-r['start_cycle']==r['execution_cycles']
 assert r['start_cycle']<r['global_done_cycle']<=r['simulated_cycles']<=c['max_cycles']
 assert isinstance(r['wall_seconds'],(int,float)) and math.isfinite(r['wall_seconds']) and r['wall_seconds']>0
 nodes=r['nodes'];assert len(nodes)==len(c['nodes']),'missing physical model completion'
 assert sorted(n['index'] for n in nodes)==list(range(len(c['nodes']))),'duplicate/missing physical model index'
 for n in nodes:
  assert n['location_acknowledged'] and n['configs_written']==r['instructions'],'incomplete programming'
  assert n['start_cycle']==r['start_cycle'],'unsynchronized start'
  assert n['last_status']&7==3,'model not finished and idle'
  assert n['simulated_cycles']==r['simulated_cycles'],'incomplete model cycles'
 return dict(physical_models=len(nodes),start_cycle=r['start_cycle'],global_done_cycle=r['global_done_cycle'],quiet_cycles=r['observed_quiet_cycles'],simulator_wall_seconds=r['wall_seconds'])

def run(root,out):
 sys.path.insert(0,str(root))
 from launch_verified import validate_revision
 revision=validate_revision()
 from memory_revision import validate as validate_memory_revision
 memory_revision=validate_memory_revision(root)
 launch=read(root/'launch-state.json')
 assert launch['stage']=='completed_awaiting_endpoint_and_gap_audit' and launch['returncode']==0 and launch['run_started'],'run is not terminal-successful'
 cfg=read(root/'hop10/config.json');pre=read(root/'launch-preflight.json');clock=read(root/'clock-probe/result.json')
 assert pre['memory_source_revision']==memory_revision,'memory source provenance changed'
 assert sha(root/'hop10/config.json')==pre['config_sha256'],'run config changed'
 assert sha(root/'data/instructions.hex')==pre['instruction_sha256'],'instructions changed'
 assert sha(root/'source-sha256.json')==pre['source_manifest_sha256'],'source manifest changed'
 for f,h in read(root/'supplemental-build-sha256.json').items():assert sha(root/f)==h,('build supplement changed',f)
 for f,h in read(root/'source-sha256.json').items():assert sha(root/'source'/f)==h,('source changed',f)
 for role,p in pre['models'].items():
  assert sha(root/'models'/role/'model.json')==p['descriptor_sha256']
  for name,h in p['artifacts'].items():assert sha(root/'models'/role/name)==h,('model changed',role,name)
 assert sha(root/'target/release/elasticy-dam')==pre['driver_sha256']
 assert clock['passed'] and clock['model_sha256']==pre['models']['lower-0']['descriptor_sha256'],'clock probe used a different model'
 assert clock['log_sha256']==sha(root/'clock-probe/worker.log')
 assert clock['first_diagnostic_raw_cycle']-clock['worker_cycle']==clock['trace_cycle_offset']
 report=read(root/'hop10/run/report.json');completion=validate_completion(cfg,report)
 from transport_revision import validate_report
 validate_report(root)
 assert sha(root/'driver-revision.json')==pre['driver_revision_sha256']
 assert sha(root/'revision-manifest.json')==pre['program_revision_manifest_sha256']
 contract=read(root/'trace-contract.json');writer_proof_path=Path(__file__).resolve().parents[1]/'writer-count-proof.json';writer_proof=read(writer_proof_path);contract=correct_writer_counts(contract,root,writer_proof);addresses=read(root/'address-contract.json');memory=read(root/'memory-contract.json')
 assert len(contract['io_units'])==240 and len(contract['readers'])==len(addresses['readers'])==355
 assert report['instructions']==read(root/'program.json')['instruction_count']==revision['instruction_count']
 assert len(cfg['nodes'])==96 and cfg['composition']['chiplets']==16
 for r in addresses['readers']:
  match=next(x for x in contract['readers'] if x['file_id']==r['file_id'])
  assert r['total_tiles']==match['read_tiles'] and r['node']==match['node'] and r['chiplet']==match['chiplet']
 out.mkdir(parents=True,exist_ok=False)
 provenance={str(p.relative_to(root)):sha(p) for p in [root/'launch-state.json',root/'launch-preflight.json',root/'clock-probe/result.json',root/'hop10/run/report.json',root/'trace-contract.json',root/'address-contract.json',root/'memory-contract.json']}
 result=dict(writer_count_revision=dict(proof_sha256=sha(writer_proof_path),proof=writer_proof),completion=completion,provenance=provenance,memory_source_revision=memory_revision,scope='Physical Llama16 mock tensor IO; read-admission utilization, not physical DRAM occupancy or numerical validation.',four_state_proof_pass=False)
 try:
  all_paths={i:root/'hop10/run'/f'chip_{i}.log' for i in range(len(cfg['nodes']))}
  before={str(p):sha(p) for p in all_paths.values()}
  endpoints=audit_endpoint(contract,report,all_paths,clock['trace_cycle_offset']);save(out/'endpoint.json',endpoints)
  traffic=audit_addresses(addresses,memory,all_paths);save(out/'addresses-and-spills.json',traffic)
  gaps=audit_gaps(contract,all_paths,endpoints['start_cycle'],endpoints['final_output_end_cycle'],clock['trace_cycle_offset']);save(out/'gaps.json',gaps)
  assert before=={str(p):sha(p) for p in all_paths.values()},'logs changed during audit'
  assert endpoints['log_sha256']==traffic['log_sha256']==before
  result.update(four_state_proof_pass=gaps['four_state_proof_pass'],read_tiles=endpoints['read_tiles'],read_mbu_percent=endpoints['aggregate_read_mbu_percent'],start_to_final_output_end_cycles=endpoints['start_to_final_output_end_cycles'],spill_write_tiles=traffic['spill_write_tiles'],reload_read_tiles=traffic['reload_read_tiles'],units_with_unexplained_gaps=gaps['units_with_unexplained_gaps'],stage='audited' if gaps['four_state_proof_pass'] else 'unexplained_gaps_require_diagnosis',log_sha256=before)
 except Exception:
  result.update(stage='audit_failed',traceback=traceback.format_exc());save(out/'summary.json',result);raise
 save(out/'summary.json',result)
 return result
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('root',type=Path);p.add_argument('--output',type=Path,required=True);a=p.parse_args();r=run(a.root.resolve(),a.output.resolve());print(json.dumps({k:v for k,v in r.items() if k not in ('log_sha256','provenance')},indent=2))
 if not r['four_state_proof_pass']:raise SystemExit(2)
