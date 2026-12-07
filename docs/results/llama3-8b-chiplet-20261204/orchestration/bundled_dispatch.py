"""Fresh asynchronous builds; exactly one FIFO layer simulation. No automatic retries."""
from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import os,sys,json,subprocess,time,fcntl,hashlib,traceback,resource
R=Path(__file__).resolve().parent;ORDER=[16,32,64,128,256,512];ROLES=['lower-0','lower-1','lower-2','lower-3','upper','memory']
def read(p):return json.loads(p.read_text())
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def save(p,d):
 t=p.with_suffix('.tmp');t.write_text(json.dumps(d,indent=2)+'\n');t.replace(p)
def verify(r,name,base):
 for f,h in read(r/name).items():assert sha(base/f)==h,(name,f)
def available():
 def sample():return {int(s.split()[0][3:]):list(map(int,s.split()[1:9])) for s in Path('/proc/stat').read_text().splitlines() if s.startswith('cpu') and s.split()[0]!='cpu'}
 a=sample();time.sleep(1);b=sample();free={i for i in a if (b[i][3]+b[i][4]-a[i][3]-a[i][4])/max(1,sum(b[i])-sum(a[i]))>=.8}
 reserved=set()
 for p in Path('/proc').iterdir():
  if not p.name.isdigit() or int(p.name)==os.getpid():continue
  try:
   if (p/'stat').read_text().split(') ',1)[1].split()[0] in ('T','t'):continue
   if (p/'cmdline').read_bytes():
    cpus=os.sched_getaffinity(int(p.name))
    if len(cpus)<=64:reserved.update(cpus)
  except (PermissionError,ProcessLookupError,FileNotFoundError):pass
 return sorted(free-reserved)
