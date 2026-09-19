"""Reconstruct final data-router FIFOs from ICORD arrivals and departures."""
import argparse
from collections import defaultdict, deque
import json
from pathlib import Path
import re
p=argparse.ArgumentParser(); p.add_argument('run_dir',type=Path); p.add_argument('--out',type=Path,required=True); a=p.parse_args()
arr=re.compile(r'\[(\d+)\] ICORD ARRIVE credit=0 node=\((\d+),(\d+)\) dir=([TBLR]) sub=\d+ vc=(\d+) ej=(\d+) src=\((\d+),(\d+)\) dst=\((\d+),(\d+)\) fp=([0-9a-fA-F]+)')
inj=re.compile(r'\[(\d+)\] ICORD INJECT node=\((\d+),(\d+)\) vc=(\d+) ej=(\d+) dst=\((\d+),(\d+)\) fp=([0-9a-fA-F]+) msg=(.*)')
dep=re.compile(r'\[(\d+)\] ICORD DEPART credit=0 node=\((\d+),(\d+)\) sel=(\d+)')
events=[]; kinds=defaultdict(set)
def signature(f):return tuple(f[k] for k in ('sx','sy','dx','dy','vc','ej','fp'))
for log in a.run_dir.glob('chip_*.log'):
    for line in log.open(errors='replace'):
        m=arr.search(line)
        if m:
            t,x,y,d,vc,ej,sx,sy,dx,dy,fp=m.groups()
            f=dict(zip(('sx','sy','dx','dy','vc','ej'),map(int,(sx,sy,dx,dy,vc,ej))))
            f.update(fp=fp.lower(),arrival=int(t)//10)
            events.append((int(t),0,(int(x),int(y),{'T':0,'B':8,'L':16,'R':24}[d]+2*int(vc)),f));continue
        m=inj.search(line)
        if m:
            t,x,y,vc,ej,dx,dy,fp,msg=m.groups()
            f=dict(zip(('sx','sy','dx','dy','vc','ej'),map(int,(x,y,dx,dy,vc,ej))))
            f.update(fp=fp.lower(),arrival=int(t)//10)
            events.append((int(t),0,(int(x),int(y),32+int(vc)),f))
            tag=re.search(r'body: tagged (\w+)',msg)
            kinds[signature(f)].add(tag[1] if tag else '?');continue
        m=dep.search(line)
        if m:
            t,x,y,sel=map(int,m.groups()); events.append((t,1,(x,y,sel),None))
queues=defaultdict(deque); errors=[]
for t,op,k,f in sorted(events,key=lambda e:(e[0],e[1])):
    if op==0:queues[k].append(f)
    elif queues[k]:queues[k].popleft()
    else:errors.append({'time':t,'empty_dequeue':k})
report=[]
for k,q in sorted(queues.items()):
    if q:
        report.append({'router':k[:2],'selector':k[2],'flits':[{**f,'kind':'|'.join(sorted(kinds.get(signature(f),{'?'})))} for f in q]})
a.out.write_text(json.dumps({'errors':errors,'nonempty_fifos':report},indent=2)+'\n')
print('router FIFO reconstruction errors:',len(errors))
print('nonempty data-router FIFOs:',len(report))
for r in report:
    if any(f['kind']=='Tag_Response' for f in r['flits']): print(json.dumps(r))
