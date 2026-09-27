from pathlib import Path
import subprocess,os
b=Path('/tmp/pmu-build-profile');root=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/pmu-compile-experiments');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
old=subprocess.check_output(['git','-C',str(root),'show','fc2d79c6:elasticy/src/Types.bsv'],text=True);new=(root/'elasticy/src/Types.bsv').read_text()
def extract(s):
 a=s.index('function Tile add_tile (');z=s.index('endfunction',a)+11;return s[a:z]
for width in [1,4]:
 d=b/f'tile-patch-{width}';d.mkdir(exist_ok=True)
 s=f'package TilePatch;\ntypedef Int#({width}) Scalar;\ntypedef {width} SCALAR_W;\ntypedef 16 TILE_SIZE;\ntypedef Bit#({width*256}) Tile;\n'+extract(old).replace('add_tile','oldAdd')+'\n'+extract(new).replace('add_tile','newAdd')+'''
(* synthesize *) module mkTilePatch(Empty);
Reg#(UInt#(17)) count <- mkReg(0);
Reg#(Tile) random <- mkReg(123456789);
rule check;
Tile a=random;Tile b=(random<<3) ^ (random>>5);
if(count<4) begin a=pack(count)[0]==1 ? '1 : 0;b=pack(count)[1]==1 ? '1 : 0;end
if(oldAdd(a,b)!=newAdd(a,b)) $fatal(1,"FAIL patch %d",count);
random <= (random<<1) ^ (random[valueOf(SCALAR_W)*256-1]==1 ? 1061 : 0);
count<=count+1;
if(count==65535) begin $display("PASS65536actual patch cases");$finish(0);end
endrule
endmodule
endpackage
''';(d/'TilePatch.bsv').write_text(s)
 common=[exe,'+RTS','-M512M','-RTS','-sim','-bdir',str(d),'-simdir',str(d)]
 with (d/'test.log').open('w') as f:
  for cmd in [common+['-u','-g','mkTilePatch',str(d/'TilePatch.bsv')],common+['-e','mkTilePatch','-o',str(d/'test')],[str(d/'test')]]:
   r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
   if r.returncode:break
 log=(d/'test.log').read_text();print(width,r.returncode,log[-600:]);assert r.returncode==0 and 'PASS65536actual patch' in log and 'FAIL' not in log
