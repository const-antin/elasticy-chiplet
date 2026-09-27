import lldb,json,time
layout=json.load(open('/tmp/dflash-transport-inspect/layout.json'))['destination'];hits=0

def capture(frame,bp_loc,dict):
 global hits
 hits+=1
 if hits>5000:return True
 process=frame.GetThread().GetProcess();ptr=frame.FindRegister('x0').GetValueAsUnsigned();state={};error=lldb.SBError()
 for name,item in layout.items():
  if name=='end':continue
  state[name]=process.ReadUnsignedFromMemory(ptr+item['offset'],item['bytes'],error)
  if error.Fail():return False
 if state['relocated']&4095 != (8*64+1) or state['port']!=0:return False
 state['pointer']=hex(ptr);state['epoch']=time.time();json.dump(state,open('/tmp/dflash-transport-inspect/downstream-state.json','w'),indent=2);return True

def __lldb_init_module(debugger,dict):
 t=debugger.GetSelectedTarget();b=t.BreakpointCreateByName('MOD_mkHybridSystemDestination::METH_ready()');b.SetScriptCallbackFunction('capture_destination.capture');print('locations',b.GetNumLocations())
