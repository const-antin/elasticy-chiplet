#!/usr/bin/env python3
"""Terminal-based ten-minute monitor; never starts, stops, or restarts simulation jobs."""
import argparse,json,os,subprocess,sys,time
from pathlib import Path

SNAPSHOT=r'''
import json,subprocess,sys
from pathlib import Path
r=Path(sys.argv[1]); result={}
proc={int(s.split(None,2)[0]):s.split(None,2)[2] for s in subprocess.check_output(['ps','-eo','pid=,ppid=,args='],text=True).splitlines() if len(s.split(None,2))==3}
for name in ['neighbor_sweep_128k_demand_shared','neighbor_sweep_128k_scheduler_fixed','neighbor_sweep_128k_pipelined_latency','neighbor_sweep_128k_pipelined_crosscheck']:
 root=r/'example/out'/name; points={}
 for f in sorted(root.glob('g*/status.json')):
  v=json.loads(f.read_text());points[f.parent.name]={k:v.get(k) for k in ['state','execution_cycles','returncode','pid','child_pid']}
  points[f.parent.name]['runner_live']=v.get('pid') in proc
  if v['state']=='passed' and name!='neighbor_sweep_128k_demand_shared' and not (f.parent/'full-run-mbu.json').exists():
   c=subprocess.run([sys.executable,str(r/'scripts/extract_full_run_mbu.py'),'--point',str(f.parent)],capture_output=True,text=True,timeout=300)
   points[f.parent.name]['mbu_collection_returncode']=c.returncode
   if c.returncode:points[f.parent.name]['mbu_error']=c.stderr[-500:]
  if (f.parent/'full-run-mbu.json').exists():points[f.parent.name]['memory']=json.loads((f.parent/'full-run-mbu.json').read_text())
  logs=list(f.parent.glob('hwsim/dam/run-*/driver.log'))
  if logs and v['state']=='running':
   import re
   with logs[-1].open('rb') as h:h.seek(max(0,logs[-1].stat().st_size-8192));tail=h.read().decode(errors='replace')
   m=re.findall(r'DAM_PROGRESS cycle=(\d+).*?execution_cycles=(\d+)',tail)
   if m:points[f.parent.name]['current_execution_cycles']=int(m[-1][1])
 queues={}
 for filename in ['pipeline-queue.json','remote-launcher.json','queue.json']:
  f=root/filename
  if f.exists():
   q=json.loads(f.read_text());queues[filename]={k:q.get(k) for k in ['state','pid','child_pid','current_point','error']};queues[filename]['live']=q.get('pid') in proc
 result[name]={'points':points,'queues':queues}
print(json.dumps(result))
'''

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--remote',default='hossfeld@lagos.stanford.edu');p.add_argument('--socket',default='/tmp/codex-lagos-isca-padded.sock');p.add_argument('--remote-root',default='/home/hossfeld/codex-runs/chiplet-neighbor-sweep-20261013');p.add_argument('--interval',type=int,default=600);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 assert a.interval>=60
 root=Path(__file__).resolve().parents[1];a.output.mkdir(parents=True,exist_ok=True)
 lock=a.output/'monitor.pid';lock.write_text(str(os.getpid())+'\n')
 while True:
  start=time.monotonic();event={'time_unix':time.time(),'pid':os.getpid()}
  for host,cmd in [('local',[sys.executable,'-',str(root)]),('lagos',['ssh','-S',a.socket,'-o','BatchMode=yes','-o','ConnectTimeout=10',a.remote,'python3','-',a.remote_root])]:
   try:
    c=subprocess.run(cmd,input=SNAPSHOT,text=True,capture_output=True,timeout=600)
    event[host]=json.loads(c.stdout) if c.returncode==0 else {'error':c.stderr[-1000:]}
   except Exception as e:event[host]={'error':repr(e)}
  bandwidth=set();latency=set()
  for host in ['local','lagos']:
   for name,v in event[host].items():
    if not isinstance(v,dict):continue
    for point,s in v.get('points',{}).items():
     if s['state']!='passed':continue
     if name=='neighbor_sweep_128k_pipelined_latency':latency.add(point)
     elif name!='neighbor_sweep_128k_pipelined_crosscheck' and point.endswith('_lat1'):bandwidth.add(point)
  baseline=event['local'].get('neighbor_sweep_128k_pipelined_latency',{}).get('points',{}).get('g8_bw1-1_lat1',{})
  cross=event['lagos'].get('neighbor_sweep_128k_pipelined_crosscheck',{}).get('points',{}).get('g8_bw1-1_lat1',{})
  check='pending'
  if baseline.get('state')==cross.get('state')=='passed' and baseline.get('memory') and cross.get('memory'):
   check='passed' if (baseline['execution_cycles'],baseline['memory']['total_read_beats'])==(cross['execution_cycles'],cross['memory']['total_read_beats']) else 'mismatch'
  event.update(bandwidth_passed=len(bandwidth),pipelined_latency_passed=len(latency),cross_host_baseline=check,complete=len(bandwidth)==12 and len(latency)==5 and check=='passed')
  tmp=a.output/'latest.tmp';tmp.write_text(json.dumps(event,indent=2)+'\n');tmp.replace(a.output/'latest.json')
  with (a.output/'history.jsonl').open('a') as f:f.write(json.dumps(event)+'\n')
  print(json.dumps({k:event[k] for k in ['time_unix','bandwidth_passed','pipelined_latency_passed','complete']}),flush=True)
  if event['complete']:break
  time.sleep(max(1,a.interval-(time.monotonic()-start)))
if __name__=='__main__':main()
