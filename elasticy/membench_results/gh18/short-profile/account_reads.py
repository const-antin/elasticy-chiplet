from pathlib import Path
import json,re,collections
O=Path(__file__).resolve().parent;out=[]
for p in sorted(O.glob('baseline-n*-limit*')):
 x=json.loads((p/'signals.json').read_text());v=json.loads((p/'verified.json').read_text());rows={r['t']//10+1:r for r in x['rows']};log=(p/'simulation.log').read_text();rsp=[int(t)//10 for t in re.findall(r'\[(\d+)\] PMU\[0,0\] LOAD RSP:',log)];issues=[t-1 for t in rsp]
 printer=[int(t) for t in re.findall(r'\[CC:\s*(\d+)\] Printer received message: ChannelMessage \{ body: tagged Tag_Data',log)]
 assert printer==[c+3 for c in issues],(p.name,'pipeline latency changed')
 def valid(r,n):a=r.get(n);return a is not None and bool(a>>(x['widths'][n]-1)&1)
 counts=collections.Counter();details=[]
 for c in range(issues[0],issues[-1]+1):
  r=rows[c]
  if c in issues:why='issued'
  elif not valid(r,'pmu1_pmu_rg_next_pending_load'):
   if valid(r,'pmu1_pmu_rg_token_lookahead_loc'):why='queued_reference_handoff'
   elif valid(r,'pmu1_pmu_w_token_in_msg') and r.get('pmu1_pmu_w_token_in_accept')==1:why='reference_acceptance_cycle'
   else:why='next_reference_not_available'
  else:
   m=r.get('pmu1_pmu_w_data_in_msg')
   if m is not None and ((m>>1055)&7)==5 and r.get('pmu1_pmu_w_data_in_accept')==1:why='data_end_token_priority'
   else:why='unattributed'
  counts[why]+=1;details.append({'cycle':c,'output_cycle':c+3,'cause':why})
 assert counts['unattributed']==0
 row={'N':v['N'],'limit':v['limit'],'first_issue':issues[0],'last_issue':issues[-1],'verified_output_latency_cycles':3,'counts':dict(counts),'cycles':details}
 (p/'read-accounting.json').write_text(json.dumps(row,indent=2)+'\n');out.append(row);print(p.name,dict(counts))
(O/'read-accounting.json').write_text(json.dumps(out,indent=2)+'\n')
