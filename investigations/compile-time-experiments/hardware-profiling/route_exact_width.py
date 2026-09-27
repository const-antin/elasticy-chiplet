from pathlib import Path
import subprocess,time,json,re,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for n in (5,6):
 for variant in ('baseline','packed-noinline'):
  for rep in range(2):
   d=b/f'route-width2-{n}-{variant}-{rep}';d.mkdir(exist_ok=True)
   src=(b/f'route-{n}-11-baseline/Micro.bsv').read_text().replace('UInt#(3) PMUCoord','UInt#(2) PMUCoord')
   if variant=='packed-noinline':
    src=src.replace('function Maybe#(PMUDir) routingDirection','(* noinline *)\nfunction Maybe#(PMUDir) routingDirection').replace('Maybe#(PMUDir) result = tagged Invalid;','Bit#(3) result = 0;').replace('result = tagged Valid unpack(fromInteger(direction));','result = fromInteger(direction + 4);').replace('return result;\nendfunction','return unpack(result);\nendfunction')
   (d/'Micro.bsv').write_text(src);(d/'NodeLayout.bsv').write_text((b/f'route-{n}-11-baseline/NodeLayout.bsv').read_text())
   cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-M512M','-RTS','-sim','-u','-g','mkMicro','-bdir',str(d),'-simdir',str(d),str(d/'Micro.bsv')];t=time.monotonic()
   with (d/'build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
   log=(d/'build.log').read_text();row={'endpoints':n,'coord_bits':2,'calls':11,'variant':variant,'rep':rep,'wall':time.monotonic()-t,'exit':r.returncode}
   for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
    m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
   print(json.dumps(row),flush=True)
   with (b/'route-exact-width-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
