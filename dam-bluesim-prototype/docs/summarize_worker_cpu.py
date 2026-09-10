#!/usr/bin/env python3
"""Symbolize CPU-sampler PCs against the unchanged local ELF binaries on Lagos."""
from bisect import bisect_right
from collections import Counter
from functools import lru_cache
import json
from pathlib import Path
import struct
import subprocess
import sys


@lru_cache(None)
def symbols(path):
    p=Path(path)
    if not p.is_file(): return ([],[],0)
    with p.open('rb') as f:
        header=f.read(64)
        if header[:5]!=b'\x7fELF\x02': return ([],[],0)
        phoff=struct.unpack_from('<Q',header,32)[0]
        entsize,num=struct.unpack_from('<HH',header,54)
        delta=0
        for i in range(num):
            f.seek(phoff+i*entsize); ph=f.read(entsize)
            if struct.unpack_from('<I',ph)[0]==1:
                offset,vaddr=struct.unpack_from('<QQ',ph,8)
                delta=vaddr-offset; break
    found=[]
    for dynamic in [False,True]:
        cmd=['nm','-n','-S','--defined-only','-C',*(['-D'] if dynamic else []),path]
        text=subprocess.run(cmd,text=True,capture_output=True,check=True).stdout
        for line in text.splitlines():
            fields=line.split(None,3)
            if len(fields)==4 and fields[2] in 'tTwWiI':
                found.append((int(fields[0],16),int(fields[1],16),fields[3]))
        if found: break
    found.sort()
    return ([x[0] for x in found],found,delta)


def main():
    root=Path(sys.argv[1])
    runs=json.loads((root/'samples.json').read_text())
    results=[]
    for run in runs:
        if run['interval_us'] <= 0: continue
        funcs=Counter(); libs=Counter(); groups=Counter(); threads=Counter()
        directory=Path(run['run_dir'])/'cpu'
        for node in run['nodes']:
            pid=node['pid']; maps=[]
            for line in (directory/f'{pid}.maps').read_text().splitlines():
                fields=line.split(None,5)
                if len(fields)<6 or 'x' not in fields[1]: continue
                lo,hi=[int(x,16) for x in fields[0].split('-')]
                maps.append((lo,hi,int(fields[2],16),fields[5]))
            starts=[m[0] for m in maps]
            raw=(directory/f'{pid}.samples').read_bytes()
            for pc,tid,_ in struct.iter_unpack('<QII',raw[16:]):
                if not pc: continue
                threads['main' if tid==pid else 'worker']+=1
                index=bisect_right(starts,pc)-1
                if index<0 or pc>=maps[index][1]:
                    funcs['unmapped']+=1; libs['unmapped']+=1; groups['unmapped']+=1; continue
                lo,hi,offset,path=maps[index]
                addresses,syms,delta=symbols(path)
                address=pc-lo+offset+delta
                index=bisect_right(addresses,address)-1
                name=f'<unresolved+0x{address:x}>'
                if index>=0:
                    base,size,symbol=syms[index]
                    if size and address<base+size: name=symbol
                lib=Path(path).name
                funcs[lib+': '+name]+=1; libs[lib]+=1
                group=name.split('::',1)[0] if name.startswith('MOD_') else name.split('(',1)[0]
                if group.startswith('schedule_part_'): group='schedule_part_*'
                if group.startswith('<unresolved'): group='<unresolved>'
                groups[lib+': '+group]+=1
        total=sum(funcs.values())
        def ranked(c):
            return [dict(name=k,samples=v,percent=100*v/total) for k,v in c.most_common()]
        result=dict(interval_us=run['interval_us'],repetition=run['repetition'],wall_seconds=run['wall_seconds'],
                    total_samples=total, thread_samples=dict(threads),
                    effective_cpu_us_per_sample=sum(n['cpu_seconds'] for n in run['nodes'])*1e6/total,
                    libraries=ranked(libs),groups=ranked(groups),functions=ranked(funcs))
        results.append(result)
        print(json.dumps({k:result[k] for k in ['interval_us','repetition','total_samples','thread_samples','effective_cpu_us_per_sample']},indent=2))
        print(json.dumps(result['groups'][:15],indent=2))
        print(json.dumps(result['functions'][:15],indent=2))
    (root/'symbol-summary.json').write_text(json.dumps(results,indent=2))


if __name__=='__main__': main()
