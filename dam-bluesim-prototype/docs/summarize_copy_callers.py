#!/usr/bin/env python3
"""Attribute sampled leaf WideData copies by direct caller and destination width."""
from bisect import bisect_right
from collections import Counter
import json
from pathlib import Path
import struct
import sys
from summarize_worker_cpu import symbols

root = Path(sys.argv[1])
record_kind = sys.argv[2] if len(sys.argv)>2 else 'copies'
assert record_kind in ('copies','helpers')
results = []
for run in json.loads((root/'samples.json').read_text()):
    if run['interval_us'] <= 0: continue
    counts = Counter(); widths = Counter(); sites = Counter(); total = 0
    directory = Path(run['run_dir'])/'cpu'
    for node in run['nodes']:
        pid = node['pid']; maps = []
        for line in (directory/f'{pid}.maps').read_text().splitlines():
            fields = line.split(None, 5)
            if len(fields) < 6 or 'x' not in fields[1]: continue
            lo, hi = (int(x,16) for x in fields[0].split('-'))
            maps.append((lo,hi,int(fields[2],16),fields[5]))
        starts = [m[0] for m in maps]
        raw = (directory/f'{pid}.{record_kind}').read_bytes()
        assert len(raw) == node['samples']*16
        total += node['samples']
        for caller, words, _ in struct.iter_unpack('<QII', raw):
            if not caller: continue
            pc = caller - 1
            index = bisect_right(starts,pc)-1
            assert index >= 0 and pc < maps[index][1]
            lo,hi,offset,path = maps[index]
            addresses,syms,delta = symbols(path)
            address = pc-lo+offset+delta
            index = bisect_right(addresses,address)-1
            base,size,name = syms[index]
            if index < 0 or not size or address >= base+size:
                name=f'<unresolved+0x{address:x}>'
            counts[name] += 1; widths[words] += 1
            sites[(name, hex(address+1), words)] += 1
    copies = sum(counts.values())
    def entry(name,n): return dict(name=name,samples=n,percent_worker_cpu=100*n/total,percent_copy_cpu=100*n/copies)
    result = dict(interval_us=run['interval_us'],repetition=run['repetition'],total_samples=total,copy_samples=copies,
                  callers=[entry(k,v) for k,v in counts.most_common()],widths=[entry(k,v) for k,v in widths.most_common()],
                  sites=[entry(k,v) for k,v in sites.most_common()])
    results.append(result)
    print(json.dumps({k:result[k] for k in ('interval_us','repetition','total_samples','copy_samples')},indent=2))
    print(json.dumps(result['callers'][:15],indent=2))
    print(json.dumps(result['widths'][:12],indent=2))
(root/('copy-summary.json' if record_kind=='copies' else 'helper-summary.json')).write_text(json.dumps(results,indent=2))
