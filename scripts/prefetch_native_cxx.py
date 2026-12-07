#!/usr/bin/env python3
"""Speed up only the two huge generated Grid2 sources; preserve hardware cycles."""
import hashlib,json,os,sys
from pathlib import Path
args=sys.argv[1:]
src=next((Path(a) for a in args if a.endswith('.cxx')),None)
if src and '-c' in args and src.name in {'mkIOPrefetchGrid2CapacityTest.cxx','model_mkIOPrefetchGrid2CapacityTest.cxx'}:
    args=[a for a in args if a not in {'-O0','-O1','-O2','-O3'}]+['-O0']
    if sys.platform=='darwin':args+=['-mllvm','-enable-cse-in-irtranslator=false','-mllvm','-enable-cse-in-legalizer=false']
    record={'source_sha256':hashlib.sha256(src.read_bytes()).hexdigest(),'argv':[os.environ['IO_PREFETCH_REAL_CXX'],*args]}
    (src.parent/(src.stem+'-native-flags.json')).write_text(json.dumps(record,indent=2)+'\n')
os.execv(os.environ['IO_PREFETCH_REAL_CXX'],[os.environ['IO_PREFETCH_REAL_CXX'],*args])
