from pathlib import Path
import subprocess,time,json,re
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc';r=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/new-models-main-integration')
s=(r/'elasticy/src/Interconnect/HybridVCTypes.bsv').read_text();fn=s[s.index('function HybridDirection hybridRoute'):];fn=fn[:fn.index('endfunction')+11]
for count in (24,192):
 for variant in ('inline','noinline'):
  d=b/f'hybrid-{count}-{variant}';d.mkdir(exist_ok=True)
  src='''package HybridMicro;
import Vector::*;
typedef struct {UInt#(6) x; UInt#(6) y;} Location deriving(Bits,Eq,FShow);
typedef enum {HNorth,HSouth,HWest,HEast,HLocal} HybridDirection deriving(Bits,Eq,FShow);
'''+('(* noinline *)\n' if variant=='noinline' else '')+fn+f'''
interface Ifc;
method Vector#({count},HybridDirection) routes(Vector#({count},Tuple3#(Location,Location,Bool)) ins);
endinterface
(* synthesize *) module mkHybridMicro(Ifc);
method Vector#({count},HybridDirection) routes(Vector#({count},Tuple3#(Location,Location,Bool)) ins);
Vector#({count},HybridDirection) result=newVector;
for(Integer i=0;i<{count};i=i+1) begin match {{.here,.target,.reversePath}}=ins[i]; result[i]=hybridRoute(here,target,reversePath); end
return result;
endmethod
endmodule
endpackage
''';(d/'HybridMicro.bsv').write_text(src)
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkHybridMicro','-bdir',str(d),'-simdir',str(d),str(d/'HybridMicro.bsv')];t=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'calls':count,'variant':variant,'wall':time.monotonic()-t,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'hybrid-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
