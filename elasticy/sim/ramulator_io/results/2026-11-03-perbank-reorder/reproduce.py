#!/usr/bin/env python3
"""Requalify and repeat the saved bounded-reorder measurements."""
import argparse,json,os,subprocess,sys
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--ramulator',type=Path,required=True);p.add_argument('--out',type=Path,required=True);p.add_argument('--jobs',type=int,default=2);a=p.parse_args()
here=Path(__file__).resolve().parent;io=here.parents[1];sys.path.insert(0,str(io))
from contract import fingerprint
expected=json.loads((here/'qualification/gate.json').read_text())['sources']
if fingerprint(io.parents[1])!=expected:raise SystemExit('Sources differ from this result. Restore the saved source/ snapshot or make a separately named measurement.')
out=a.out.resolve();out.mkdir(parents=True,exist_ok=True)
env=dict(os.environ);env.setdefault('GHCRTS','-M4G -K3G -A16M -c0')
subprocess.run([sys.executable,'-B',str(io/'run_tests.py'),'--ramulator',str(a.ramulator.resolve()),'--out',str(out/'qualification'),'--refresh','per-bank','--address-order','bank-column-sid','--reuse-bsv'],env=env,check=True)
subprocess.run([sys.executable,str(here/'measure.py'),'--sim',str(out/'qualification/sim'),'--config',str(out/'qualification/hbm3.json'),'--out',str(out/'measurements'),'--jobs',str(a.jobs)],env=env,check=True)
subprocess.run([sys.executable,str(here/'audit_addresses.py'),'--sim',str(out/'qualification/sim'),'--config',str(out/'qualification/hbm3.json'),'--out',str(out/'addresses')],env=env,check=True)
