import json,time,subprocess,sys,concurrent.futures
from pathlib import Path
root=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');base=Path(sys.argv[1]);done={};futures={}
def analyze(key):
 out=base/(key+'-analysis');out.mkdir(exist_ok=True)
 with (out/'analysis.log').open('w') as f:subprocess.run([sys.executable,str(root/'scripts/measure_ablation_skew.py'),str(base/(key+'-measurement/g8_bw1-1_lat1')),str(out)],stdout=f,stderr=subprocess.STDOUT,check=True)
 return json.loads((out/'attention-skew-gate.json').read_text())
with concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool:
 while True:
  try:s=json.loads((base/'status.json').read_text())
  except (FileNotFoundError,json.JSONDecodeError):time.sleep(30);continue
  for key in ['feedback','congestion']:
   placed=base/key
   if (placed/'hwsim/spatial-attention-routes.json').exists() and not (placed/'hwsim/placement-skew-estimate.json').exists():
    with (base/(key+'-pressure.log')).open('w') as log:subprocess.run([sys.executable,str(root/'scripts/score_placed_skew.py'),str(base),str(placed)],stdout=log,stderr=subprocess.STDOUT,check=True)
   if key in futures or key in done:continue
   p=base/(key+'-measurement/g8_bw1-1_lat1/status.json')
   if p.exists() and json.loads(p.read_text()).get('state')=='passed':futures[key]=pool.submit(analyze,key)
  for key,f in list(futures.items()):
   if f.done():
    try:done[key]=dict(state='analyzed',**{k:v for k,v in f.result().items() if k!='engines'})
    except Exception as e:done[key]=dict(state='analysis_failed',error=repr(e))
    del futures[key]
  (base/'analysis-status.json').write_text(json.dumps(done,indent=2))
  if len(done)==2:break
  if s['state']=='needs_attention' and not futures:break
  time.sleep(30)
