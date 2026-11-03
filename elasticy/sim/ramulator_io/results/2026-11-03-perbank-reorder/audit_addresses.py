#!/usr/bin/env python3
"""Check an equal-size BSV read-fabric sweep issues every burst exactly once."""
import argparse,csv,hashlib,json,os,subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--sim',type=Path,required=True);p.add_argument('--config',type=Path,required=True);p.add_argument('--out',type=Path,required=True);a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
rows=[]
for n in (2,4):
 d=a.out/str(n);d.mkdir(exist_ok=True)
 env=dict(os.environ,ELASTICY_RAMULATOR_CONFIG=str(a.config.resolve()),RAMIO_TEST_READERS=str(n),RAMIO_TEST_TILES=str(16384//n),RAMIO_TEST_STALL='0',RAMULATOR_FABRIC_PERIOD_FS='1000000',RAMIO_TRACE_DIR=str(d.resolve()))
 with (d/'run.log').open('w') as f:subprocess.run([a.sim.resolve()],env=env,cwd=d,stdout=f,stderr=subprocess.STDOUT,check=True)
 assert 'RAMIO_BSV_PASS' in (d/'run.log').read_text()
 path=d/'chiplet-0.csv';seen=bytearray(262144);count=0
 with path.open() as f:
  for row in csv.DictReader(f):
   if row['event']!='burst':continue
   addr=int(row['address']);assert addr%32==0 and 0<=addr<8388608
   idx=addr//32;assert not seen[idx];seen[idx]=1;count+=1
 assert count==len(seen) and all(seen)
 rows.append(dict(readers=n,bytes=8388608,unique_bursts=count,duplicates=0,missing=0,sha256=hashlib.sha256(path.read_bytes()).hexdigest()))
 path.unlink()
(a.out/'audit.json').write_text(json.dumps(rows,indent=2)+'\n');print(json.dumps(rows))
