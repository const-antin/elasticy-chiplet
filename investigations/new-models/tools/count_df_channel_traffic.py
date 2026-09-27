import sys,os,json,subprocess,collections,pathlib,hashlib,time
root=pathlib.Path.cwd(); pb=pathlib.Path(sys.argv[1]).resolve(); out=pathlib.Path(sys.argv[2]).resolve();out.mkdir(parents=True,exist_ok=True)
binary=root/'hwsim/target/release/pnr'
env=os.environ.copy(); env.pop('HWSIM_DF_TRACE_FILE',None);env.update(HWSIM_DF_TRACE='jsonl',HWSIM_DF_GRAPH_JSON=str(out/'df-graph.json'),HWSIM_DF_SIM_TIMEOUT_SECS='300')
cmd=[str(binary),'--pb',str(pb),'--out-dir',str(out/'compiler'),'--dfsim-only']
counts=collections.defaultdict(collections.Counter);markers=collections.defaultdict(collections.Counter);errors=[];start=time.time();n=0
with open(out/'stdout.log','w') as stdout,open(out/'stderr.log','w') as stderr:
 p=subprocess.Popen(cmd,env=env,stdout=stdout,stderr=subprocess.PIPE,text=True,bufsize=1)
 for line in p.stderr:
  if line.startswith('{'):
   try:d=json.loads(line)
   except ValueError:stderr.write(line);continue
   if d.get('dir')=='send':
    ch=str(d['ch']);m=d['msg'];counts[ch][m['kind']]+=1;n+=1
    if m['kind']=='Tile':markers[ch][str(m['st'])+','+str(m['t_st'])]+=1
   else:errors.append(d)
  else:stderr.write(line)
 code=p.wait()
result=dict(exit_code=code,wall_seconds=time.time()-start,trace_records=n,counts=counts,markers=markers,errors=errors,command=cmd,pb_sha256=hashlib.sha256(pb.read_bytes()).hexdigest(),binary_sha256=hashlib.sha256(binary.read_bytes()).hexdigest())
(out/'channel-counts.json').write_text(json.dumps(result,indent=2))
print(json.dumps({k:v for k,v in result.items() if k not in ['counts','markers','errors']},indent=2));sys.exit(code)
