#!/usr/bin/env python3
"""Conservative, non-overlapping attribution; shared helpers remain unassigned."""
import json,re,sys
from collections import Counter
from pathlib import Path
root=Path(sys.argv[1]); skipped_helpers=0; captured_helpers=0; total=0; methods=Counter(); buckets=Counter()
has_helpers=(root/'helper-summary.json').exists()
shared_meta='--shared-meta' in sys.argv
meta=set('Broadcast Counter ExpandRef Flatten Partition Printer Promote PromoteOuter Reassemble RepeatStatic RepeatRef Reshape AccumRetile Rotate TiledReshape TiledRetileStreamify ParallelSync Parallelize Deparallelize EagerMerge FilterLastTile StepParallelize StepDeparallelize RowWiseAppend ColWiseAppend Select Filter TakeLast'.split())
if shared_meta: meta.difference_update({'AccumRetile','RowWiseAppend','ColWiseAppend','TiledRetileStreamify'}); meta.add('UnifiedMeta')
for run in json.loads((root/'symbol-summary.json').read_text()):
 total+=run['total_samples']
 for e in run['functions']:
  name=e['name'].removeprefix('node.so: ')
  if name.startswith(('schedule_part_','WideData::operator=')):continue
  if has_helpers and name in ('WideData::wop_extractWide(unsigned int, unsigned int, WideData&)', 'WideData::WideData(WideData const&)'):
   skipped_helpers+=e['samples']; continue
  methods[name]+=e['samples']
for run in json.loads((root/'copy-summary.json').read_text()):
 for e in run['callers']:
  if not e['name'].startswith('schedule_part_'): methods[e['name']]+=e['samples']
if has_helpers:
 for run in json.loads((root/'helper-summary.json').read_text()):
  captured_helpers+=run['copy_samples']
  for e in run['callers']:
   if not e['name'].startswith('schedule_part_'): methods[e['name']]+=e['samples']
for e in json.loads((root/'schedule-groups.json').read_text()): buckets[e['group']]+=e['samples']
unassigned=Counter()
for n,v in methods.items():
 cls=n.split('::')[0].removeprefix('MOD_mk')
 if shared_meta and cls in {'AccumRetile','RowWiseAppend','ColWiseAppend','TiledRetileStreamify'}:g='Compute engines'
 elif cls in meta or re.search(r'::(?:RL|METH)_mu[123]_',n):g='Meta units'
 elif cls.startswith(('VCInterconnect','VCChannel','VCCredit')):g='VC interconnect'
 elif cls.startswith('NeighborInterconnect'):g='Neighbor interconnect'
 elif re.search(r'::(?:RL|METH)_pmu1_',n) or cls.startswith(('PMUOnChip','PMUOffChip','PMUVP')):g='PMU memory engine'
 elif re.search(r'::(?:RL|METH)_(?:cu|mmu)[12]_',n):g='Compute engines'
 elif 'Scheduler' in cls:g='Schedulers'
 else:g='Other/unattributed'
 buckets[g]+=v
 if g=="Other/unattributed": unassigned[n]+=v
if has_helpers:
 assert 0<=skipped_helpers-captured_helpers<=10
 buckets['Other/unattributed']+=skipped_helpers-captured_helpers
assert sum(buckets.values())==total,(sum(buckets.values()),total)
result=dict(total_samples=total,attribution='Direct methods plus schedule and sampled assignment/extraction/constructor callers; unsupported helpers and unresolved samples stay unassigned',groups=[dict(group=k,samples=v,percent_cpu=100*v/total) for k,v in buckets.most_common()])
(root/'subsystems.json').write_text(json.dumps(result,indent=2)); print(json.dumps(result,indent=2))

(root/'unassigned-methods.json').write_text(json.dumps([dict(name=k,samples=v,percent_cpu=100*v/total) for k,v in unassigned.most_common()],indent=2))
