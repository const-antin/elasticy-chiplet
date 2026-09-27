"""Compare generated blocking relations; identical lists support but do not alone prove cycle equivalence."""
from pathlib import Path
import argparse,re,json
p=argparse.ArgumentParser();p.add_argument('candidate');a=p.parse_args();base=Path('/tmp/pmu-whole-node-profile')
def read(variant):
 text=(base/variant/'build/bsv/mkSynthBSV_PMU.sched').read_text()
 rules={}
 for m in re.finditer(r'^Rule: (\S+)\n(.*?)(?=^Rule:|^Logical execution|\Z)',text,re.M|re.S):
  b=re.search(r'Blocking rules:\s*(.*?)(?:\n\s*\n|\Z)',m[2],re.S)
  if b:rules[m[1]]=' '.join(b[1].split())
 method=text.split('Rule schedule',1)[0]
 return rules,' '.join(method.split())
old,om=read('baseline');new,nm=read(a.candidate)
result={'candidate':a.candidate,'baseline_rules':len(old),'candidate_rules':len(new),'added_rules':sorted(new.keys()-old.keys()),'removed_rules':sorted(old.keys()-new.keys()),'changed_blocking_rules':[{'rule':k,'baseline':old[k],'candidate':new[k]} for k in sorted(old.keys()&new.keys()) if old[k]!=new[k]],'method_schedule_text_identical':om==nm}
(base/a.candidate/'schedule-comparison.json').write_text(json.dumps(result,indent=2));print(json.dumps({k:v if k!='changed_blocking_rules' else len(v) for k,v in result.items()},indent=2))
