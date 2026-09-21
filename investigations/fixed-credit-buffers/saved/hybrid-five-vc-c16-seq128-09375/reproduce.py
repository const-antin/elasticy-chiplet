#!/usr/bin/env python3
"""Reproduce the saved bounded benchmark using retained hybrid model/runtime."""
from pathlib import Path
import argparse,hashlib,json,os,shutil,subprocess,sys
HERE=Path(__file__).resolve().parent;ROOT=HERE.parents[3];STUDY=ROOT/'example/out/issue52-study'
ap=argparse.ArgumentParser(description=__doc__)
ap.add_argument('--out',type=Path,required=True)
ap.add_argument('--model',type=Path,default=STUDY/'hybrid-five-vc-native-profile')
ap.add_argument('--runtime',type=Path,default=STUDY/'hybrid-3533ff1a-runtime/release/elasticy-dam')
ap.add_argument('--allow-rebuilt-model',action='store_true',help='Explicitly permit different binary hashes after rebuilding the documented source/configuration.')
a=ap.parse_args();sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
for rel,digest in json.loads((HERE/'SHA256.json').read_text()).items():assert sha(HERE/rel)==digest,rel
recorded=json.loads((HERE/'provenance.json').read_text());manifest=json.loads((a.model/'model.json').read_text())
assert (manifest['transport_mode'],manifest['grid_n'],manifest['scalar_bits'],manifest['grid_x'],manifest['grid_y'])==(1,2,4,2,2)
if not a.allow_rebuilt_model:
 assert sha(a.model/'node.so')==recorded['model_sha256'],'Model hash differs; use the recorded model or explicitly permit a documented rebuild.'
 assert sha(a.runtime)==recorded['driver_sha256'],'Runtime hash differs.'
out=a.out.resolve();out.mkdir(parents=True,exist_ok=False);shutil.copytree(HERE/'data',out/'data')
for n in ['PackedConfigs.bsv','bluesim_channel_map.json']:shutil.copy2(HERE/n,out/'data'/n)
config=dict(recorded['config'],instructions=str(out/'data/instructions.hex'),data_dir=str(out/'data'),run_dir=str(out/'sim'),model=str(a.model.resolve()/'node'))
(out/'runtime.json').write_text(json.dumps(config,indent=2)+'\n')
with (out/'simulation.log').open('w') as log:r=subprocess.run([str(a.runtime.resolve()),'fabric',str(out/'runtime.json')],cwd=ROOT,env=dict(os.environ,DAM_MOCK_TENSOR_READS='1',DAM_MOCK_TENSOR_WRITES='1'),stdout=log,stderr=subprocess.STDOUT)
assert 'fabric did not complete within 18000 cycles' in (out/'simulation.log').read_text(),'Unexpected termination; inspect simulation.log'
subprocess.run([sys.executable,str(HERE/'reader_busy_window.py'),str(out),'--start','10000','--end','15000'],check=True)
measured=json.loads((out/'reader-busy-window.json').read_text());expected=json.loads((HERE/'reader-busy-window.json').read_text());assert measured==expected,(measured,expected)
print('PASS: exact saved busy-window counts reproduced. Deliberately capped; not full-job completion.')
