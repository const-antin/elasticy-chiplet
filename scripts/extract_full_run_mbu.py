#!/usr/bin/env python3
"""Count external read credits over an audited layer's entire execution."""
import argparse,collections,json,re,subprocess
from pathlib import Path

def extract(point):
 status=json.loads((point/'status.json').read_text());assert status['state']=='passed'
 audit=json.loads((point/'hwsim/output-completion-audit.json').read_text());assert audit['passed']
 runs=list((point/'hwsim/dam').glob('run-*/report.json'));assert len(runs)==1
 rp=runs[0];report=json.loads(rp.read_text());assert report['execution_cycles']==status['execution_cycles']==audit['layer']['execution_cycles']
 logs=sorted(rp.parent.glob('chip_*.log'));assert len(logs)==report['grid'][0]*report['grid'][1]
 start,end=report['start_cycle'],report['global_done_cycle'];bits=collections.Counter();outside=0;first=last=None
 proc=subprocess.Popen(['rg','--no-filename','AR_TRACE',*[str(f) for f in logs]],stdout=subprocess.PIPE,text=True)
 for line in proc.stdout:
  m=re.search(r'CC:(\d+).*bits:(\d+)',line)
  if not m:raise ValueError(f'Unrecognized external read trace: {line[:200]}')
  t,b=map(int,m.groups())
  if start<=t<=end:
   bits[b]+=1;first=t if first is None else min(first,t);last=t if last is None else max(last,t)
  else:outside+=1
 assert proc.wait()==0 and sum(bits.values())>0
 chips=report['grid'][0]*report['grid'][1];cycles=report['execution_cycles'];total=sum(bits.values())
 return dict(id=point.name,run=rp.parent.name,execution_cycles=cycles,chiplets=chips,
             read_beats_by_bits=dict(bits),total_read_beats=total,outside_execution_reads=outside,
             first_read=first,last_read=last,read_beats_per_cycle=total/cycles,
             full_execution_read_utilization=total/(cycles*chips),
             definition='External read credits / (execution cycles * chiplets * 1 credit/cycle/chiplet); includes metadata/padding and execution gaps; excludes configuration and quiet tail. Synthetic-payload timing, not byte-accurate HBM utilization.')

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--point',type=Path,required=True);p.add_argument('--output',type=Path);a=p.parse_args()
 result=extract(a.point);dest=a.output or a.point/'full-run-mbu.json';tmp=dest.with_suffix('.tmp');tmp.write_text(json.dumps(result,indent=2)+'\n');tmp.replace(dest);print(json.dumps(result))
if __name__=='__main__':main()
