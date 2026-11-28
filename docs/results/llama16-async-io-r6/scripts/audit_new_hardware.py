"""Terminal audit of the new lower hardware, using unchanged R3 program contracts.
Unknown gaps remain failures. No launch, retry, or modification of measurements.
"""
from pathlib import Path
import argparse,json,sys,traceback
from audit_endpoint import audit as endpoint
from audit_addresses_and_spills import audit as addresses
from audit_prefetch_gaps import audit as gaps
from writer_count_revision import correct
from audit_completed_run import validate_completion
from audit_combined_memory import audit as combined_memory

def run(root,out):
 sys.path.insert(0,str(root))
 from launch_new_hardware import validate_inputs,validate_models,validate_clock,read,sha,save,PROGRAM
 proof=validate_clock(validate_models(validate_inputs()))
 assert proof==read(root/'launch-preflight.json'),'preflight evidence changed'
 launch=read(root/'launch-state.json')
 assert launch['stage']=='completed_awaiting_endpoint_and_gap_audit' and launch['returncode']==0 and launch['run_started']
 cfg=read(root/'hop10/config.json');report=read(root/'hop10/run/report.json');clock=read(root/'clock-probe/result.json')
 completion=validate_completion(cfg,report)
 expected=[dict(source=l['source'],source_lane=l['source_lane'],destination=l['destination'],destination_lane=l['destination_lane'],latency_cycles=1,transport_slots=2,registered_ack_slots=1) for l in cfg['composition']['links'] if l['kind']=='memory']
 assert len(expected)==480 and read(root/'hop10/run/composition-report.json')['memory_transport']==expected
 writer_proof=read(root/'analysis/writer-count-proof.json')
 contract=correct(read(PROGRAM/'trace-contract.json'),PROGRAM,writer_proof)
 ac=read(PROGRAM/'address-contract.json');mc=read(PROGRAM/'memory-contract.json')
 assert len(contract['io_units'])==240 and len(contract['readers'])==len(ac['readers'])==355
 assert report['instructions']==proof['program']['instruction_count']==4209
 assert len(cfg['nodes'])==96 and cfg['composition']['chiplets']==16
 for r in ac['readers']:
  other=next(x for x in contract['readers'] if x['file_id']==r['file_id'])
  assert all(r[k]==other[k] for k in ('node','chiplet')) and r['total_tiles']==other['read_tiles']
 out.mkdir(parents=True,exist_ok=False)
 result=dict(scope='Physical Llama16 mock tensor IO; read-admission utilization from start to final output End, not DRAM occupancy or numerical verification.',completion=completion,writer_count_proof_sha256=sha(root/'analysis/writer-count-proof.json'),preflight_sha256=sha(root/'launch-preflight.json'),four_state_proof_pass=False)
 try:
  paths={i:root/'hop10/run'/f'chip_{i}.log' for i in range(96)}
  before={str(p):sha(p) for p in paths.values()}
  e=endpoint(contract,report,paths,clock['trace_cycle_offset']);save(out/'endpoint.json',e)
  a=addresses(ac,mc,paths);save(out/'addresses-and-spills.json',a)
  bandwidth=combined_memory(cfg,read(root/'hop10/run/composition-report.json'),report,contract,mc,e,paths,clock['trace_cycle_offset']);save(out/'combined-memory-accounting.json',bandwidth)
  assert bandwidth['log_sha256']==before
  g=gaps(contract,paths,e['start_cycle'],e['final_output_end_cycle'],clock['trace_cycle_offset']);save(out/'gaps.json',g)
  assert before=={str(p):sha(p) for p in paths.values()}==e['log_sha256']==a['log_sha256'],'audit log mutation'
  result.update(pmu_credit_accounting_pass=bandwidth['passed'],traffic_including_pmu_reads_percent=bandwidth['traffic_including_pmu_reads_percent'],per_cycle_shared_admission_proven=bandwidth['per_cycle_shared_admission_proven'],four_state_proof_pass=g['four_state_proof_pass'],read_tiles=e['read_tiles'],read_mbu_percent=e['aggregate_read_mbu_percent'],start_to_final_output_end_cycles=e['start_to_final_output_end_cycles'],spill_write_tiles=a['spill_write_tiles'],reload_read_tiles=a['reload_read_tiles'],units_with_unexplained_gaps=g['units_with_unexplained_gaps'],stage='audited' if g['four_state_proof_pass'] else 'unexplained_gaps_require_diagnosis',log_sha256=before)
 except BaseException:
  result.update(stage='audit_failed',traceback=traceback.format_exc());save(out/'summary.json',result);raise
 save(out/'summary.json',result);return result
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('root',type=Path);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 result=run(a.root.resolve(),a.output.resolve());print(json.dumps({k:v for k,v in result.items() if k!='log_sha256'},indent=2))
 if not result['four_state_proof_pass']:raise SystemExit(2)
