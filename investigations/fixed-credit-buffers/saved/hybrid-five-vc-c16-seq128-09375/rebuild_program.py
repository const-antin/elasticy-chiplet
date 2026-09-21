#!/usr/bin/env python3
"""Reconstruct exact winning BSV from frozen compiler output and audited deltas."""
from pathlib import Path
import argparse,hashlib,json,shutil,subprocess
here=Path(__file__).resolve().parent
ap=argparse.ArgumentParser(description=__doc__);ap.add_argument('--out',type=Path,required=True);a=ap.parse_args()
out=a.out.resolve();out.mkdir(parents=True,exist_ok=False);p=out/'PackedConfigs.bsv'
shutil.copy2(here/'program-history/compiler-PackedConfigs.bsv',p)
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
for step in json.loads((here/'program-history/steps.json').read_text()):
 assert sha(p)==step['before_sha256'],step
 if not step['empty']:subprocess.run(['patch','--batch','-p1','-i',str(here/'program-history'/step['patch'])],cwd=out,check=True)
 assert sha(p)==step['after_sha256'],step
assert p.read_bytes()==(here/'PackedConfigs.bsv').read_bytes()
shutil.copy2(here/'bluesim_channel_map.json',out/'bluesim_channel_map.json')
print('PASS: reconstructed exact saved BSV and copied matching channel map.')
