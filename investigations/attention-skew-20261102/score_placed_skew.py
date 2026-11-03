import json,sys,collections,statistics
from pathlib import Path
base=Path(sys.argv[1]);out=Path(sys.argv[2]);native=json.loads((out/'hwsim/spatial-attention-routes.json').read_text())['native_configs'];traffic={(a,b):v for a,b,v in json.loads((base/'group-traffic.json').read_text())};owners={}
for fn in json.loads((out/'hwsim/placement_phases.json').read_text()):
 if 'local_attention' not in fn:continue
 for g in json.loads((out/'hwsim'/fn).read_text())['final']['groups']:
  if not g.get('fixed'):owners[g['global_id']]=g['row']//10*8+g['col']//9
loads=collections.defaultdict(collections.Counter)
for (a,b),n in traffic.items():
 if a not in owners or b not in owners or owners[a]!=owners[b]:continue
 rank=owners[a];x,y=native[str(a)]['router'];xx,yy=native[str(b)]['router']
 while x!=xx:nx=x+(1 if xx>x else -1);loads[rank][(x,y,nx,y)]+=n;x=nx
 while y!=yy:ny=y+(1 if yy>y else -1);loads[rank][(x,y,x,ny)]+=n;y=ny
batch=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())['batch_size'];kv=batch*8192;peaks=[max(loads[r].values(),default=0) for r in range(64)];service=[max(kv,v) for v in peaks];pct=100*(max(service)-min(service))/statistics.median(service);result=dict(scope='Diagnostic same-chiplet native-route tile/End demand. Fixed carries and cross-chiplet routes omitted; this is NOT a runtime skew guarantee.',kv_reads_per_chiplet=kv,max_local_route_demand=max(peaks),model_service_skew_pct=pct,model_within_5pct=pct<=5,engines=[dict(rank=r,peak=peaks[r],service_estimate=service[r]) for r in range(64)])
(out/'hwsim/placement-skew-estimate.json').write_text(json.dumps(result,indent=2));print(json.dumps({k:v for k,v in result.items() if k!='engines'},indent=2))
