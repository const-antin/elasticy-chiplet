#!/usr/bin/env python3
"""Fingerprint BSC method schedules at the three changed resource-cell boundaries.

Compile test/RTLFreezeArithmetic/ReductionBoundaryProbe.bsv with -show-method-bvi,
using the successful full-build .bo cache (without -u), then pass its Verilog
output directory here. These fingerprints let later updates check whether the
old system-level BSC caller can retain its method-ordering assumptions. Matching
ports alone is not enough. Internal numerical/stream behavior still needs tests.
"""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'rtl'))
from build import source_manifest
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--probes',type=Path,required=True)
parser.add_argument('--output',type=Path,default=ROOT/'rtl/cell-contracts.json')
parser.add_argument('--compare',type=Path,help='Compare with an earlier captured contract before reusing its caller RTL')
args=parser.parse_args()
contracts={}
for suffix,cell in [('CU','mkFreezeCUCell'),('MMU','mkFreezeMMUCell'),('PMU','mkFreezePMUCellBypass')]:
 source=(args.probes/('mkReductionBoundary'+suffix+'.v')).read_text()
 bvi=source.split('// BVI format method schedule info:',1)[1]
 bvi='\n'.join(line.removeprefix('//').strip() for line in bvi.splitlines())
 statements=re.findall(r'schedule\s+(\w+)\s+(CF|SB|SBR|C|ME)\s*\((.*?)\)\s*;',bvi,re.S)
 assert len(statements)==len(re.findall(r'\bschedule\s',bvi)) and statements,cell
 pairs=sorted({(left,right,relation) for left,relation,rights in statements for right in re.findall(r'\w+',rights)})
 header=source.split('// Ports:',1)[1].split('\nmodule ',1)[0]
 header='\n'.join(' '.join(line.removeprefix('//').split()) for line in header.splitlines() if line.startswith('//'))
 contracts[cell]={'method_pair_relations':len(pairs),
  'method_schedule_sha256':hashlib.sha256(json.dumps(pairs,separators=(',',':')).encode()).hexdigest(),
  'ports_and_combinational_dependencies_sha256':hashlib.sha256(header.encode()).hexdigest()}
if args.compare:
 old=json.loads(args.compare.read_text())['contracts']
 assert old==contracts,'Boundary contract changed; recompile callers or examine the changed method assumptions'
sources=source_manifest([ROOT/'src/System/RTLFreezeTop.bsv'])
report={'status':'captured','compiler':subprocess.check_output(['bsc','-v'],text=True).strip(),
 'contracts':contracts,'workspace_source_manifest_sha256_at_capture':hashlib.sha256(json.dumps(sources,sort_keys=True).encode()).hexdigest(),
 'probe_source_sha256':hashlib.sha256((ROOT/'test/RTLFreezeArithmetic/ReductionBoundaryProbe.bsv').read_bytes()).hexdigest(),
 'scope':'External ports, combinational dependency reports, and BSC method conflict/order relations; not numerical equivalence',
 'baseline_comparison':'matched' if args.compare else 'not requested; this capture can serve as a baseline for later comparisons'}
args.output.write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report,indent=2))
