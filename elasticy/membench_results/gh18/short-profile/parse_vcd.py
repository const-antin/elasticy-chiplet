from pathlib import Path
import re,json,sys
p=Path(sys.argv[1]);scope=[];codes={};widths={};names={};state={};rows=[];time=0;header=True
exact={'pmu1_rank_count_r','pmu1_storage_limit','pmu1_rg_data_in_idx','pmu1_rg_token_in_idx','pmu1_pw_ref_consumed','pmu1_w_rank_dec_amt','pmu1_pw_rank_inc','pmu1_pmu_load_buf_cnt','pmu1_pmu_retire_q_i_notEmpty','pmu1_pmu_retire_q_i_notFull'}
for l in p.open():
 w=l.split()
 if not w:continue
 if header:
  if w[0]=='$scope':scope.append(w[2])
  elif w[0]=='$upscope':scope.pop()
  elif w[0]=='$var' and '.'.join(scope).startswith('main.top.pmu.pmu1_pmu_') and any(q in '.'.join(scope) for q in ['fifo_evict_remove','fifo_pending_ack_dealloc','fifo_pending_vp_free','fifo_ec_patch','mem_bram','retire_q']):
   if w[4] in ['ENQ','DEQ','EMPTY_N','FULL_N','D_OUT','D_IN','WEA','WEB','ENA','ENB']:codes[w[3]]='.'.join(scope[3:]+[w[4]]);widths[codes[w[3]]]=int(w[2])
  elif w[0]=='$var' and '.'.join(scope)=='main.top.pmu':
   n=w[4]
   if n in exact or re.fullmatch(r'(?:pmu1_pmu_rg_\w+|pmu1_pmu_w_\w+|input_fifos_[0-3]_rv|pmu1_pmu_(?:load_buf|retire_q)_\w+)',n) and '___' not in n or re.fullmatch(r'input_fifos_[0-3]_rv_port[01]__read____d\d+',n):
    codes[w[3]]=n;widths[n]=int(w[2])
  elif w[0]=='$enddefinitions':header=False
 elif w[0].startswith('#'):
  if time%10==0:rows.append({'t':time,**state})
  time=int(w[0][1:])
 elif l[0] in 'bB':
  if len(w)>1 and w[1] in codes:state[codes[w[1]]]=int(w[0][1:],2) if not re.search('[xzXZ]',w[0][1:]) else None
 elif l[0] in '01xXzZ':
  code=w[0][1:]
  if code in codes:state[codes[code]]=int(l[0]) if l[0] in '01' else None
if time%10==0:rows.append({'t':time,**state})
out={'widths':widths,'rows':rows};p.with_name('signals.json').write_text(json.dumps(out));print('signals',len(codes),'samples',len(rows))
