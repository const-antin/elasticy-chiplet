"""Analyze and optimize placement of the output cone, preserving packed operators."""
import argparse, collections, json, math, random, re
from pathlib import Path

def read(path):
 text=path.read_text(); blocks={}
 for m in re.finditer(r'(Reconfigurable\w+)_Config config_(\d+) = .*?\{\n(.*?)\n \};',text,re.S):
  kind,g,b=m.groups(); xy=re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)',b)
  blocks[int(g)]=dict(kind=kind,body=b,pos=tuple(map(int,xy.groups())))
 pos={g:b['pos'] for g,b in blocks.items()}; owner={xy:g for g,xy in pos.items()}; incoming={}
 for g,b in blocks.items():
  line=next(l for l in b['body'].splitlines() if 'targets:' in l)
  targets=re.findall(r'tagged Valid TargetLoc\{ gpid: GlobalPortID\{ sid: StreamID\{.*?\}, pid: (\d+) \}, location: Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\) \} \}|(tagged Invalid)',line)
  for port,(ip,x,y,invalid) in enumerate(targets[:4]):
   if not invalid: incoming[(owner[(int(x),int(y))],int(ip))]=(g,port)
 return text,blocks,pos,incoming

def dependencies(b,port):
 live={port}
 for line in reversed(b['body'].splitlines()):
  if 'tagged Valid (tagged Tag_' not in line:continue
  o=re.search(r'output_idx: (\d+)',line)
  if not o or int(o[1]) not in live:continue
  ins=re.search(r'input_idx: (.*?), output_idx:',line)
  if not ins:raise ValueError(line)
  v=ins[1]; ports=list(map(int,re.findall(r'Cons\((\d+),',v))) if 'Cons' in v else [int(v)]
  live.remove(int(o[1]));live.update(ports)
 return live

def cones(blocks,incoming):
 merge=next(g for g,b in blocks.items() if 'Tag_StepDeparallelize' in b['body'])
 result=[]
 for ip in range(4):
  edges=set(); todo=[(merge,ip)];seen=set()
  while todo:
   dst,port=todo.pop()
   if (dst,port) in seen:continue
   seen.add((dst,port));src,op=incoming[(dst,port)];edges.add((src,op,dst,port))
   if 'MATMUL' not in blocks[src]['kind']:
    todo.extend((src,i) for i in dependencies(blocks[src],op))
  assert len({s for s,_,_,_ in edges if 'MATMUL' in blocks[s]['kind']})==4
  result.append(sorted(edges))
 return merge,result

def route(a,b):
 while a[0]!=b[0]:
  c=(a[0]+(1 if b[0]>a[0] else -1),a[1]);yield a,c;a=c
 while a[1]!=b[1]:
  c=(a[0],a[1]+(1 if b[1]>a[1] else -1));yield a,c;a=c

def metrics(pos,cs):
 branches=[]
 for edges in cs:
  loads=collections.defaultdict(list)
  for s,op,d,ip in edges:
   for link in route(pos[s],pos[d]):loads[link].append((s,op,d,ip))
  peak=max(map(len,loads.values()),default=0)
  branches.append(dict(max_link_load=peak,hops=sum(map(len,loads.values())),hot_links=[dict(link=k,streams=v) for k,v in loads.items() if len(v)==peak]))
 return branches

def main():
 p=argparse.ArgumentParser();p.add_argument('config',type=Path);p.add_argument('--output',type=Path);p.add_argument('--report',type=Path,required=True);a=p.parse_args()
 text,blocks,pos,incoming=read(a.config);merge,cs=cones(blocks,incoming);before=metrics(pos,cs)
 original=pos.copy()
 if a.output:
  # Moving an output group exchanges it with a same-template group. This keeps
  # every legal occupied location and all operators unchanged.
  cone_nodes={s for es in cs for s,_,_,_ in es}|{merge}
  movable=sorted(cone_nodes)
  peers={g:[h for h in blocks if h!=g and blocks[h]['kind']==blocks[g]['kind']] for g in movable}
  # Favor link-disjoint reduction routes; retain a wirelength tiebreaker.
  def score(ps):
   m=metrics(ps,cs)
   return sum(v['max_link_load'] for v in m)*1000+sum(v['hops'] for v in m)
  best=pos.copy();bestscore=score(pos);rng=random.Random(68)
  for restart in range(8):
   cur=best.copy() if restart else original.copy();cost=score(cur)
   for it in range(10000):
    g=rng.choice(movable)
    if not peers[g]:continue
    h=rng.choice(peers[g]);cur[g],cur[h]=cur[h],cur[g];new=score(cur)
    temp= max(.1,100*(1-it/10000)**3)
    if new<=cost or rng.random()<math.exp(min(0,(cost-new)/temp)):cost=new
    else:cur[g],cur[h]=cur[h],cur[g]
    if cost<bestscore:bestscore=cost;best=cur.copy()
  pos=best
  mapping={original[g]:pos[g] for g in blocks}
  def sub(m):
   x,y=mapping[(int(m[1]),int(m[2]))]
   return f'Location{{ x: fromInteger({x}), y: fromInteger({y})'
  updated=re.sub(r'Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)',sub,text)
  a.output.parent.mkdir(parents=True,exist_ok=True);a.output.write_text(updated)
  _,bb,pp,ii=read(a.output);assert pp==pos and ii==incoming
  assert cones(bb,ii)==(merge,cs)
 report=dict(merge_group=merge,cones=cs,before=before,after=metrics(pos,cs),original_positions=original,positions=pos,changed_groups=[g for g in pos if pos[g]!=original[g]])
 a.report.write_text(json.dumps(report,indent=2)+'\n')
 print(json.dumps({k:report[k] for k in ['before','after','changed_groups']},indent=2))
if __name__=='__main__':main()
