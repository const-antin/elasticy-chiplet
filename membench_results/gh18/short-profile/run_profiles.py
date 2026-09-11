from pathlib import Path
import importlib.util,shutil,json,subprocess,concurrent.futures,hashlib
R=Path(__file__).resolve().parents[3];O=Path(__file__).resolve().parent;V=R/'build/gh18-credit-admission'
s=importlib.util.spec_from_file_location('bench',R/'membench.py');b=importlib.util.module_from_spec(s);s.loader.exec_module(b)
def run(n,l):
 p=O/f'baseline-n{n}-limit{l}';p.mkdir(exist_ok=True);old=R/f'membench_results/gh18/store-cooldown-first-tile/small/storage_limit_{l}';d=json.loads((old/'results.json').read_text());expected=next(x for x in d['points'] if x['tiles']==n)
 shutil.copy2(old/f'tiles_{n:04}/instructions.hex',p/'instructions.hex');rt=b.prepare_runtime(V,p)
 if not (p/'trace.vcd').exists():
  with (p/'simulation.log').open('w') as f:subprocess.run([str(V/'build/bin/mkPMUSmallFabric_b_sim'),'-V',str(p/'trace.vcd'),'-m',str(expected['read']['last_cycle']+100)],cwd=rt,stdout=f,stderr=subprocess.STDOUT,timeout=90,check=True)
 with (p/'simulation.log').open() as f:
  measured=b.measure(f,{'save':32*n,'read':32*n});f.seek(0);correct=b.validate_payloads(f,n,'baseline')
 assert measured['save']==expected['save'] and measured['read']==expected['read'],(n,l,measured,expected)
 (p/'verified.json').write_text(json.dumps({'N':n,'limit':l,'accepted_timing_match':True,'payload_correctness':correct,**measured},indent=2)+'\n')
 subprocess.run(['python3',str(O/'parse_vcd.py'),str(p/'trace.vcd')],check=True,capture_output=True)
 return {'N':n,'limit':l,**measured}
with concurrent.futures.ThreadPoolExecutor(max_workers=4) as pool:
 for x in pool.map(lambda p:run(*p),[(n,l) for n in [1,2,4,8] for l in [2,20]]):print(x,flush=True)
