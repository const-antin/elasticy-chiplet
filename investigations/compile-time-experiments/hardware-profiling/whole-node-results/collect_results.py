from pathlib import Path
import json,re,hashlib,gzip,shutil
base=Path('/tmp/pmu-whole-node-profile');out=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/pmu-compile-experiments/investigations/compile-time-experiments/hardware-profiling/whole-node-results');out.mkdir(exist_ok=True)
summary={'scope':'One complete representative six-endpoint node class 9ea74373ac1d, not six-class whole system','variants':{},'fixtures':[]}
for v in ['baseline','combined']:
 d=base/v;dest=out/v;dest.mkdir(exist_ok=True);r=json.loads((d/'result.json').read_text());s=(d/'build.log').read_text()
 heaps=[int(x.replace(',','')) for x in re.findall(r'([\d,]+) bytes maximum residency',s)]
 totalmem=[int(x) for x in re.findall(r'(\d+) MiB total memory in use',s)]
 summary['variants'][v]={k:r[k] for k in ['revision','wall_seconds','user_cpu','system_cpu','compiler_allocated_bytes']};summary['variants'][v].update(compiler_max_residency_bytes=heaps,compiler_total_memory_MiB=totalmem,peak_RSS=None,ABI_recovery=json.loads((d/'abi-recovery.json').read_text()))
 for name in ['result.json','command.json','snapshot.json','abi-recovery.json','functional-launch.log']:shutil.copy2(d/name,dest/name)
 shutil.copy2(d/'build/functional-result.json',dest/'functional-result.json')
 with gzip.open(dest/'build.log.gz','wb') as target:target.write((d/'build.log').read_bytes())
 part=s.split('code generation for mkSynthBSV_PMU starts',1)[1].split('code generation for ',1)[0]
 stages=[{'stage':m[1],'CPU_seconds':float(m[2]),'wall_seconds':float(m[3])} for m in re.finditer(r'([A-Za-z0-9]+) done\n elapsed time: CPU ([\d.]+)s, real ([\d.]+)s',part)]
 (dest/'pmu-stages.json').write_text(json.dumps(stages,indent=2))
for item in json.loads((base/'baseline/build/functional-result.json').read_text()):
 name=item['test'];traces=[]
 for v in ['baseline','combined']:
  log=(base/v/'build'/name/'run.log').read_bytes();text=log.decode();assert 'PASS' in text and 'FAIL' not in text
  with gzip.open(out/v/(name+'.log.gz'),'wb') as target:target.write(log)
  traces.append({'sha256':hashlib.sha256(log).hexdigest(),'last_printed_time':max(map(int,re.findall(r'\[(\d+)\]',text)),default=None),'PASS_lines':[l for l in text.splitlines() if 'PASS' in l]})
 summary['fixtures'].append({'test':name,'byte_identical_runtime_logs':traces[0]['sha256']==traces[1]['sha256'],'baseline':traces[0],'combined':traces[1]})
b=summary['variants']['baseline'];c=summary['variants']['combined'];summary['wall_speedup']=b['wall_seconds']/c['wall_seconds'];summary['CPU_speedup']=(b['user_cpu']+b['system_cpu'])/(c['user_cpu']+c['system_cpu'])
shutil.copy2(base/'combined/schedule-comparison.json',out/'schedule-comparison.json')
shutil.copy2(base/'baseline/build/functional-result-initial-parser.json',out/'baseline/functional-result-initial-parser.json')
for name in ['recover_abi.py','recovery_sequence.py','compare_schedule.py']:shutil.copy2(base/name,out/name)
(out/'summary.json').write_text(json.dumps(summary,indent=2));print(json.dumps({'wall_speedup':summary['wall_speedup'],'CPU_speedup':summary['CPU_speedup'],'fixtures':summary['fixtures']},indent=2))
