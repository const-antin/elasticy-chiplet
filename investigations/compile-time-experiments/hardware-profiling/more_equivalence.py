from pathlib import Path
import subprocess
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc';d=b/'more-equivalence';d.mkdir(exist_ok=True)
src='''package MoreEquivalence;
import Vector::*;
typedef struct {UInt#(6) x; UInt#(6) y;} Location deriving(Bits,Eq,FShow);
typedef enum {HNorth,HSouth,HWest,HEast,HLocal} HybridDirection deriving(Bits,Eq,FShow);
'''
for variant in ('inline','noinline'):
 s=(b/f'hybrid-24-{variant}/HybridMicro.bsv').read_text();start=s.index('function HybridDirection hybridRoute');f=s[start:];f=f[:f.index('endfunction')+11];src+=('(* noinline *)\n' if variant=='noinline' else '')+f.replace('hybridRoute','route_'+variant)+'\n'
for variant in ('tagged','packed'):
 s=(b/f'evict-1-{variant}/EvictMicro.bsv').read_text();f=s[s.index('function Maybe#'):];f=f[:f.index('endfunction')+11];src+=f.replace('choose','choose_'+variant)+'\n'
src+='''(* synthesize *) module mkMoreEquivalence(Empty);
Reg#(UInt#(17)) count <- mkReg(0);
Reg#(Bit#(32)) rng <- mkReg(32'h12345678);
rule test;
UInt#(8) rank=unpack(pack(count)[15:8]);
Bit#(8) mask=pack(count)[7:0];
Vector#(8,Maybe#(UInt#(8))) heads=newVector;
for(Integer i=0;i<8;i=i+1) heads[i]=mask[i]==1 ? tagged Valid (unpack(mask)+fromInteger(i*17)) : tagged Invalid;
if(choose_tagged(rank,heads)!=choose_packed(rank,heads)) $fatal(1,"eviction mismatch %0d",count);
Location here=Location{x:unpack(rng[5:0]),y:unpack(rng[11:6])};
Location target=Location{x:unpack(rng[17:12]),y:unpack(rng[23:18])};
if(route_inline(here,target,False)!=route_noinline(here,target,False) || route_inline(here,target,True)!=route_noinline(here,target,True)) $fatal(1,"hybrid route mismatch %0d",count);
rng <= (rng << 1) ^ (rng[31]==1 ? 32'h04c11db7 : 0);
if(count==65535) begin $display("PASS 65536 eviction mask/rank cases and131072 hybrid route comparisons");$finish(0);end
count<=count+1;
endrule
endmodule
endpackage
''';(d/'MoreEquivalence.bsv').write_text(src)
cmds=[[exe,'-sim','-u','-g','mkMoreEquivalence','-bdir',str(d),'-simdir',str(d),str(d/'MoreEquivalence.bsv')],[exe,'-sim','-e','mkMoreEquivalence','-bdir',str(d),'-simdir',str(d),'-o',str(d/'test')],[str(d/'test')]]
with (d/'test.log').open('w') as f:
 for cmd in cmds:
  r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
  if r.returncode:break
print(r.returncode,(d/'test.log').read_text()[-1200:])
