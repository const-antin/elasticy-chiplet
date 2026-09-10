#!/usr/bin/env python3
"""Explain the remaining conservative attribution bucket by operation family."""
import json,re,sys,subprocess
from collections import Counter
from pathlib import Path
root=Path(sys.argv[1]);tot=json.loads((root/'subsystems.json').read_text())['total_samples'];counts=Counter();examples={}
manifest=json.loads((root/'summary.json').read_text())
model=next(p for p in manifest['artifact_sha256'] if p.endswith('/node.so'))
plt_ranges=[]
for line in subprocess.check_output(['readelf','-SW',model],text=True).splitlines():
 m=re.search(r'\]\s+(\.plt(?:\.got)?)\s+PROGBITS\s+([0-9a-f]+)\s+[0-9a-f]+\s+([0-9a-f]+)',line)
 if m:lo=int(m[2],16);plt_ranges.append((lo,lo+int(m[3],16)))
assert plt_ranges
def classify(s):
 if s.startswith('<unresolved+0x'):
  address=int(s.split('0x')[1].split('>')[0],16)
  if any(lo <= address < hi for lo,hi in plt_ranges):return 'Model linkage stubs (PLT)'
 if s=='?' or '<unresolved' in s:return 'Unresolved symbol or source location'
 if 'handshake' in s.lower() or 'Handshake' in s:return 'Handshake logic and response state'
 if 'FIFOF' in s or re.search(r'fifo|FIFO',s):return 'FIFO adapters and other FIFO state'
 if '::RL_io1_' in s or re.search(r'MOD_mk(?:AR_|AW_|KvCache|SelectGen|MetaDataGen)',s):return 'IO readers/writers and wrapper'
 if 'MOD_RegFile' in s or 'MOD_BRAM' in s:return 'Register-file/BRAM primitives'
 if 'Reconfigurable' in s or 'ModernHeteroSystem' in s or 'ChannelMessageRouter' in s:return 'Group/system forwarding and control'
 if 'WideData' in s or s.startswith(('alloc_mem','free_mem','write_undet')):return 'Remaining wide-value/allocation helpers'
 if s.startswith(('libc','libtcl','bluetcl','libstdc','ld-','libm','stackfix','[vdso]')):return 'Host libraries and Tcl startup/IO'
 if s.startswith(('bk_','node_','schedule_','run_','Module','MODEL','MOD_mkDamNode','vcd_','get_','init_','do_','delete_','copy_','EventQueue','bs_','ArgList','format','priority_','new_MODEL','stop_','parse_')):return 'Bluesim runtime, timing, bridge and startup'
 return 'Other small methods/statements'
for e in json.loads((root/'unassigned-methods.json').read_text()):
 k=classify(e['name']);counts[k]+=e['samples'];examples.setdefault(k,[]).append(e)
# Mirror the source grouping precedence exactly to select previously unassigned statements.
for e in json.loads((root/'schedule-lines.json').read_text())['lines']:
 s=e['text']
 if any(x in s for x in ['INST_vc_interconnect','INST_neighbor_interconnect','_bridges_','internal_fifos_','handshake_input_fifos_','scheduler']):continue
 if re.search(r'(?:INST|DEF)_(?:mu[123]|pmu1|(?:cu|mmu)1)_',s):continue
 k=classify(s);counts[k]+=e['samples']
expected=next(e['samples'] for e in json.loads((root/'subsystems.json').read_text())['groups'] if e['group']=='Other/unattributed')
missing=expected-sum(counts.values());assert 0<=missing<=10
counts['Early helper samples without caller']+=missing
result=dict(total_samples=tot,remainder_percent=100*expected/tot,groups=[dict(group=k,samples=v,percent_cpu=100*v/tot) for k,v in counts.most_common()],examples={k:v[:5] for k,v in examples.items()})
(root/'remainder.json').write_text(json.dumps(result,indent=2));print(json.dumps(result['groups'],indent=2))
