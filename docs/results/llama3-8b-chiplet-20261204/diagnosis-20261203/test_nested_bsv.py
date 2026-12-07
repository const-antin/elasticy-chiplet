from pathlib import Path
import subprocess
r=Path('/tmp/llama128-tile-merge-20261202/elasticy');d=Path(__file__).parent
bsc='/Users/hossfeld/.local/opt/bsc-2026.07.1-macos-26/bin/bsc';paths=':'.join([str(r/'src'),*[str(p) for p in (r/'src').rglob('*') if p.is_dir()],'+'])
for mode in ['unbuffered','buffered']:
 b=d/('nested-bsv-v2-'+mode);b.mkdir(exist_ok=True)
 args=[bsc,'+RTS','-K256M','-RTS','-cpp','-sim','-bdir',str(b),'-simdir',str(b),'-info-dir',str(b),'-p',paths,'-D','SIM_SCALAR_BITS=1','-D','PMU_SETS=128','-D','OPERATOR_DFSIM']
 if mode=='buffered':args+=['-D','INVERSION_BUFFERED']
 with (d/('nested-'+mode+'.log')).open('w') as f:
  for cmd in [args+['-u','-g','mkNestedPartitionInversionTest',str(d/'NestedPartitionInversionTest.bsv')],args+['-Xc++','-O0','-e','mkNestedPartitionInversionTest','-o',str(b/'test')],[str(b/'test')]]:
   subprocess.run(cmd,cwd=d,stdout=f,stderr=subprocess.STDOUT,check=True)
 assert 'PASS ' in (d/('nested-'+mode+'.log')).read_text() and 'FAIL ' not in (d/('nested-'+mode+'.log')).read_text(), mode
 print(mode,(d/('nested-'+mode+'.log')).read_text()[-800:],flush=True)
