import pathlib,re,json
p=pathlib.Path('/tmp/mamba-rmu-diagnostics/run');s=pathlib.Path('/tmp/mamba-boundary-replay/PackedConfigs.bsv').read_text();cfg={}
for n,c in re.findall(r'\w+_Config config_(\d+) = (.*?\n };)',s,re.S):
 m=re.search(r'placement: tagged Valid Location\{ x: fromInteger\((\d+)\), y: fromInteger\((\d+)\)',c);sid=re.search(r'\n    id: StreamID\{ id:(\d+), compute_type: ComputeType_(\w+)',c)
 if m and sid:cfg[(int(m[1]),int(m[2]),sid[2],int(sid[1]))]=(int(n),c)
state={};sched={};groups={}
for f in p.glob('chip*.log'):
 for l in f.read_text().splitlines():
  if l.startswith('RMU_STATE'):
   d=dict(re.findall(r'(\w+)=(\S+)',l));loc=int(d['locraw'])&4095;x=loc>>6;y=loc&63;sid=int(d['idraw'])>>5&65535;key=(x,y,d['kind'],sid,d['unit']);state[key]=d
  if l.startswith('GROUP_STATE'):
   m=re.search(r'kind=(\w+) loc=\((\d+),(\d+)\) myIdRaw=(\d+)',l);groups[(int(m[2]),int(m[3]),m[1],int(m[4])>>5&65535)]=l
  if l.startswith('SCHED_STATE'):
   m=re.search(r'kind=(\w+) loc=\((\d+),(\d+)\).*mappedSID=(\d+)',l);sched[(int(m[2]),int(m[3]),m[1])]=int(m[4])
rows=[]
for (x,y,k,sid,u),d in sorted(state.items()):
 # Actual StreamID bits include compute type in low? choose scheduler sid.
 active=sched.get((x,y,'PMU' if k=='PMC' else k))
 if active is None:continue
 
 if sid!=active:continue
 gid,c=cfg.get((x,y,'PMU' if k=='PMC' else k,sid),(-1,''))
 if d['configured']=='0':continue
 row={'loc':[x,y], 'kind':k,'sid':sid,'gid':gid,'unit':u,'dataInEnd':d['rg_data_input_ended'],'dataOutEnd':d['rg_data_end_token_acked'],'refInEnd':d['rg_token_input_ended'],'refOutEnd':d['rg_ref_end_token_acked'],'coreClosed':d['core_rg_data_stream_closed'],'rank':d['rank'],'repeat':d['rg_self_loop_repeat'],'lastwrite':d['core_rg_last_written'],'loads':d['core_rg_loads_initiated'],'coreRepeat':d['core_rg_internal_repeat_ctr']+'/'+d['core_rg_internal_repeat_max']};rows.append(row)
print(json.dumps(rows,indent=2));pathlib.Path('/tmp/mamba-rmu-diagnostics/summary.json').write_text(json.dumps(rows,indent=2))
