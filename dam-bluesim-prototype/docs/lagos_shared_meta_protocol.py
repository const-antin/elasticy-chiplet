#!/usr/bin/env python3
"""Widen only the isolated programming envelope; keep data transport unchanged."""
import json,os,shutil,subprocess,sys
from pathlib import Path
root=Path.cwd(); session=Path(sys.argv[1]).resolve(); proto=session/'dam-bluesim-prototype'; base=root/'results/single-lane-n2-1l3xfyrm/dam-bluesim-prototype'
changes=[(proto/'chiplets/NodeWorker.bsv','typedef 1438 ConfigBits;','typedef 2048 ConfigBits;'),
 (proto/'chiplets/native/node_bridge.cpp','config_words != 45','config_words != 64'),
 (proto/'chiplets/build_node.py',"'config_words': 45","'config_words': 64"),
 (proto/'chiplets/build_node.py',"'config_bits': 1438","'config_bits': 2048")]
for p,a,b in changes:
 s=p.read_text();assert a in s or b in s,p;p.write_text(s.replace(a,b))
for name in ['Cargo.toml','Cargo.lock']:shutil.copy2(base/name,proto/name)
for name in ['src','target']:
 if not (proto/name).exists():shutil.copytree(base/name,proto/name)
if not (proto/'dam').exists():os.symlink(base/'dam',proto/'dam',target_is_directory=True)
p=proto/'src/node_worker.rs';s=p.read_text();s=s.replace('hello.data_words == 34 && hello.config_words == 45','hello.data_words == 34 && (1..=4096).contains(&hello.config_words)');p.write_text(s)
with (session/'driver-build.log').open('w') as log:
 for cmd in ['test','build']:
  subprocess.run(['/home/hossfeld/.cargo/bin/cargo','+1.88.0',cmd,'--offline','--release','-j','72'],cwd=proto,stdout=log,stderr=subprocess.STDOUT,check=True)
print('DRIVER PASS',flush=True)
