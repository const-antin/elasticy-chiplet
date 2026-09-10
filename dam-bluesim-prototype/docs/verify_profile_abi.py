#!/usr/bin/env python3
"""Verify helper sizes and CFA stack rules match the measured baseline."""
from pathlib import Path
import re,subprocess,sys
base=Path.cwd()/'results/single-lane-n2-1l3xfyrm/model/node.so';new=Path(sys.argv[1])
names=['_ZN8WideDataaSERKS_','_ZN8WideDataC1ERKS_','_ZN8WideData15wop_extractWideEjjRS_']
def inspect(path):
 syms={}
 for line in subprocess.check_output(['nm','-S',str(path)],text=True).splitlines():
  f=line.split()
  if len(f)==4 and f[3] in names:syms[f[3]]=(int(f[0],16),int(f[1],16))
 frames=subprocess.check_output(['readelf','--debug-dump=frames-interp',str(path)],text=True)
 out={}
 for name,(addr,size) in syms.items():
  m=re.search(r'FDE[^\n]*pc='+f'{addr:016x}'+r'\.\.[^\n]*\n(.*?)(?=\n\n|\Z)',frames,re.S);assert m,name
  rows=[]
  for line in m.group(1).splitlines():
   f=line.split()
   if f and re.fullmatch('[0-9a-f]{16}',f[0]):rows.append((int(f[0],16)-addr,*f[1:]))
  out[name]=(size,rows)
 return out
assert inspect(base)==inspect(new)
print('PASS helper sizes and every CFA/register-unwind row match baseline')
