#!/usr/bin/env python3
"""Equal aggregate transfers, real BSV/Ramulator, exact burst-count checks."""
import argparse, concurrent.futures, json, os, re, subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--sim',type=Path,required=True);p.add_argument('--config',type=Path,required=True);p.add_argument('--out',type=Path,required=True);p.add_argument('--mib',type=int,nargs='+',default=[64,256]);p.add_argument('--readers',type=int,nargs='+',default=[1,2,4,8,16]);p.add_argument('--jobs',type=int,default=2);a=p.parse_args();a.out.mkdir(parents=True,exist_ok=True)
def job(pair):
 mib,n=pair;tiles=mib*2048;assert tiles%n==0
 env=dict(os.environ,ELASTICY_RAMULATOR_CONFIG=str(a.config.resolve()),RAMIO_TEST_READERS=str(n),RAMIO_TEST_TILES=str(tiles//n),RAMIO_TEST_STALL='0',RAMULATOR_FABRIC_PERIOD_FS='1000000');env.pop('RAMIO_TRACE_DIR',None)
 log=a.out/f'{mib}MiB-{n}readers.log'
 with log.open('w') as f:subprocess.run([a.sim.resolve()],env=env,cwd=a.out,stdout=f,stderr=subprocess.STDOUT,check=True)
 s=log.read_text();m=re.search(r'RAMIO_BSV_PASS readers=(\d+) tiles=(\d+) cycles=(\d+)',s);stats=re.search(r'RAMIO_STATS cycles=(\d+) bursts=(\d+) returns=(\d+)',s)
 assert m and stats and int(m[1])==n and int(m[2])==tiles and int(stats[2])==int(stats[3])==tiles*16
 cycles=int(m[3])-256
 row=dict(mib=mib,readers=n,tiles=tiles,cycles=cycles,initialization_cycles=256,bursts=int(stats[2]),returns=int(stats[3]),gbps=mib*2**20/cycles,log=log.name)
 print(json.dumps(row),flush=True);return row
with concurrent.futures.ThreadPoolExecutor(a.jobs) as pool:rows=list(pool.map(job,[(m,n) for m in a.mib for n in a.readers]))
(a.out/'results.json').write_text(json.dumps(rows,indent=2)+'\n')
