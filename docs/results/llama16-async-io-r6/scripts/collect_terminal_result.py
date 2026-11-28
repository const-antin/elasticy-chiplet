"""One-shot collection of an already audited run; never launches or polls workers."""
import argparse,datetime,hashlib,json,shlex,subprocess,tarfile
from pathlib import Path
NAMES=['terminal-audit/summary.json','terminal-audit/endpoint.json',
       'terminal-audit/addresses-and-spills.json','terminal-audit/combined-memory-accounting.json',
       'terminal-audit/gaps.json','launch-preflight.json','clock-probe/result.json',
       'hop10/config.json','hop10/run/report.json','hop10/run/composition-report.json',
       'launch-state.json','audit-state.json','hop10/driver.log']

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('remote_root');p.add_argument('output',type=Path)
 p.add_argument('--host',default='hossfeld@lagos.stanford.edu');p.add_argument('--socket',default='/tmp/codex-lagos-isca-padded.sock');a=p.parse_args()
 assert not a.output.exists(),'output must be new'
 ssh=['ssh','-S',a.socket,'-o','BatchMode=yes','-o','ConnectTimeout=10',a.host]
 remote_code='''import hashlib,json\nfrom pathlib import Path\nroot=Path(ROOT)\nsummary=json.loads((root/'terminal-audit/summary.json').read_text())\nassert json.loads((root/'audit-state.json').read_text())['returncode']==0, 'audit process has not passed'\nassert summary['stage']=='audited' and summary['four_state_proof_pass'] and summary['units_with_unexplained_gaps']==0 and summary['pmu_credit_accounting_pass'], 'full audit not accepted; inspect existing evidence without restarting'\nproof={}\nfor name in NAMES:\n h=hashlib.sha256();p=root/name\n with p.open('rb') as f:\n  for chunk in iter(lambda:f.read(1048576),b''):h.update(chunk)\n proof[name]={'sha256':h.hexdigest(),'bytes':p.stat().st_size}\nprint(json.dumps(proof))\n'''
 code='ROOT='+repr(a.remote_root)+'\nNAMES='+repr(NAMES)+'\n'+remote_code
 response=subprocess.run(ssh+['python3 -'],input=code.encode(),stdout=subprocess.PIPE,check=True,timeout=120)
 expected=json.loads(response.stdout);assert set(expected)==set(NAMES)
 a.output.mkdir(parents=True)
 command='tar -C '+shlex.quote(a.remote_root)+' -czf - '+' '.join(shlex.quote(x) for x in NAMES)
 observed={}
 with subprocess.Popen(ssh+[command],stdout=subprocess.PIPE) as child:
  with tarfile.open(fileobj=child.stdout,mode='r|gz') as archive:
   for member in archive:
    assert member.name in expected and member.name not in observed and member.isfile(),'unexpected archive entry'
    path=a.output/member.name;path.parent.mkdir(parents=True,exist_ok=True);h=hashlib.sha256();n=0
    with archive.extractfile(member) as source,path.open('xb') as target:
     for chunk in iter(lambda:source.read(1048576),b''):target.write(chunk);h.update(chunk);n+=len(chunk)
    observed[member.name]={'sha256':h.hexdigest(),'bytes':n};assert observed[member.name]==expected[member.name],member.name
  assert child.wait(timeout=30)==0
 assert observed==expected
 proof={'remote_root':a.remote_root,'host':a.host,'collected_utc':datetime.datetime.now(datetime.timezone.utc).isoformat(),'independently_verified_files':observed,'script_sha256':hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),'full_goal_proven':False,'scope':'Collection only. Inspect coverage and render deliverables before final acceptance.'}
 (a.output/'collection.json').write_text(json.dumps(proof,indent=2)+'\n');print(json.dumps({'files_verified':len(observed),'output':str(a.output)}))
if __name__=='__main__':main()
