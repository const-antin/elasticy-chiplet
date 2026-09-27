from pathlib import Path
import subprocess,os
b=Path('/tmp/pmu-build-profile');d=b/'split-tile-equivalence';d.mkdir(exist_ok=True)
for v,name in [('loops','OldBank'),('bitwise','NewBank')]:
 s=(b/f'split-tile-{v}/BankMicro.bsv').read_text().replace('package BankMicro;',f'package {name};').replace('mkBankMicro',f'mk{name}')
 (d/f'{name}.bsv').write_text(s)
s='''package BankEquivalence;
import OldBank::*;
import NewBank::*;
(* synthesize *) module mkBankEquivalence(Empty);
let old <- mkOldBank;
let candidate <- mkNewBank;
Reg#(UInt#(18)) cycle <- mkReg(0);
Reg#(Bit#(32)) random <- mkReg(32'h81234567);
rule drive;
old.drive(truncate(random),zeroExtend(random));
candidate.drive(truncate(random),zeroExtend(random));
random <= (random<<1) ^ (random[31]==1 ? 32'h04c11db7 : 0);
cycle<=cycle+1;
endrule
rule check(cycle>9);
if(old.counts!=candidate.counts) begin $display("FAIL counts cycle %d old %h new %h",cycle,old.counts,candidate.counts);$finish(1);end
if(old.contents(truncate(pack(cycle)))!=candidate.contents(truncate(pack(cycle)))) begin $display("FAIL memory cycle %d",cycle);$finish(1);end
if(cycle==131071) begin $display("PASS131072cycle comparisons");$finish(0);end
endrule
endmodule
endpackage
'''
(d/'BankEquivalence.bsv').write_text(s)
exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
common=[exe,'+RTS','-M512M','-RTS','-sim','-aggressive-conditions','-p','+:'+str(d),'-bdir',str(d),'-simdir',str(d)]
with (d/'test.log').open('w') as f:
 for c in [common+['-u','-g','mkBankEquivalence',str(d/'BankEquivalence.bsv')],common+['-e','mkBankEquivalence','-o',str(d/'test')],[str(d/'test')]]:
  r=subprocess.run(c,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  if r.returncode:break
log=(d/'test.log').read_text();print(r.returncode,log[-1800:]);assert r.returncode==0 and 'PASS131072cycle comparisons' in log and 'FAIL' not in log
