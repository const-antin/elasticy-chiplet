from pathlib import Path
import re,subprocess,json,time,sys
root=Path(sys.argv[1]);record=json.loads((root/'instrumentation.json').read_text());start=time.time()
for stem in ['mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors','mkReconfigurablePMU_3META_COMPUTE','mkReconfigurableIO_3META']:
 p=root/'cxx'/(stem+'.cxx')
 if not p.exists():continue
 s=p.read_text();s='#include <cstdio>\n'+s;header=p.with_suffix('.h').read_text()
 literal,kind=re.search(r'static std::string const (\w+)\("DONE_DBG (\w+) ',s).groups();prefix='group_' if 'INST_group_id;' in header else ''
 begin=s.index('::RL_'+prefix+'dbg_done_status()');end=s.index('\n}\n',begin)+3;chunk=s[begin:end];m=re.search(r'dollar_display\(sim_hdl,\s*this,.*?&'+literal+r',.*?\);',chunk,re.S);assert m
 fifos=re.findall(r'MOD_CReg<tUWide> (INST_'+prefix+r'internal_fifos_(\d+)_(\d+)_rv);',header);assert fifos
 statements=[]
 for name,stage,port in fifos:
  width=int(re.search(re.escape(name)+r'\(simHdl,\s*"[^"]+",\s*this,\s*(\d+)u,',s)[1]);bit=width-1;idx=int(stage)*4+int(port)
  for view in [0,1]:statements.append(f'diag_mask{view} |= (unsigned long long){name}.METH_port{view}__read().get_bits_in_word8({bit//32}u,{bit%32}u,1u) << {idx}u;')
 code='''{
  const unsigned diag_id = INST_PREFIXid.METH_read();
  const unsigned diag_loc = INST_PREFIXrelocated_location.METH_read();
  const unsigned diag_effective_loc = (diag_loc & 4096u) ? (diag_loc & 4095u) : PORT_location;
  const bool diag_transport_present = INST_PREFIXtransport_idle_wire.METH_whas();
  const bool diag_transport_idle = !diag_transport_present || INST_PREFIXtransport_idle_wire.METH_wget();
  unsigned long long diag_mask0=0,diag_mask1=0;
  STATEMENTS
  std::printf("GROUP_STATE kind=KIND loc=(%u,%u) myIdRaw=%u transportPresent=%u transportIdle=%u pipelineMaskPort0=0x%llx pipelineMaskPort1=0x%llx configured=%u doneSent=%u\\n", (diag_effective_loc>>6)&63u,diag_effective_loc&63u,diag_id,unsigned(diag_transport_present),unsigned(diag_transport_idle),diag_mask0,diag_mask1,unsigned(INST_PREFIXconfigured.METH_read()),unsigned(INST_PREFIXdone_sent.METH_read()));
  ORIGINAL
}'''.replace('PREFIX',prefix).replace('KIND',kind).replace('STATEMENTS','\n  '.join(statements)).replace('ORIGINAL',m[0])
 chunk=chunk[:m.start()]+code+chunk[m.end():];s=s[:begin]+chunk+s[end:];p.write_text(s)
 cmd=record['commands'][0].copy();cmd[-1]=str(p);cmd[cmd.index('-o')+1]=str(p.with_suffix('.o'));record['commands'].append(cmd)
 with (root/(stem+'-compile.log')).open('w') as f:subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT,check=True)
 record['patched_files'].append(str(p.relative_to(root)))
link=next(c for c in record['commands'] if '-dynamiclib' in c)
with (root/'relink-groups.log').open('w') as f:subprocess.run(link,stdout=f,stderr=subprocess.STDOUT,check=True)
record['group_instrumentation_seconds']=time.time()-start;(root/'instrumentation.json').write_text(json.dumps(record,indent=2));print('group instrumentation complete')
