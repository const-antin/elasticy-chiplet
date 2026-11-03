from pathlib import Path
import subprocess,json,hashlib
r=Path('/home/hossfeld/codex-runs/chiplet-batch-overlap-20261029');w=r/'validation/skew-compiler';parts=[];manifest={}
for name in ['simple_step_perf_parser.rs','phased_pnr.rs','hwsim/passes/placer.rs','hwsim/passes/chiplet_placer.rs','hwsim/passes/scan_placement.rs','hwsim/passes/scan_traffic.rs']:
 old=r/'hwsim/src'/name;new=w/'hwsim/src'/name;rel='hwsim/src/'+name
 proc=subprocess.run(['diff','-u','--label','a/'+rel if old.exists() else '/dev/null','--label','b/'+rel,str(old) if old.exists() else '/dev/null',str(new)],capture_output=True,text=True);assert proc.returncode in (0,1);parts.append(proc.stdout);manifest[rel]=dict(before=hashlib.sha256(old.read_bytes()).hexdigest() if old.exists() else None,after=hashlib.sha256(new.read_bytes()).hexdigest())
(w/'compiler.patch').write_text(''.join(parts));(w/'source-sha256.json').write_text(json.dumps(manifest,indent=2))
