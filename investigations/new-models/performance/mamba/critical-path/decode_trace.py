#!/usr/bin/env python3
"""Decode UnifiedMeta Select progress in unmodified cached-model Tcl samples.
MetaState width677 and field offsets are validated against generated C++.
Samples describe state after each step; missing combinational acknowledgments
prevent attributing every stalled cycle solely from these registers.
"""
import argparse,json,re
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__);p.add_argument('trace',type=Path);p.add_argument('--output',type=Path);a=p.parse_args()
selected={(3,9):('mu2',0),(5,0):('mu3',1),(0,3):('mu2',2),(7,9):('mu3',3)}
def value(s):
 s=s.strip('{}');m=re.fullmatch(r"\d+'([hbd])([0-9a-fA-F]+)",s)
 return int(m[2],{'h':16,'b':2,'d':10}[m[1]]) if m else int(s,0)
def decode(x):
 r=[(x>>(421+32*i))&0xffffffff for i in range(8)]
 return dict(step=r[0],trip_count=r[1],out_context=r[2],feedback_context=r[3],linear_index=r[4],locked=(x>>29)&1,ended=(x>>33)&15,discard_mask=hex((x>>37)&((1<<256)-1)))
rows=[]
for f in sorted(a.trace.glob('chip-*.tsv')):
 names=[];vals=[];first=True
 for line in f.read_text().splitlines(keepends=True):
  if not line.endswith("\n"):continue
  if line.startswith('# names '):names=line[8:].split();continue
  if not line.strip():continue
  time,raw=line.split('\t',1);tokens=raw.split()
  if first:vals=tokens;first=False
  else:
   for k in range(0,len(tokens),2):vals[int(tokens[k])]=tokens[k+1]
  assert len(vals)==len(names),(f,len(vals),len(names))
  data=dict(zip(names,vals))
  for name,loc in data.items():
   if not re.fullmatch(r'io_units_\d+\.relocated_location',name):continue
   v=value(loc);xy=((v>>6)&63,v&63)
   if not v>>12 or xy not in selected:continue
   mu,lane=selected[xy];unit=name.split('.')[0];key=f'{unit}.{mu}_datapath_state'
   if key not in data:continue
   instruction=value(data[f'{unit}.{mu}_datapath_instruction'])
   if (instruction>>306)&15 != 8:continue
   state=decode(value(data[key]));feedback_port=0 if lane in (0,2) else 1
   fifo=value(data[f'{unit}.input_fifos_{feedback_port}_rv']);state['feedback_fifo_valid']=(fifo>>296)&1
   state['feedback_fifo_bits']=hex(fifo)
   rows.append(dict(cycle=int(time)//10,lane=lane,chip=f.stem,unit=unit,xy=xy,configured=value(data[f'{unit}.{mu}_datapath_configured']),**state))
out={'assumptions':__doc__,'samples':rows};text=json.dumps(out,indent=2)+'\n'
if a.output:a.output.write_text(text)
else:print(text,end='')
