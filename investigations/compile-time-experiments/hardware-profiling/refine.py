from pathlib import Path
import re,subprocess,time,json,shutil
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for n in (5,6):
 for variant in ('baseline','packed-priority','packed-or','precomputed'):
  src=(b/f'route-{n}-11-baseline/Micro.bsv').read_text(); layout=(b/f'route-{n}-11-baseline/NodeLayout.bsv').read_text()
  if variant=='packed-or':src=(b/f'route-{n}-11-packed-route/Micro.bsv').read_text()
  if variant=='packed-priority':src=src.replace('Maybe#(PMUDir) result = tagged Invalid;','Bit#(3) result = 0;').replace('result = tagged Valid unpack(fromInteger(direction));','result = pack(tagged Valid (unpack(fromInteger(direction)) :: PMUDir));').replace('return result;\nendfunction','return unpack(result);\nendfunction')
  if variant=='precomputed':
   def entries(name):
    fn=layout[layout.index('function Integer '+name):];fn=fn[:fn.index('endfunction')];return {int(a):int(v) for a,v in re.findall(r'if \(i == (\d+)\) v = (-?\d+);',fn)}
   xs,ys,rs=[entries(x) for x in ('layout_neighbor_endpoint_x','layout_neighbor_endpoint_y','layout_neighbor_route')]
   body='    Maybe#(PMUDir) result = tagged Invalid;\n'
   for s in range(n):
    for t in range(n):
     direction=rs.get(s*n+t,-1)
     if direction>=0:body+=f'    if(fx=={xs.get(s,0)} && fy=={ys.get(s,0)} && tx=={xs.get(t,0)} && ty=={ys.get(t,0)}) result=tagged Valid '+['DIR_N','DIR_S','DIR_W','DIR_E'][direction]+';\n'
   start=src.index('    Maybe#(PMUDir) result');end=src.index('endfunction',start);src=src[:start]+body+'    return result;\n'+src[end:]
  for rep in range(3):
   d=b/f'refined-{n}-{variant}-{rep}';d.mkdir(exist_ok=True);(d/'Micro.bsv').write_text(src);(d/'NodeLayout.bsv').write_text(layout)
   cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkMicro','-bdir',str(d),'-simdir',str(d),str(d/'Micro.bsv')]
   t=time.monotonic()
   with (d/'build.log').open('w') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
   log=(d/'build.log').read_text();result={'n':n,'variant':variant,'rep':rep,'wall':time.monotonic()-t,'exit':r.returncode}
   for key,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
    m=re.search(pat,log);result[key]=int(m[1].replace(',','')) if m else None
   print(json.dumps(result),flush=True)
   with (b/'refined-results.jsonl').open('a') as f:f.write(json.dumps(result)+'\n')
