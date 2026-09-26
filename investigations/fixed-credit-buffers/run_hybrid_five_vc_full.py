"""Run the saved .9375 program to completion, with a generous watchdog only."""
from pathlib import Path
import json,hashlib,shutil,subprocess,os,sys,gzip,time,argparse
root=Path(__file__).resolve().parents[2];here=Path(__file__).resolve().parent;study=root/'example/out/issue52-study';saved=here/'saved/hybrid-five-vc-c16-seq128-09375'
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
for n,h in json.loads((saved/'SHA256.json').read_text()).items():assert sha(saved/n)==h,n
model=study/'hybrid-five-vc-native-profile';driver=study/'hybrid-3533ff1a-runtime/release/elasticy-dam';record=json.loads((saved/'provenance.json').read_text());assert sha(model/'node.so')==record['model_sha256'] and sha(driver)==record['driver_sha256']
ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('--out',type=Path,default=study/'reverted_s1_c8/hybrid-five-vc-c16-length128-full');a=ap.parse_args()
run=a.out.resolve();run.mkdir(parents=True,exist_ok=False);shutil.copytree(saved/'data',run/'data')
for n in ['PackedConfigs.bsv','bluesim_channel_map.json']:shutil.copy2(saved/n,run/'data'/n)
config=dict(record['config'],max_cycles=500000,instructions=str(run/'data/instructions.hex'),data_dir=str(run/'data'),run_dir=str(run/'sim'),model=str(model/'node'))
(run/'runtime.json').write_text(json.dumps(config,indent=2)+'\n');record.update(config=config,scope='Full completion attempt; 500000-cycle watchdog, not a measurement cap. Mocked tensors.',expected_reader_tiles=65536);(run/'provenance.json').write_text(json.dumps(record,indent=2)+'\n')
print('RUN',run,flush=True);start=time.monotonic()
with (run/'simulation.log').open('w') as log:r=subprocess.run([str(driver),'fabric',str(run/'runtime.json')],cwd=root,stdout=log,stderr=subprocess.STDOUT,env=dict(os.environ,DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1'),timeout=14400)
reportpath=run/'sim/report.json';report=json.loads(reportpath.read_text()) if reportpath.exists() else {};log=(run/'simulation.log').read_text();passed=r.returncode==0 and report.get('observed_quiet_cycles',0)>=1100 and 'Chiplet test complete' in log
(run/'result.json').write_text(json.dumps(dict(status='PASS' if passed else 'FAIL',report=report,returncode=r.returncode,wall_seconds=time.monotonic()-start,**record),indent=2)+'\n');print(log[-3000:],flush=True)
for p in (run/'sim').glob('chip_*.log'):
 with p.open('rb') as src,gzip.open(str(p)+'.gz','wb',compresslevel=1) as dst:shutil.copyfileobj(src,dst,1024*1024)
 p.unlink()
assert passed,'Full run did not complete; inspect result and logs'
for script,args in [('reader_busy_window.py',[str(run),'--start','10000','--end','15000']),('analyze_reader_events.py',[str(run/'sim'),'-o',str(run/'readers.json')]),('validate_kv_run.py',[str(run),'--expected-tiles','65536'])]:
 tool=(here/'full-five-vc'/script) if script=='validate_kv_run.py' else saved/script
 subprocess.run([sys.executable,str(tool),*args],check=True)
assert json.loads((run/'reader-busy-window.json').read_text())==json.loads((saved/'reader-busy-window.json').read_text())
print('PASS FULL COMPLETION AND READER VALIDATION',flush=True)
