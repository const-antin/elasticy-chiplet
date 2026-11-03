"""Create a fresh compiler tree from the pinned campaign source; never overwrite it."""
import argparse,hashlib,json,subprocess,os
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--root',type=Path,required=True);p.add_argument('--bundle',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args();assert not a.out.exists(),'fresh output directory required'
manifest=json.loads((a.bundle/'source-sha256.json').read_text())
for rel,entry in manifest.items():
 src=a.root/rel
 assert (hashlib.sha256(src.read_bytes()).hexdigest() if src.exists() else None)==entry['before'],f'baseline source changed: {rel}'
a.out.mkdir(parents=True);subprocess.run(['rsync','-a','--exclude','target','--exclude','.git','--exclude','out',str(a.root/'hwsim')+'/',str(a.out/'hwsim')+'/'],check=True);(a.out/'elasticy').symlink_to((a.root/'elasticy').resolve(),target_is_directory=True)
subprocess.run(['patch','-p1','-i',str((a.bundle/'compiler.patch').resolve())],cwd=a.out,check=True)
for rel,entry in manifest.items():assert hashlib.sha256((a.out/rel).read_bytes()).hexdigest()==entry['after'],rel
print('Patched source identities verified. Build with the recorded Rust toolchain and targeted tests.')
