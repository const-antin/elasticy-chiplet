#!/usr/bin/env python3
"""Check cycle-limit failure and worker cleanup using an existing smoke run."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

ROOT=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('runtime_config',type=Path)
a=p.parse_args()
with tempfile.TemporaryDirectory() as tmp:
    config=json.loads(a.runtime_config.read_text())
    config.update(run_dir=tmp,max_cycles=1)
    path=Path(tmp)/'runtime.json';path.write_text(json.dumps(config))
    process=subprocess.Popen([str(ROOT/'runtime/target/release/elasticy-operators'),str(path)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
    out,err=process.communicate(timeout=90)
    assert process.returncode!=0,(out,err)
    report=json.loads((Path(tmp)/'result.json').read_text())
    assert 'did not complete within 1 cycles' in report['error'],report
    assert not list(Path('/tmp').glob(f'elasticy-op-{process.pid}-*.sock')), 'worker socket leaked'
    print('PASS: cycle-limit failure reported; all worker sockets removed')
