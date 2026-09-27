from pathlib import Path
import re,subprocess,time,json
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for calls in (44,88):
 for v in ('baseline','packed-priority'):
  d=b/f'scale-{calls}-{v}';d.mkdir(exist_ok=True)
  src=(b/f'refined-6-{v}-0/Micro.bsv').read_text().replace('#(11,','#('+str(calls)+',').replace('i<11','i<'+str(calls));(d/'Micro.bsv').write_text(src);(d/'NodeLayout.bsv').write_text((b/'refined-6-baseline-0/NodeLayout.bsv').read_text())
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkMicro','-bdir',str(d),'-simdir',str(d),str(d/'Micro.bsv')];t=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'calls':calls,'variant':v,'wall':time.monotonic()-t,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'scaling-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
