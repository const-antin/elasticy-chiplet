from pathlib import Path
import subprocess,os
b=Path('/tmp/pmu-build-profile');d=b/'bucket-equivalence';d.mkdir(exist_ok=True);exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
s=(b/'bucket-4-inline/BucketMicro.bsv').read_text();fn=s[s.index('function UInt'):s.index('endfunction')+11]
s='package BucketEquivalence;\n'+fn.replace('firstBucket','oldBucket')+'\n(* noinline *)\n'+fn.replace('firstBucket','newBucket')+'''
(* synthesize *) module mkBucketEquivalence(Empty);
Reg#(UInt#(17)) count <- mkReg(0);
Reg#(Bit#(128)) random <- mkReg(128'h91827364554637281901abcdef987654);
rule check;
Bit#(128) mask=random;
if(count<128) mask=1<<count;
else if(count<256) mask=~(1<<(count-128));
else if(count==256) mask=0;
else if(count==257) mask='1;
if(oldBucket(mask)!=newBucket(mask)) $fatal(1,"FAIL bucket case %d",count);
random <= (random<<1) ^ (random[127]==1 ? 128'h87 : 0);
count<=count+1;
if(count==65535) begin $display("PASS65536bucket comparisons incl zero/allone/allonehot/alloneclear");$finish(0);end
endrule
endmodule
endpackage
''';(d/'BucketEquivalence.bsv').write_text(s)
common=[exe,'+RTS','-M512M','-RTS','-sim','-bdir',str(d),'-simdir',str(d)]
with (d/'test.log').open('w') as f:
 for cmd in [common+['-u','-g','mkBucketEquivalence',str(d/'BucketEquivalence.bsv')],common+['-e','mkBucketEquivalence','-o',str(d/'test')],[str(d/'test')]]:
  r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  if r.returncode:break
log=(d/'test.log').read_text();print(r.returncode,log[-1500:]);assert r.returncode==0 and 'PASS65536bucket' in log and 'FAIL' not in log
