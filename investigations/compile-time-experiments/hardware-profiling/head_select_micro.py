from pathlib import Path
import subprocess,time,json,re,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for count in (1,16,32):
 for variant in ('inline','noinline'):
  d=b/f'head-{count}-{variant}';d.mkdir(exist_ok=True)
  src='''package HeadMicro;
import Vector::*;
typedef Bit#(20) Loc;
'''+('(* noinline *)\n' if variant=='noinline' else '')+'''function Loc selectHead(Vector#(128,Loc) heads,Maybe#(Tuple2#(UInt#(7),Loc)) forwarded,UInt#(7) index);
Loc head=heads[index];
if(forwarded matches tagged Valid {.written_index,.written_head} &&& written_index==index) head=written_head;
return head;
endfunction
'''+f'''
interface Ifc;
method Vector#({count},Loc) selected(Vector#(128,Loc) heads,Maybe#(Tuple2#(UInt#(7),Loc)) forwarded,UInt#(7) base);
endinterface
(* synthesize *) module mkHeadMicro(Ifc);
method Vector#({count},Loc) selected(Vector#(128,Loc) heads,Maybe#(Tuple2#(UInt#(7),Loc)) forwarded,UInt#(7) base);
Vector#({count},Loc) result=newVector;
for(Integer i=0;i<{count};i=i+1) result[i]=selectHead(heads,forwarded,base+fromInteger(i));
return result;
endmethod
endmodule
endpackage
''';(d/'HeadMicro.bsv').write_text(src)
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-M512M','-RTS','-sim','-u','-g','mkHeadMicro','-bdir',str(d),'-simdir',str(d),str(d/'HeadMicro.bsv')];t=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'calls':count,'variant':variant,'wall':time.monotonic()-t,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'head-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
