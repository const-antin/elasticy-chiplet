from pathlib import Path
import sys,re,json,subprocess,concurrent.futures,time
src=Path('/tmp/model-stall-diagnostics');dst=Path('/tmp/mamba-rmu-diagnostics');dst.mkdir(exist_ok=True)
classes=['7fcd6893fd9d','9ea74373ac1d','9f18c063a521','b7be448516fc','ec570e0daf5a','fd1680d1a667']
corefields='rg_data_stream_closed rg_token_stream_closed rg_data_et_pending rg_token_et_pending rg_next_pending_load rg_last_written rg_next_to_dequeue rg_accum_filled rg_accum_dirty rg_accum_reducing rg_accum_owner_state rg_loads_initiated rg_store_tile_count rg_internal_repeat_ctr rg_internal_repeat_max rg_token_lookahead_loc rg_pt_tail_sent rg_pt_end_stored'.split()
rfields='configured rank storage_limit rg_data_input_ended rg_token_input_ended rg_data_end_token_acked rg_ref_end_token_acked rg_self_loop_repeat rg_self_loop_counter rg_self_loop_active rg_self_loop_end_pending rg_passthrough_mode rg_data_in_idx rg_data_out_idx'.split()
def run(cl):
 a=src/cl;b=dst/cl
 if not b.exists():subprocess.run(['/bin/cp','-cR',str(a),str(b)],check=True)
 rec=json.loads((a/'instrumentation.json').read_text());coreheader=(b/'cxx/mkSynthBSV_PMU.h').read_text()
 def expr(header,name,prefix=''):
  m=re.search(r'MOD_(Reg|ConfigReg|CReg)<tUInt\d+> '+re.escape(name)+r';',header)
  return prefix+name+('.METH_port0__read()' if m[1]=='CReg' else '.METH_read()') if m else None
 for stem in ['mkReconfigurablePMU_3META_COMPUTE','mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors']:
  p=b/'cxx'/(stem+'.cxx');h=p.with_suffix('.h').read_text();s=p.read_text();pr='group_' if 'INST_group_id;' in h else '';start=s.index('::RL_'+pr+'dbg_done_status()');at=s.index('{',start)+1;lines=[]
  for unit in re.findall(r'MOD_mkSynthBSV_PMU INST_(\w+)_pmu;',h):
   entries=[]
   for field in rfields:
    e=expr(h,'INST_'+unit+'_'+field)
    if e:entries.append((field,e))
   for field in corefields:
    e=expr(coreheader,'INST_pmu_'+field,'INST_'+unit+'_pmu.')
    if e:entries.append(('core_'+field,e))
   # Width-independent diagnostics through generated pure read methods.
   fmt='RMU_STATE kind='+('MMU' if pr else 'PMC')+' unit='+unit+' locraw=%u idraw=%u '+' '.join(k+'=%u' for k,e in entries)+'\\n'
   args=[f'unsigned(INST_{pr}relocated_location.METH_read())',f'unsigned(INST_{pr}id.METH_read())']+['unsigned('+e+')' for k,e in entries]
   lines.append('std::printf("'+fmt+'",'+','.join(args)+');')
  s='#include <cstdio>\n'+s[:at]+'\n'+'\n'.join(lines)+'\n'+s[at:];p.write_text(s)
  cmd=rec['commands'][0].copy();cmd=[x.replace(str(a),str(b)) for x in cmd];cmd[-1]=str(p);cmd[cmd.index('-o')+1]=str(p.with_suffix('.o'))
  with (b/(stem+'-rmu.log')).open('w') as f:subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT,check=True)
 link=next(c for c in rec['commands'] if '-dynamiclib' in c);link=[x.replace(str(a),str(b)) for x in link]
 with (b/'rmu-link.log').open('w') as f:subprocess.run(link,stdout=f,stderr=subprocess.STDOUT,check=True)
 # Node launcher derives library path relative to itself; cloned library retained.
 print(cl,'ready',flush=True)
with concurrent.futures.ThreadPoolExecutor(max_workers=6) as ex:list(ex.map(run,classes))
