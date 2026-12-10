"""Regenerate the fixed reference trace ROM for UnifiedMetaExtendedRoutingTest.

This oracle follows the original standalone Parallelize/StepParallelize,
Deparallelize/StepDeparallelize, Broadcast and ExpandRef/RepeatRef loops.
It never imports or evaluates MetaControl or the shared engine.
Each row packs input index[7:0], source lane[9:8], stop[13:10],
tile stop[17:14], and End[18]. Address = case*256 + output lane*64 + q.
"""
from pathlib import Path
cases=[]
def add(cfg,lengths,outs): cases.append((cfg,lengths,outs))
def st(n,l=0): return (n+l)%4
def tst(n): return n%3
def rec(n,l,s=None,t=None): return (n,l,st(n,l) if s is None else s,tst(n) if t is None else t,False)
def end(l): return (0,l,0,0,True)
for pf in (3,4):
 o=[[] for _ in range(pf)]
 for n in range(23):
  col=n%5; row=(n//5)%3; lane=col%pf
  s=(tst(n)+2 if row==2 else 1) if col+pf>=5 else 0
  o[lane].append(rec(n,0,s))
 for x in o:x.append(end(0))
 add(f'tagged Tag_Parallelize ParallelizeConfig {{input_idx: 3, output_idx: ports, par_factor: {pf}, grid_rows: 3, grid_cols: 5}}',[23],o)
for pf in (3,4):
 o=[[] for _ in range(pf)];lane=0;hits=0
 for n in range(31):
  o[lane].append(rec(n,0))
  hits+=st(n)>=2
  if st(n)>=2 and hits>=lane+2: hits=0;lane=(lane+1)%pf
 for x in o:x.append(end(0))
 add(f'tagged Tag_StepParallelize StepParallelizeConfig {{input_idx: 3, output_idx: ports, par_factor: {pf}, rank: 2, switch_cycles: switches}}',[31],o)
for step in (False,True):
 for pf in (3,4):
  lens=[3,8,5,11][:pf];idx=[0]*pf;ended=set();lane=0;hits=0;out=[]
  while len(ended)<pf:
   while lane in ended:lane=(lane+1)%pf
   if idx[lane]==lens[lane]:
    ended.add(lane);last=lane;lane=(lane+1)%pf;hits=0;continue
   n=idx[lane];out.append(rec(n,lane,min(st(n,lane),2) if step else (st(n,lane) if lane==pf-1 else 0)));idx[lane]+=1
   if step:
    hits+=st(n,lane)>=2
    if st(n,lane)>=2 and hits>=lane+2: hits=0;lane=(lane+1)%pf
   else:lane=(lane+1)%pf
  out.append(end(last))
  cfg=f'tagged Tag_StepDeparallelize StepDeparallelizeConfig {{input_idx: ports, output_idx: 3, par_factor: {pf}, rank: 2, switch_cycles: switches}}' if step else 'tagged Tag_Deparallelize DeparallelizeConfig {input_idx: ports, output_idx: 3}'
  add(cfg,lens,[out])
for pf in (1,3,4):
 add('tagged Tag_Broadcast BroadcastConfig {input_idx: 3, output_idx: ports}',[12],[[rec(n,0) for n in range(12)]+[end(0)] for _ in range(pf)])
# Tile payload expansion, either data or reference ends first. A rank-2
# reference group has st=0,1,2,3; Expand advances at2 and3, Repeat only at3.
for skip in (False,True):
 for early in (0,1):
  lens=[2,13] if early==0 else [7,5]
  di=ri=0;out=[]
  while di<lens[0] and ri<lens[1]:
   rs=st(ri,1); consume=rs>2 if skip else rs>=2
   if not skip or rs>=2:out.append(rec(di,0,(st(di)+1 if consume else 0) if skip else rs))
   di+=consume;ri+=1
  # Shared-reference contract drains unmatched tails; the stream whose End
  # arrives last supplies terminal identity. Both input sources intentionally
  # use the same ID here, independently of their different payloads.
  out.append(end(0))
  op='RepeatRef' if skip else 'ExpandRef'
  add(f'tagged Tag_{op} {op}Config {{input_data: 3, input_ref: 1, output_idx: 2, rank: 2}}',lens,[out])

words = [0] * 4096
for case, (_, _, outputs) in enumerate(cases):
    for lane, trace in enumerate(outputs):
        for q, (n, source, stop, tile_stop, terminal) in enumerate(trace):
            words[case * 256 + lane * 64 + q] = (n | source << 8 | stop << 10 |
                                                tile_stop << 14 | terminal << 18)
Path(__file__).with_name("UnifiedMetaExtendedRoutingExpected.mem").write_text(
    "".join(f"{word:06x}\n" for word in words)
)
