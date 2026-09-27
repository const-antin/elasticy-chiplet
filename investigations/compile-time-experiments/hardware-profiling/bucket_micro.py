from pathlib import Path
import subprocess,time,json,re,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for count in (4,32):
 for variant in ('inline','noinline'):
  d=b/f'bucket-{count}-{variant}';d.mkdir(exist_ok=True)
  src='package BucketMicro;\nimport Vector::*;\n'+('(* noinline *)\n' if variant=='noinline' else '')+'''function UInt#(7) firstBucket(Bit#(128) mask);
UInt#(7) result=0;
for(Integer i=127;i>=0;i=i-1) if(mask[i]==1) result=fromInteger(i);
return result;
endfunction
'''+f'''
interface Ifc;
method Vector#({count},UInt#(7)) selected(Vector#({count},Bit#(128)) masks);
endinterface
(* synthesize *) module mkBucketMicro(Ifc);
method Vector#({count},UInt#(7)) selected(Vector#({count},Bit#(128)) masks);
Vector#({count},UInt#(7)) result=newVector;
for(Integer i=0;i<{count};i=i+1) result[i]=firstBucket(masks[i]);
return result;
endmethod
endmodule
endpackage
''';(d/'BucketMicro.bsv').write_text(src)
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-M512M','-RTS','-sim','-u','-g','mkBucketMicro','-bdir',str(d),'-simdir',str(d),str(d/'BucketMicro.bsv')];t=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'calls':count,'variant':variant,'wall':time.monotonic()-t,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'bucket-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
