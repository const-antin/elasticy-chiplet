#!/usr/bin/env python3
import argparse,collections,json
from pathlib import Path
from analyze_traces import lines
from analyze_reader_events import EVENT,fields
p=argparse.ArgumentParser();p.add_argument('run',type=Path);p.add_argument('--start',type=int,default=20000);p.add_argument('--end',type=int,default=30000);p.add_argument('--file-id',type=int,action='append');a=p.parse_args();wanted=set(a.file_id or [104,120]);counts=collections.Counter();ids={}
logs=sorted((a.run/'sim').glob('chip_*.log*'))
assert len({str(p).removesuffix('.gz') for p in logs})==len(logs)
for path in logs:
 for line in lines(path):
  if '[READER_' not in line:continue
  for m in EVENT.finditer(line):
   f=fields(m[2]);inst=(str(path),f.get('instance'));kind=m[1]
   if kind=='READER_CONFIG':ids[inst]=f.get('file_path_id')
   fid=f.get('file_path_id',ids.get(inst))
   if fid not in wanted or not a.start<=f['CC']<a.end or f.get('end',0):continue
   if kind in ['READER_ISSUE','READER_RESPONSE','READER_OUTPUT']:counts[fid,kind]+=1
report=dict(window=[a.start,a.end],readers=[dict(file_id=fid,counts={k.removeprefix('READER_').lower():counts[fid,k] for k in ['READER_ISSUE','READER_RESPONSE','READER_OUTPUT']},rates={k.removeprefix('READER_').lower():counts[fid,k]/(a.end-a.start) for k in ['READER_ISSUE','READER_RESPONSE','READER_OUTPUT']}) for fid in sorted(wanted)])
(a.run/'reader-busy-window.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(report))
