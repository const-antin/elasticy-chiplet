"""One-shot Llama run using four newly built lower models and verified R3 inputs.

Waits durably for the existing build, never rebuilds or retries a simulation.
"""
from pathlib import Path
import copy,datetime,fcntl,hashlib,importlib.util,json,os,shutil,subprocess,sys,time,traceback
R=Path(__file__).resolve().parent
BASE=R.parent
PROGRAM=BASE/'closure-memory-transport-v3'
SOURCE_SHA='3ec89b7971b6560e60beb15bf6eb35bfd6b4e5a14a1dbd793e556dbf4e8f5a13'
def sha(p):
 h=hashlib.sha256()
 with Path(p).open('rb') as f:
  for b in iter(lambda:f.read(1<<20),b''):h.update(b)
 return h.hexdigest()
def read(p):return json.loads(Path(p).read_text())
def save(p,d):
 p=Path(p);t=p.with_suffix(p.suffix+'.tmp');t.write_text(json.dumps(d,indent=2)+'\n');t.replace(p)
def now():return datetime.datetime.now(datetime.timezone.utc).isoformat()
def module(name,path):
 spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
def validate_qualification():
 # The exported native proof is bound to all effective source hashes, all
 # seven logs, SRAM capacity and the tested fixture. This is not a layer proof.
 builder=module('demand_builder',R/'build_remote.py')
 return builder.verify_native_qualification()
def validate_inputs():
 package=read(R/'launch-package-sha256.json')
 for n,h in package.items():assert sha(R/n)==h,('launch/audit package changed',n)
 assert sha(R/'source-sha256.json')==SOURCE_SHA
 new=read(R/'source-sha256.json');old=read(BASE/'source-sha256.json');delta=read(R/'hardware-revision.json')['changes']
 assert set(new)==set(old) and {n for n in new if new[n]!=old[n]}==set(delta)
 for n,h in new.items():assert sha(R/'source'/n)==h,('changed hardware source',n)
 for n,v in delta.items():assert old[n]==v['before'] and new[n]==v['after']
 sys.path.insert(0,str(BASE))
 base=module('original_launch',BASE/'launch_verified.py')
 original=base.validate_inputs();baseproof=base.validate_models(original)
 program=module('program_checks',PROGRAM/'revision_checks.py').validate_revision(PROGRAM)
 transport=module('transport_checks',PROGRAM/'transport_revision.py').validate(PROGRAM)
 expected=copy.deepcopy(read(PROGRAM/'hop10/config.json'));expected['run_dir']=str(R/'hop10/run')
 for n in expected['nodes']:
  role=Path(n['model']).parent.name
  if role.startswith('lower-'):n['model']=str(R/'models'/role/'node')
 assert read(R/'hop10/config.json')==expected,'unreviewed simulation config change'
 assert program['instruction_count']==4209
 assert sha(PROGRAM/'target/release/elasticy-dam')==transport['driver_sha256']
 return dict(base_proof=baseproof,program=program,transport=transport,qualification=validate_qualification(),launch_package_manifest_sha256=sha(R/'launch-package-sha256.json'),config_sha256=sha(R/'hop10/config.json'),source_manifest_sha256=SOURCE_SHA,instruction_sha256=sha(PROGRAM/'data/instructions.hex'),program_revision_manifest_sha256=sha(PROGRAM/'revision-manifest.json'),driver_revision_sha256=sha(PROGRAM/'driver-revision.json'),driver_sha256=transport['driver_sha256'])
def validate_models(proof):
 assert read(R/'build-state.json')['stage']=='built_pending_full_group_tests_clock_probe_and_launch_validation'
 models={}
 for role in ['lower-0','lower-1','lower-2','lower-3','upper','memory']:
  home=R if role.startswith('lower-') else BASE;d=home/'models'/role
  m=read(d/'model.json');v=read(home/(role+'-verified.json'))
  assert sha(d/'model.json')==v['descriptor_sha256'] and m['artifact_sha256']==v['artifacts']
  for n,h in v['artifacts'].items():assert sha(d/n)==h,(role,n)
  assert m['composition_abi']==1 and m['physical_grid_n']==5
  assert m['grid_x']==m['grid_y']==4 and m['scalar_bits']==1 and m['local_memory_read_tiles_per_cycle']==1
  assert m['io_async_diagnostics']
  if role!='memory':assert m['phased_program']
  if role.startswith('lower-'):
   assert m['layout_sha256']==sha(R/'layouts'/role/'NodeLayout.bsv')==sha(BASE/'layouts'/role/'NodeLayout.bsv')
   assert m['phased_read_clients']==read(R/'layouts'/role/'layout.json')['counts']['IO']
   assert (d/'bsv/BSV_PMU.bo').is_file() and not (d/'bsv/CachePMU.bo').exists()
   cpp=(d/'cxx/mkReconfigurableIO_3META_PMU.cxx').read_text()
   assert 'inFlightDemands' in cpp and 'queued_io_engine_outputQueue' in cpp
   assert all(tag in (d/'cxx/mkSynthBSV_PMU.cxx').read_text() for tag in ['ASYNC_ALLOC','ASYNC_PMU_READ'])
  models[role]=dict(path=str(d),descriptor_sha256=v['descriptor_sha256'],artifacts=v['artifacts'])
 return dict(proof,models=models)
