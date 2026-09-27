from pathlib import Path
import subprocess,time,json,re
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for n in (11,88):
 for variant in ('baseline','packed-priority'):
  for rep in range(2):
   d=b/f'noinline-{n}-{variant}-{rep}';d.mkdir(exist_ok=True)
   src=(b/f'refined-6-{variant}-0/Micro.bsv').read_text().replace('function Maybe#(PMUDir) routingDirection','(* noinline *)\nfunction Maybe#(PMUDir) routingDirection').replace('#(11,','#('+str(n)+',').replace('i<11','i<'+str(n));(d/'Micro.bsv').write_text(src);(d/'NodeLayout.bsv').write_text((b/'refined-6-baseline-0/NodeLayout.bsv').read_text())
   cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkMicro','-bdir',str(d),'-simdir',str(d),str(d/'Micro.bsv')];start=time.monotonic()
   with (d/'build.log').open('w') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
   log=(d/'build.log').read_text();row={'calls':n,'variant':variant,'rep':rep,'wall':time.monotonic()-start,'exit':r.returncode}
   for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
    m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
   print(json.dumps(row),flush=True)
   with (b/'noinline-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
