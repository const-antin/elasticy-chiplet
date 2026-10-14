"""Freeze trace-analysis inputs and source provenance; no simulator is launched."""
import argparse,hashlib,json,subprocess,tarfile
from pathlib import Path
p=argparse.ArgumentParser(description=__doc__)
p.add_argument('--out',type=Path,required=True);p.add_argument('--run',type=Path,required=True)
p.add_argument('--destination',type=Path,required=True)
a=p.parse_args();root=Path(__file__).resolve().parents[1];out=a.out.resolve();run=a.run.resolve();dest=a.destination.resolve();dest.mkdir(parents=True,exist_ok=True)
files={}
def add(path,name):
 if path.is_file():files[name]=path
for f in run.glob('*'):
 if f.suffix in ('.json','.log'):add(f,'run/'+f.name)
for f in (out/'analysis').glob('*'):add(f,'out/analysis/'+f.name)
for name in ['step/gpt_oss_layer_manifest.json','step/instructions.hex.encoded','hwsim/placement_phases.json','hwsim/packing-details.json','hwsim/packing-final-details.json','hwsim/spatial-attention-routes.json','hwsim/reproduction-config.json','hwsim/encoder-comparison.json','hwsim/graph/PackedConfigs.bsv','hwsim/native-link-audit.json','hwsim/generated-address-audit.json']:
 add(out/name,'out/'+name)
for name in json.loads((out/'hwsim/placement_phases.json').read_text()):add(out/'hwsim'/name,'out/hwsim/'+name)
for name in ['analyze_gpt_oss_delays.py','analyze_end_token_gaps.py','analyze_flashdecode_tail.py','plot_gpt_oss_delays.py','plot_full_layer_mbu.py','audit_read_attainment.py','freeze_gpt_oss_delay_analysis.py','reproduce_gpt_oss_c8.py']:
 add(root/'scripts'/name,'scripts/'+name)
for name in ['README.md','mbu-by-phase.png','mbu-by-phase.json','attainment-audit.json']:
 add(dest/name,'results/'+name)
provenance={}
for name,repo in [('main',root),('step_tl',root/'step_tl')]:
 def git(*args):return subprocess.check_output(['git','-C',str(repo),*args])
 provenance[name]={'head':git('rev-parse','HEAD').decode().strip(),'status':git('status','--short').decode()}
 patch=dest/(name+'.patch');patch.write_bytes(git('diff','--binary','HEAD'));add(patch,'provenance/'+patch.name)
manifest={'scope':'Portable raw-trace analysis replay. Hardware regeneration additionally requires the repository, BSC toolchain, model and runtime dependencies; patches capture tracked changes, not all unrelated untracked source.', 'original_out':str(out),'original_run':str(run),'git':provenance,'files':{}}
archive=dest/'delay-analysis.tar.gz'
with tarfile.open(archive,'w:gz',compresslevel=1) as t:
 for name,path in sorted(files.items()):
  h=hashlib.sha256()
  with path.open('rb') as f:
   for block in iter(lambda:f.read(1024*1024),b''):h.update(block)
  manifest['files'][name]={'sha256':h.hexdigest(),'bytes':path.stat().st_size}
  t.add(path,arcname=name)
 mp=dest/'manifest.json';mp.write_text(json.dumps(manifest,indent=2)+'\n');t.add(mp,arcname='manifest.json')
print(archive,flush=True)
