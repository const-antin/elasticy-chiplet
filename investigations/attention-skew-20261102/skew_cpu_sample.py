import os,time,json,collections,subprocess
from pathlib import Path
B=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029/example/out/skew_ablation_20261102_v6')
def snap():
 d={}
 for p in Path('/proc').glob('[0-9]*'):
  try:
   st=(p/'stat').read_text();a=st[st.rfind(')')+2:].split();cmd=(p/'cmdline').read_bytes().replace(b'\0',b' ').decode(errors='replace');d[int(p.name)]=(int(a[1]),int(a[11])+int(a[12]),cmd)
  except (OSError,ValueError):pass
 return d
a=snap();t=time.monotonic();time.sleep(5);b=snap();dt=time.monotonic()-t;hz=os.sysconf('SC_CLK_TCK');tot=collections.Counter();counts=collections.Counter()
for pid,(parent,ticks,cmd) in b.items():
 if pid not in a:continue
 chain=cmd;q=parent;seen=set()
 while q in b and q not in seen:
  seen.add(q);chain+=' '+b[q][2];q=b[q][0]
 if 'live_skew_mbu.py' in chain or 'skew_cpu_sample.py' in cmd:label='analysis'
 elif 'feedback-measurement' in chain:label='feedback'
 elif 'congestion-measurement' in chain:label='congestion'
 elif 'qwen-spatial' in chain:label='other_qwen'
 else:label='other'
 cpu=(ticks-a[pid][1])/hz/dt;tot[label]+=cpu
 if cpu>.02:counts[label]+=1
r={'sample_seconds':dt,'logical_cpus':os.cpu_count(),'cpu_core_equivalents':dict(tot),'processes_over_2pct_cpu':dict(counts),'lscpu':subprocess.check_output(['lscpu'],text=True)}
(B/'live-mbu-20261103/cpu-sample.json').write_text(json.dumps(r,indent=2));print(json.dumps({k:v for k,v in r.items() if k!='lscpu'},indent=2))
