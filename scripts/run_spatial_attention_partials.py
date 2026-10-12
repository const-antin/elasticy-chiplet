#!/usr/bin/env python3
"""Run an encoded spatial_attention_partials fixture on regular-PMU Bluesim.

Requires OUT/step/spatial_attention_partials.pb and
OUT/hwsim/encoder/instructions.hex, compiled for the 8x8 grid with grid_n=4.
Uses mock tensor I/O, actual counter metadata, and the standard 20 local
connections per physical link. Requires exact m/l/O write counts and End
markers, plus successful hardware completion. This is a focused control
regression; the full GPT-OSS layer and numerical oracle are separate checks.
"""
import sys,os,json,re,math,shutil,hashlib,argparse
from pathlib import Path
from collections import Counter
root=Path(__file__).resolve().parents[1]
parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--out',type=Path,required=True,help='Compiled and encoded spatial_attention_partials output directory')
args=parser.parse_args();out=args.out.resolve();sys.path.insert(0,str(root/'scripts'))
import run_flow,dam_backend
from analyze_cross_sim_io import _AW_TRACE_RE
os.environ.update(DAM_PROGRESS='1',DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1')
encoded=out/'hwsim/encoder/instructions.hex';shutil.copy2(encoded,out/'step/instructions.hex.encoded')
expected={}
for line in (out/'hwsim/graph/PackedConfigs.bsv').read_text().splitlines():
 if 'direction: tagged Write' not in line:continue
 fid=int(re.search(r'file_path_id: (\d+)',line)[1]);shape=re.search(r'shape: vecFromListPad\((.*?), stride:',line)[1];dims=[int(n) for n in re.findall(r'Cons\((\d+),',shape)];expected[fid]=math.prod(n for n in dims if n)
assert sorted(expected.values())==[8,8,32]
print('EXPECTED_WRITES',expected,flush=True)
before=set((out/'hwsim/dam').glob('run-*'))
ok,log=dam_backend.run(out,run_flow.ChipletConfig(grid_x=8,grid_y=8,grid_n=4,separate=True),repo_root=root,max_cycles=50000,timeout_secs=1800,scalar_bits=1,opt_level=2,cache_memory=False)
runs=set((out/'hwsim/dam').glob('run-*'))-before;assert len(runs)==1;run=runs.pop();counts=Counter();ends=Counter();errors=[]
for p in run.glob('chip_*.log'):
 for line in p.open():
  if any(t in line for t in ['ERROR:','FAIL:','FATAL','Fatal:']):errors.append(line.strip())
  m=_AW_TRACE_RE.search(line)
  if not m:continue
  fid=int(m[2]);assert fid in expected
  if '[AW_END ' in line:ends[fid]+=1
  else:
   assert not ends[fid], 'data after End';counts[fid]+=1
passed=ok and not errors and dict(counts)==expected and dict(ends)=={k:1 for k in expected}
report=dict(passed=passed,scope='Focused regular-PMU control/transport regression, synthetic tensor data; not numerical proof or full-layer proof',run=str(run),expected=expected,observed=dict(counts),ends=dict(ends),errors=errors)
if (run/'report.json').exists():report['execution']=json.loads((run/'report.json').read_text())
(out/'hwsim/partial-state-audit.json').write_text(json.dumps(report,indent=2)+'\n');print('PARTIAL_STATE_RESULT',passed,counts,ends,flush=True)
sys.exit(0 if passed else 1)