def validate_clock(proof):
 clock=read(R/'clock-probe/result.json')
 assert clock['passed'] and clock['model_sha256']==proof['models']['lower-0']['descriptor_sha256']
 assert clock['trace_cycle_offset']==clock['first_diagnostic_raw_cycle']-clock['worker_cycle']==1
 assert clock['log_sha256']==sha(R/'clock-probe/worker.log')
 return dict(proof,clock_result_sha256=sha(R/'clock-probe/result.json'))
def live_build(s):
 p=Path('/proc')/str(s['pid']);assert p.stat().st_uid==os.getuid()
 stat=(p/'stat').read_text().rsplit(')',1)[1].split();argv=(p/'cmdline').read_bytes().split(b'\0')
 assert stat[0] not in ('Z','X') and argv[1]==os.fsencode(R/'build_remote.py'),('build owner unavailable',s['pid'])
 return int(stat[19])
def idle_cpus():
 def sample():return {x.split()[0]:list(map(int,x.split()[1:9])) for x in Path('/proc/stat').read_text().splitlines() if x.startswith('cpu') and x.split()[0]!='cpu'}
 a=sample();time.sleep(1);b=sample();free={int(k[3:]) for k in a if (b[k][3]+b[k][4]-a[k][3]-a[k][4])/max(sum(b[k])-sum(a[k]),1)>=.8}
 reserved=set()
 for p in Path('/proc').iterdir():
  if not p.name.isdigit() or int(p.name)==os.getpid():continue
  try:
   if not (p/'cmdline').read_bytes():continue
   affinity=os.sched_getaffinity(int(p.name))
   if len(affinity)<=64:reserved.update(affinity)
  except (FileNotFoundError,ProcessLookupError,PermissionError):pass
 return sorted(free-reserved)
def no_live_run():
 for p in Path('/proc').iterdir():
  if not p.name.isdigit() or int(p.name)==os.getpid():continue
  try:
   cmd=(p/'cmdline').read_bytes()
   assert not (str(R/'hop10/config.json').encode() in cmd and b'elasticy-dam' in cmd),('existing layer worker',p.name)
  except (FileNotFoundError,ProcessLookupError,PermissionError):pass
def main():
 if sys.argv[1:]==['--check-inputs']:
  p=validate_inputs();print(json.dumps({k:v for k,v in p.items() if k not in ['base_proof','program','transport']},indent=2));return
 assert sys.argv[1:]==['--arm']
 with (R/'launch.lock').open('a') as lock:
  fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
  assert not (R/'launch-state.json').exists() and not (R/'hop10/run').exists(),'prior attempt preserved; inspect before any action'
  s=dict(pid=os.getpid(),started=now(),stage='validating_inputs',run_started=False);save(R/'launch-state.json',s)
  try:
   no_live_run();proof=validate_inputs()
   build=read(R/'build-state.json');ticks=live_build(build) if build['stage'] in ('waiting_for_seed','building') else None
   s.update(stage='waiting_for_existing_build',build_pid=build['pid'],build_start_ticks=ticks);save(R/'launch-state.json',s)
   while build['stage'] in ('waiting_for_seed','building'):
    assert build['pid']==s['build_pid'] and live_build(build)==ticks
    time.sleep(120);build=read(R/'build-state.json')
   proof=validate_models(validate_inputs())
   s.update(stage='clock_probe',updated=now());save(R/'launch-state.json',s)
   if not (R/'clock-probe').exists():module('clock_probe',R/'probe_worker_clock.py').probe(R)
   proof=validate_clock(proof);save(R/'launch-preflight.json',proof)
   while True:
    cpus=idle_cpus();space=shutil.disk_usage(R).free
    if len(cpus)>=64 and space>=4*(1<<30):break
    s.update(stage='waiting_for_resources',available_idle_cpus=len(cpus),free_disk_bytes=space,updated=now());save(R/'launch-state.json',s);time.sleep(120)
   no_live_run();validate_clock(validate_models(validate_inputs()))
   cpus=cpus[:64];os.sched_setaffinity(0,cpus)
   env=dict(os.environ,DAM_PROGRESS='1',DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1',DAM_TRACE_MEMORY_ADDRESSES='1',DAM_NODE_TIMEOUT_SECS='600')
   cmd=[str(PROGRAM/'target/release/elasticy-dam'),'fabric',str(R/'hop10/config.json')]
   with (R/'hop10/driver.log').open('x') as log:
    child=subprocess.Popen(cmd,cwd=R,env=env,stdout=log,stderr=subprocess.STDOUT)
    s.update(stage='running',run_started=True,worker_pid=child.pid,worker_start_ticks=int((Path('/proc')/str(child.pid)/'stat').read_text().rsplit(')',1)[1].split()[19]),command=cmd,cpus=cpus,updated=now());save(R/'launch-state.json',s)
    code=child.wait()
   assert code==0,('layer runtime failed; no retry',code)
   s.update(stage='completed_awaiting_endpoint_and_gap_audit',returncode=code,updated=now());save(R/'launch-state.json',s)
   with (R/'terminal-audit.log').open('x') as log:
    audit=subprocess.run([sys.executable,str(R/'analysis/audit_new_hardware.py'),str(R),'--output',str(R/'terminal-audit')],stdout=log,stderr=subprocess.STDOUT)
   save(R/'audit-state.json',dict(returncode=audit.returncode,completed=now(),summary=str(R/'terminal-audit/summary.json')))
  except BaseException:
   # An audit failure must not erase the successful runtime endpoint state.
   s.update(stage='failed' if not s.get('returncode')==0 else s['stage'],error=traceback.format_exc(),updated=now());save(R/'launch-state.json',s);raise
if __name__=='__main__':main()
