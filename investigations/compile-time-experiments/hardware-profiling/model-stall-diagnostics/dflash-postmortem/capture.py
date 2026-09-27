import lldb,json,time
layout=json.load(open('/tmp/dflash-transport-inspect/layout.json'));seen={};kinds={}
def capture(frame,bp_loc,dict):
 process=frame.GetThread().GetProcess();kind=kinds[bp_loc.GetBreakpoint().GetID()];ptr=frame.FindRegister('x0').GetValueAsUnsigned();state={};error=lldb.SBError()
 for name,item in layout[kind].items():
  if name=='end':continue
  state[name]=process.ReadUnsignedFromMemory(ptr+item['offset'],item['bytes'],error)
  if error.Fail():return False
 loc=state['relocated']&4095
 if loc != (1*64+5):return False
 state['pointer']=hex(ptr);state['epoch']=time.time();seen[kind+str(state['port'])]=state
 with open('/tmp/dflash-transport-inspect/live-state.json','w') as f:json.dump(seen,f,indent=2)
 return len(seen)==8
def __lldb_init_module(debugger,dict):
 target=debugger.GetSelectedTarget()
 for kind,name in [('source','MOD_mkHybridSystemSource::METH_idle()'),('destination','MOD_mkHybridSystemDestination::METH_idle()')]:
  b=target.BreakpointCreateByName(name);kinds[b.GetID()]=kind;b.SetScriptCallbackFunction('capture.capture');print(kind,'locations',b.GetNumLocations())
