"""Recover BS8 overlap after a Symbolica single-instance abort; preserve audited packing."""
import os,json,subprocess,hashlib,time,shutil
from pathlib import Path
root=Path(__file__).resolve().parents[1]
os.chdir(root)
base=root/'example/out/b8_overlap_retry_v8'
base.mkdir(exist_ok=False)
s={'state':'starting','batch':8,'overlap':True,'grid_n':4}
def save():
 t=base/'status.tmp';t.write_text(json.dumps(s,indent=2));t.replace(base/'status.json')
# Use the campaign environment without executing its controller.
source=(root/'scripts/run_direct_overlap_sweep_v7.py').read_text()
prefix=source.split('lock=threading.Lock()',1)[0]
prefix=prefix.replace("base.mkdir(parents=True,exist_ok=False)","base.mkdir(parents=True,exist_ok=True)")
namespace={'__file__':str(root/'scripts/run_direct_overlap_sweep_v7.py')}
exec(prefix,namespace)
env=namespace['env']
out=root/'example/out/direct_v5_b8_overlap1'
hint=base/'repaired-packing.json'
shutil.copy2(out/'hwsim/packing-snapshot.json.repaired.json',hint)
shutil.copy2(root/'example/out/direct_overlap_sweep_v7/b8_overlap1-place.log',base/'original-placement-abort.log')
assert json.loads(hint.read_text())['score']['overflow']==0
env.update(GPT_OSS_BATCH_SIZE='8',GPT_OSS_OVERLAP_MERGE='1',HWSIM_PACK_VALIDATED_HINT=str(hint))
flags=['--out',str(out),'--context','131072','--grid','8','--grid-n','4','--bounded-streaming','--neighbor-collectives','--reduction-topology','linear','--live-topk','--topk-simulation-override','--head-parallel','8','--pack-iters','320000','--owner-reservations','{"1":{"PMU":1,"MMU":1}}','--phase-owner-reservations','{}','--pnr',str(root/'validation/bin/pnr-live-capacity-v5')]
def run(stage,cmd):
 s.update(state=stage,command=cmd);save()
 with (base/(stage+'.log')).open('w') as log:
  p=subprocess.Popen(cmd,env=env,stdout=log,stderr=subprocess.STDOUT)
  s['child_pid']=p.pid;save();rc=p.wait()
 s['returncode']=rc;save()
 return rc
try:
 for attempt in range(1,4):
  stage='place-'+str(attempt)
  rc=run(stage,['python3','scripts/reproduce_gpt_oss_c8.py','place',*flags])
  if rc==0:break
  if 'Cannot start new unlicensed Symbolica instance' not in (base/(stage+'.log')).read_text() or attempt==3:raise RuntimeError(stage+' failed')
  time.sleep(50)
 assert json.loads((out/'hwsim/native-link-audit.json').read_text())['all_cross_chiplet_neighbors']
 assert all(json.loads((out/'hwsim/spatial-attention-routes.json').read_text())['validation'].values())
 assert run('encode',['python3','scripts/reproduce_gpt_oss_c8.py','encode',*flags])==0
 report=json.loads((out/'hwsim/encoder-comparison.json').read_text());image=(out/'hwsim/encoder/instructions.hex').read_bytes()
 assert hashlib.sha256(image).hexdigest()==report['sha256']
 assert int(image.splitlines()[0],16)==report['instructions']
 assert hashlib.sha256((out/'hwsim/graph/PackedConfigs.bsv').read_bytes()).hexdigest()==report['packed_source_sha256']
 assert (out/'step/instructions.hex.encoded').read_bytes()==image
 assert run('hardware',['python3','scripts/run_neighbor_decode_sweep.py','--point','g8_bw1-1_lat1','--source',str(out),'--results',str(base/'measurement'),'--live-topk'])==0
 assert run('mbu',['python3','scripts/extract_full_run_mbu.py','--point',str(base/'measurement/g8_bw1-1_lat1')])==0
 s['state']='passed';save()
except BaseException as e:
 s.update(state='failed',error=repr(e));save();raise
