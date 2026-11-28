"""Verify immutable collected data and regenerate plots; never launch a simulation."""
from pathlib import Path
import argparse, gzip, hashlib, json, shutil, subprocess, sys, tempfile

def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--output',type=Path,required=True)
    p.add_argument('--verify-only',action='store_true')
    a=p.parse_args()
    root=Path(__file__).resolve().parent.parent
    manifest=json.loads((root/'collection.json').read_text())
    with tempfile.TemporaryDirectory(prefix='llama-r6-audit-') as temp:
        audit=Path(temp)
        for rel,expected in manifest['independently_verified_files'].items():
            src=root/rel
            data=gzip.open(str(src)+'.gz','rb').read() if rel.endswith('/gaps.json') else src.read_bytes()
            assert len(data)==expected['bytes'],rel
            assert hashlib.sha256(data).hexdigest()==expected['sha256'],rel
            if rel.startswith('terminal-audit/'): (audit/Path(rel).name).write_bytes(data)
        provenance=json.loads((root/'plot-provenance.json').read_text())
        assert hashlib.sha256((root/'trace-contract.json').read_bytes()).hexdigest()==provenance['contract_sha256']
        if not a.verify_only:
            subprocess.run([sys.executable,str(root/'scripts/plot_completed_memory.py'),str(audit),
                '--contract',str(root/'trace-contract.json'),'--output',str(a.output),
                '--label',provenance['label']],check=True)
    print('PASS: all 13 collected files and trace contract verified')

if __name__=='__main__': main()
