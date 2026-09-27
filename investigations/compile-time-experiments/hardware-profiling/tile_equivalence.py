from pathlib import Path
import subprocess,os
b=Path('/tmp/pmu-build-profile');d=b/'tile-equivalence';d.mkdir(exist_ok=True);exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
s='''package TileEquivalence;
function Bit#(256) oldAdd(Bit#(256) x,Bit#(256) y);
Bit#(256) out=0;
for(Integer i=0;i<256;i=i+1) begin Int#(1) a=unpack(x[i:i]);Int#(1) b=unpack(y[i:i]);out[i:i]=pack(a+b);end
return out;
endfunction
(* synthesize *) module mkTileEquivalence(Empty);
Reg#(UInt#(17)) count <- mkReg(0);
Reg#(Bit#(256)) random <- mkReg(256'h123456789abcdeffedcba987654321001);
rule check;
Bit#(256) a=random;Bit#(256) b={random[126:0],random[255:127]};
if(count<4) begin a=pack(count)[0]==1 ? '1 : 0; b=pack(count)[1]==1 ? '1 : 0; end
if(oldAdd(a,b)!=(a^b)) $fatal(1,"FAIL tile %d",count);
random<=(random<<1) ^ (random[255]==1 ? 256'h425 : 0);
count<=count+1;
if(count==65535) begin $display("PASS65536tile comparisons and all four one-bit truth-table inputs");$finish(0);end
endrule
endmodule
endpackage
''';(d/'TileEquivalence.bsv').write_text(s)
common=[exe,'+RTS','-M512M','-RTS','-sim','-bdir',str(d),'-simdir',str(d)]
with (d/'test.log').open('w') as f:
 for cmd in [common+['-u','-g','mkTileEquivalence',str(d/'TileEquivalence.bsv')],common+['-e','mkTileEquivalence','-o',str(d/'test')],[str(d/'test')]]:
  r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  if r.returncode:break
log=(d/'test.log').read_text();print(r.returncode,log[-1200:]);assert r.returncode==0 and 'PASS65536tile' in log and 'FAIL' not in log
