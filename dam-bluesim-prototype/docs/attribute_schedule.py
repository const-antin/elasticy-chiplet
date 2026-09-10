#!/usr/bin/env python3
"""Resolve schedule self samples and copy callers using identical debug objects."""
from bisect import bisect_right
from collections import Counter,defaultdict
from functools import lru_cache
import json
from pathlib import Path
import re
import struct
import subprocess
import sys
from summarize_worker_cpu import symbols
root=Path(sys.argv[1]); hits=defaultdict(Counter); total=0
for run in json.loads((root/'samples.json').read_text()):
    if run['interval_us']<=0: continue
    directory=Path(run['run_dir'])/'cpu'
    for node in run['nodes']:
        pid=node['pid']; maps=[]
        for line in (directory/f'{pid}.maps').read_text().splitlines():
            f=line.split(None,5)
            if len(f)<6 or 'x' not in f[1]: continue
            lo,hi=(int(x,16) for x in f[0].split('-')); maps.append((lo,hi,int(f[2],16),f[5]))
        starts=[m[0] for m in maps]
        def resolve(pc):
            i=bisect_right(starts,pc)-1
            if i<0 or pc>=maps[i][1]: return None
            lo,hi,off,path=maps[i]; addresses,syms,delta=symbols(path)
            addr=pc-lo+off+delta; j=bisect_right(addresses,addr)-1
            if j<0: return None
            base,size,name=syms[j]
            if addr>=base+size or not name.startswith('schedule_part_'): return None
            return name.split('(')[0],addr-base
        raw=(directory/f'{pid}.samples').read_bytes(); total+=node['samples']
        for pc,_,_ in struct.iter_unpack('<QII',raw[16:]):
            result=resolve(pc)
            if result: hits[result[0]][('self',result[1])]+=1
        for pc,_,_ in struct.iter_unpack('<QII',(directory/f'{pid}.copies').read_bytes()):
            if pc:
                result=resolve(pc-1)
                if result: hits[result[0]][('copy',result[1])]+=1
        helper_file=directory/f'{pid}.helpers'
        if helper_file.exists():
            for pc,kind,_ in struct.iter_unpack('<QII',helper_file.read_bytes()):
                if pc:
                    result=resolve(pc-1)
                    if result: hits[result[0]][('extract' if kind==1 else 'construct',result[1])]+=1
lines=Counter(); unresolved=0
for part,counts in hits.items():
    obj=root/'debug'/f'{part}.o'
    addresses,syms,_=symbols(str(obj)); base,_,_=next(s for s in syms if s[2].startswith(part+'('))
    keys=list(counts)
    output=subprocess.run(['llvm-addr2line-14','-a','-i','-e',str(obj)],input='\n'.join(hex(base+off) for kind,off in keys)+'\n',capture_output=True,text=True,check=True).stdout.splitlines()
    stacks=[]
    for location in output:
        if location.startswith('0x'): stacks.append([])
        else: stacks[-1].append(location)
    assert len(stacks)==len(keys)
    for key,stack in zip(keys,stacks):
        location=next((line for line in reversed(stack) if 'schedule_part_' in line),stack[-1])
        path,line=location.rsplit(':',1)
        line=int(line)
        if not line: unresolved+=counts[key]
        lines[(key[0],path,line)]+=counts[key]
@lru_cache(None)
def source(path): return Path(path).read_text().splitlines()
entries=[]
for (kind,path,line),n in lines.most_common():
    entries.append(dict(kind=kind,path=path,line=line,text=source(path)[line-1] if line else '?',samples=n,percent_cpu=100*n/total))
(root/'schedule-lines.json').write_text(json.dumps(dict(total_samples=total,unresolved_samples=unresolved,lines=entries),indent=2))
for kind in ['self','copy']:
    print(kind)
    for e in [e for e in entries if e['kind']==kind][:25]: print(json.dumps(e))