def ooc_root(n):return R.parent/'whole-tile-ooc-20261202'
def preflight(r):
 inversion=read(r/'partition-inversion-qualification.json');assert inversion['status']=='passed'
 assert inversion['instruction_sha256']==sha(r/'data/instructions.hex')
 assert inversion['regression']['status']=='passed'
 for f,h in inversion['regression']['source_sha256'].items():assert sha(r/'source'/f)==h,('regression hardware mismatch',f)
 case=read(r/'case.json');assert case['graph_revision']=='whole-tile-v1'
 link_audit=read(r/'physical-link-audit.json');assert link_audit['all_named_phase_reports_present'] and link_audit['all_reported_phases_fit']
 column=read(r/'ooc-column-lowering-equivalence.json');assert column['status']=='passed'
 assert column['packed_sha256']==sha(r/'PackedConfigs.bsv')
 assert column['instruction_sha256']==read(r/'program.json')['instruction_sha256']
 assert read(r/'ooc-stream-equivalence.json')['status']=='passed'
 assert read(r/'final-ooc-reader-equivalence.json')['status']=='passed'
 assert read(r/'ooc-reader-equivalence.json')['status']=='passed'
 n=case['chiplets']
 ooc_case=ooc_root(n)/'cases'/str(n)
 success=read(ooc_case/'summary.json');assert success['status']=='audited'
 assert success['all_expected_tiles_and_ends'] and success['weights_and_kv_read_once']
 assert success['pmu_spill_reload_tiles']==0 and success['no_fifo_overflow_underflow']
 assert success['operator_configs_sha256']==read(r/'final-ooc-reader-equivalence.json')['ooc_sha256']
 assert success['parsed_graph_sha256']==read(r/'ooc-stream-equivalence.json')['ooc_sha256']
 assert success['graph_sha256']==sha(r/'llama_parallel.pb')
 assert sha(ooc_case/'step/llama_parallel.pb')==sha(r/'llama_parallel.pb')
 cfg=read(r/'hop10/config.json');prog=read(r/'program.json')
 for name,base in [('source-sha256.json',r/'source'),('layout-sha256.json',r),('supplemental-build-sha256.json',r),('program-manifest.json',r)]:verify(r,name,base)
 assert read(r/'program-ready-bundled.json')['program_manifest_sha256']==sha(r/'program-manifest.json')
 assert read(r/'scan-mapping-audit.json')['scan_count']==6*n
 assert read(r/'reader-path-audit.json')['passed']
 assert cfg['grid_n']==5 and [cfg['grid_x'],cfg['grid_y']]==[case['grid_x'],case['grid_y']]
 assert len(cfg['nodes'])==len(cfg['composition']['members'])==6*n
 assert cfg['composition']['chiplets']==n and cfg['read_phase_priority']
 assert cfg['offchip_read_refill']==cfg['offchip_write_refill']==cfg['offchip_refill_period']==1
 assert cfg['credits']==cfg['period']==1 and not cfg['bypass']
 assert cfg['fifo_latency_cycles']==10
 for l in cfg['composition']['links']:
  assert l['latency_cycles']==(10 if l['kind']=='package' else 1)
  a,b=[cfg['composition']['members'][l[k]]['chiplet'] for k in ('source','destination')]
  if a!=b:assert l['kind']=='package' and abs(a%case['grid_x']-b%case['grid_x'])+abs(a//case['grid_x']-b//case['grid_x'])==1
 lines=(r/'data/instructions.hex').read_text().splitlines();assert int(lines[0],16)==len(lines)-1==prog['instruction_count']
 assert sha(r/'data/instructions.hex')==prog['instruction_sha256']
 models={};descs=[]
 for role in ROLES:
  d=r/'models'/role;m=read(d/'model.json');v=read(r/(role+'-verified.json'))
  assert sha(d/'model.json')==v['descriptor_sha256'] and m['artifact_sha256']==v['artifacts']
  assert m['pmu_scan'] and m['pmu_scan_layout']=='pipeline15-v2' and m['physical_grid_n']==5
  assert m['grid_x']==case['grid_x'] and m['grid_y']==case['grid_y']
  assert m['local_memory_read_tiles_per_cycle']==1 and m['io_async_diagnostics']
  if role!='memory':
   assert m['phased_program'];assert all(len(s)<=(m['config_bits']+3)//4 and int(s,16).bit_length()<=m['config_bits'] for s in lines[1:])
  for f,h in m['artifact_sha256'].items():assert sha(d/f)==h,(role,f)
  if role.startswith('lower-'):
   assert m['layout_sha256']==sha(r/'layouts'/role/'NodeLayout.bsv')
   assert (d/'bsv/BSV_PMU.bo').exists() and not (d/'bsv/CachePMU.bo').exists()
  models[role]=v;descs.append(m)
 fields=['data_words','config_words','protocol_version','transport_mode','data_bits','control_bits','data_vcs','data_depth','control_depth','skid_slots','grid_x','grid_y']
 assert len({tuple(m[k] for k in fields) for m in descs})==1,'incompatible model wire ABI'
 for i,(node,member) in enumerate(zip(cfg['nodes'],cfg['composition']['members'])):
  role=ROLES[i%6];assert member['chiplet']==i//6 and node['model']==str(r/'models'/role/'node')
 assert cfg['run_dir']==str(r/'hop10/run') and cfg['instructions']==str(r/'data/instructions.hex')
 driver=read(r/'driver-verified.json');assert driver['binary_sha256']==sha(r/'target/release/elasticy-dam')
 return dict(models=models,driver_sha256=driver['binary_sha256'],program_manifest_sha256=sha(r/'program-manifest.json'),source_manifest_sha256=sha(r/'source-sha256.json'),config_sha256=sha(r/'hop10/config.json'),instruction_sha256=sha(r/'data/instructions.hex'))
def build(n):
 # Builds already have exclusive owners and fresh per-size model directories.
 # This dispatcher only observes their terminal qualification state.
 r=R/str(n)
 while True:
  p=r/'build-state.json'
  if p.exists():
   state=read(p)
   if state['stage']=='failed':
    recovery=r/'missing-models-build-state.json'
    if recovery.exists() and read(recovery).get('stage') in ('preflight','waiting_for_first_ooc_start','waiting_for_cpus','building','built_pending_program_and_native_qualification'):
     time.sleep(30);continue
    repair=r/'driver-test-recovery.json'
    if repair.exists() and read(repair).get('stage')=='waiting_for_hardware_build':
     time.sleep(30);continue
    return 1
   if state['stage']=='built_pending_program_and_native_qualification':return 0
  time.sleep(30)
def main():
 assert sys.argv[1:]==['--arm']
 with (R/'bundled-dispatch.lock').open('a') as lock:
  fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB);assert not (R/'bundled-dispatch-state.json').exists()
  state=dict(pid=os.getpid(),stage='building',order=ORDER,completed=[],run_started=False);save(R/'bundled-dispatch-state.json',state)
  # All sources/roles have fresh model directories and fresh cargo targets; ccache disabled.
  pool=ThreadPoolExecutor(max_workers=6);jobs={n:pool.submit(build,n) for n in ORDER}
  try:
   for n in ORDER:
    r=R/str(n)
    if (r/'audit/summary.json').exists():
     previous=read(r/'launch-state.json');summary=read(r/'audit/summary.json')
     assert previous['stage']=='audited' and previous['returncode']==0
     assert previous['result']==summary and summary['completion']['quiet_cycles']>0
     current=preflight(r);recorded=read(r/'launch-preflight.json')
     assert all(recorded[k]==v for k,v in current.items()), 'Completed run provenance changed'
     state['completed'].append(n);state.update(stage='reused_audited',current=n,run_started=False);save(R/'bundled-dispatch-state.json',state)
     continue
    state.update(stage='waiting_for_build_and_program',current=n,run_started=False);save(R/'bundled-dispatch-state.json',state)
    while True:
     assert not (r/'preparation-failure.json').exists(), (r/'preparation-failure.json').read_text()
     if jobs[n].done():assert jobs[n].result()==0,('build failed',n)
     assert not (r/'program-ready.json').exists(), 'Old dispatcher must stay inhibited'
     if jobs[n].done() and (r/'program-ready-bundled.json').exists() and (r/'ooc-column-lowering-equivalence.json').exists() and (r/'partition-inversion-qualification.json').exists():
      summary=ooc_root(n)/'cases'/str(n)/'summary.json'
      if summary.exists():
       assert read(summary)['status']=='audited';break
      ooc_state=ooc_root(n)/'dispatch-state.json'
      if ooc_state.exists() and read(ooc_state).get('stage')=='failed':raise RuntimeError(('OOC reference failed; placed remains inhibited',n,read(ooc_state).get('error')))
      state.update(stage='waiting_for_successful_ooc');save(R/'bundled-dispatch-state.json',state)
     time.sleep(30)
    state.update(stage='waiting_for_simulation_slot');save(R/'bundled-dispatch-state.json',state)
    simulation_slot=(R.parent/'whole-tile-simulation-slot.lock').open('a');fcntl.flock(simulation_slot,fcntl.LOCK_EX)
    proof=preflight(r)
    subprocess.run([sys.executable,str(r/'probe_worker_clock.py'),str(r)],check=True,cwd=r)
    proof['clock']=read(r/'clock-probe/result.json');save(r/'launch-preflight.json',proof)
    initial_affinity=os.sched_getaffinity(0)
    while True:
     with (R.parent/'cpu-reservation.lock').open('a') as reservation:
      fcntl.flock(reservation,fcntl.LOCK_EX)
      cpus=available()
      if len(cpus)>=64:
       cpus=cpus[:64];os.sched_setaffinity(0,cpus);break
     state.update(stage='waiting_for_64_cpus',available_cpus=len(cpus));save(R/'bundled-dispatch-state.json',state);time.sleep(30)
    assert not (r/'hop10/run').exists() and not (r/'launch-state.json').exists()
    _,hard=resource.getrlimit(resource.RLIMIT_NOFILE);resource.setrlimit(resource.RLIMIT_NOFILE,(min(65536,hard),hard))
    env=dict(os.environ,DAM_PROGRESS='1',DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1',DAM_TRACE_MEMORY_ADDRESSES='1',DAM_NODE_TIMEOUT_SECS='600')
    cmd=[str(r/'target/release/elasticy-dam'),'fabric',str(r/'hop10/config.json')];start=time.monotonic()
    with (r/'hop10/driver.log').open('x') as f:
     child=subprocess.Popen(cmd,cwd=r,env=env,stdout=f,stderr=subprocess.STDOUT)
     launch=dict(pid=child.pid,stage='running',run_started=True,cpus=cpus,command=cmd);save(r/'launch-state.json',launch)
     state.update(stage='running',worker_pid=child.pid,run_started=True);save(R/'bundled-dispatch-state.json',state);rc=child.wait()
    os.sched_setaffinity(0,initial_affinity)
    launch.update(stage='completed_awaiting_audit' if rc==0 else 'failed',returncode=rc,worker_wall_seconds=time.monotonic()-start);save(r/'launch-state.json',launch)
    assert rc==0,('simulation failed; no retry',n,rc)
    with (r/'terminal-audit.log').open('x') as f:
     audit=subprocess.run([sys.executable,str(r/'audit_scaling.py')],cwd=r,stdout=f,stderr=subprocess.STDOUT)
    assert audit.returncode==0,('completion/address/credit audit failed',n)
    launch.update(stage='audited',result=read(r/'audit/summary.json'));save(r/'launch-state.json',launch)
    state['completed'].append(n);state.update(stage='audited',run_started=False);save(R/'bundled-dispatch-state.json',state)
    subprocess.run([sys.executable,str(R/'compare_results.py')],check=True)
    simulation_slot.close()
   state['stage']='complete';save(R/'bundled-dispatch-state.json',state)
  except BaseException:
   state.update(stage='failed',error=traceback.format_exc());save(R/'bundled-dispatch-state.json',state);raise
  finally:pool.shutdown(wait=True)
if __name__=='__main__':main()
