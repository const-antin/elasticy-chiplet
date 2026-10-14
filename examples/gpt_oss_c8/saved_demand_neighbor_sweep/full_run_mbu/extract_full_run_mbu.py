import json,re,subprocess,sys,collections
from pathlib import Path
root=Path(sys.argv[1]);rows=[]
for p in sorted(root.glob('g*/status.json')):
 s=json.loads(p.read_text())
 if s['state']!='passed':continue
 runs=list((p.parent/'hwsim/dam').glob('run-*/report.json'))
 if not runs:continue
 rp=runs[0];j=json.loads(rp.read_text());start,end=j['start_cycle'],j['global_done_cycle'];bits=collections.Counter();outside=0;first=None;last=None
 proc=subprocess.Popen(['rg','--no-filename','AR_TRACE',*[str(f) for f in rp.parent.glob('chip_*.log')]],stdout=subprocess.PIPE,text=True)
 for line in proc.stdout:
  m=re.search(r'CC:(\d+).*bits:(\d+)',line)
  if not m:continue
  t,b=map(int,m.groups())
  if start<=t<=end:bits[b]+=1;first=t if first is None else min(first,t);last=t if last is None else max(last,t)
  else:outside+=1
 code=proc.wait();assert code==0
 row=dict(id=p.parent.name,execution_cycles=j['execution_cycles'],chiplets=j['grid'][0]*j['grid'][1],read_beats_by_bits=dict(bits),total_read_beats=sum(bits.values()),outside_execution_reads=outside,first_read=first,last_read=last)
 row['read_beats_per_cycle']=row['total_read_beats']/row['execution_cycles'];row['full_execution_read_utilization']=row['read_beats_per_cycle']/row['chiplets'];rows.append(row);print(json.dumps(row),flush=True)
