from pathlib import Path
import subprocess,shutil,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for n in (5,6):
 d=b/f'equivalence-noinline-{n}';d.mkdir(exist_ok=True);shutil.copy2(b/f'route-{n}-11-baseline/NodeLayout.bsv',d/'NodeLayout.bsv')
 source='package Equivalence;\nimport NodeLayout::*;\ntypedef UInt#(3) PMUCoord;\ntypedef enum { DIR_N, DIR_S, DIR_W, DIR_E } PMUDir deriving(Bits,Eq,FShow);\n'
 for v in ('baseline','packed-priority','packed-or','precomputed'):
  s=(b/f'refined-{n}-{v}-0/Micro.bsv').read_text();f=s[s.index('function Maybe#(PMUDir) routingDirection'):];f=f[:f.index('endfunction')+11];source+=f.replace('routingDirection','route_'+v.replace('-','_'))+'\n'
 extra=(b/f'noinline-11-packed-priority-0/Micro.bsv').read_text();extra=extra[extra.index('(* noinline *)'):];extra=extra[:extra.index('endfunction')+11];source+=extra.replace('routingDirection','route_noinline')+'\n'
 source+='''(* synthesize *) module mkEquivalence(Empty);
 Reg#(UInt#(13)) count <- mkReg(0);
 rule test;
 Bit#(12) fields=truncate(pack(count));
 PMUCoord fx=unpack(fields[2:0]); PMUCoord fy=unpack(fields[5:3]); PMUCoord tx=unpack(fields[8:6]); PMUCoord ty=unpack(fields[11:9]);
 let old=route_baseline(fx,fy,tx,ty);
 if(old!=route_noinline(fx,fy,tx,ty) || old!=route_packed_priority(fx,fy,tx,ty) || old!=route_packed_or(fx,fy,tx,ty) || old!=route_precomputed(fx,fy,tx,ty)) $fatal(1,"route mismatch %0d",count);
 if(count==4095) begin $display("PASS all 4096 runtime coordinate tuples"); $finish(0); end
 count<=count+1;
 endrule
endmodule
endpackage
''';(d/'Equivalence.bsv').write_text(source)
 commands=[[exe,'-sim','-u','-g','mkEquivalence','-bdir',str(d),'-simdir',str(d),str(d/'Equivalence.bsv')],[exe,'-sim','-e','mkEquivalence','-bdir',str(d),'-simdir',str(d),'-o',str(d/'test')],[str(d/'test')]]
 with (d/'test.log').open('w') as f:
  for cmd in commands:
   r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
   if r.returncode:break
 print(n,r.returncode,(d/'test.log').read_text()[-700:],flush=True)
