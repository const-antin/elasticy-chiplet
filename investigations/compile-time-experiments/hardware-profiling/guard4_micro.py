from pathlib import Path
import subprocess,time,json,re,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for variant in ('route-inline','route-noinline'):
 d=b/f'guard4-{variant}';d.mkdir(exist_ok=True)
 src='''package BankMicro;
import Vector::*;
import RegFile::*;
import FIFOF::*;
interface Ifc;
method Action drive(Bit#(16) control,Bit#(32) value);
method Tuple2#(UInt#(32),UInt#(32)) counts();
method Tuple2#(Bit#(32),Bit#(32)) contents(Bit#(3) address);
endinterface
(* synthesize *) module mkBankMicro(Ifc);
RegFile#(Bit#(3),Bit#(32)) head <- mkRegFileFull;
RegFile#(Bit#(3),Bit#(32)) body <- mkRegFileFull;
Reg#(UInt#(4)) init <- mkReg(0);
Wire#(Bit#(16)) control <- mkDWire(0);
Wire#(Bit#(32)) value <- mkDWire(0);
Reg#(UInt#(32)) count0 <- mkReg(0);Reg#(UInt#(32)) count1 <- mkReg(0);
FIFOF#(Bool) completed0 <- mkSizedFIFOF(2);FIFOF#(Bool) completed1 <- mkSizedFIFOF(2);
rule initialize(init<8); head.upd(truncate(pack(init)),0);body.upd(truncate(pack(init)),0);init<=init+1;endrule
rule drain0(control[14]==1);completed0.deq;endrule
rule drain1(control[15]==1);completed1.deq;endrule
'''
 if True:src+='''function Action writeKind(Bit#(4) address,Bit#(32) datum);
action
(* split *) if(address[3]==0) head.upd(address[2:0],datum);else body.upd(address[2:0],datum);
endaction
endfunction
'''
 else:src+='''Wire#(Maybe#(Tuple2#(Bit#(3),Bit#(32)))) headWrite <- mkDWire(tagged Invalid);
Wire#(Maybe#(Tuple2#(Bit#(3),Bit#(32)))) bodyWrite <- mkDWire(tagged Invalid);
function Action writeKind(Bit#(4) address,Bit#(32) datum);
action
if(address[3]==0) headWrite<=tagged Valid tuple2(address[2:0],datum);else bodyWrite<=tagged Valid tuple2(address[2:0],datum);
endaction
endfunction
rule writeHead(headWrite matches tagged Valid {.address,.datum});head.upd(address,datum);endrule
rule writeBody(bodyWrite matches tagged Valid {.address,.datum});body.upd(address,datum);endrule
'''
 src+='''(* descending_urgency="producer0,producer1" *)
rule producer0(init==8 && control[0]==1);
for(Integer k=0;k<4;k=k+1) if(control[3:2]==fromInteger(k)) writeKind(control[8:5]+fromInteger(k),value+fromInteger(k));
count0<=count0+1;completed0.enq(True);
endrule
rule producer1(init==8 && control[1]==1);
for(Integer k=0;k<4;k=k+1) if(control[6:5]==fromInteger(k)) writeKind(control[11:8]+fromInteger(k),value^fromInteger(k));
count1<=count1+1;completed1.enq(True);
endrule
method Action drive(Bit#(16) c,Bit#(32) v);control<=c;value<=v;endmethod
method Tuple2#(UInt#(32),UInt#(32)) counts()=tuple2(count0,count1);
method Tuple2#(Bit#(32),Bit#(32)) contents(Bit#(3) address)=tuple2(head.sub(address),body.sub(address));
endmodule
endpackage
''';
 fn='''function Bit#(4) mapped(Bit#(4) x);
Bit#(4) result=0;
for(Integer i=0;i<16;i=i+1) if(x==fromInteger(i)) result=fromInteger((i*7+3)%16);
return result;
endfunction
'''
 if variant=='route-noinline':fn='(* noinline *)\n'+fn
 src=src.replace('interface Ifc;',fn+'interface Ifc;')
 src=src.replace('writeKind(control[8:5]+fromInteger(k)', 'writeKind(mapped(control[8:5])+fromInteger(k)').replace('writeKind(control[11:8]+fromInteger(k)', 'writeKind(mapped(control[11:8])+fromInteger(k)')
 (d/'BankMicro.bsv').write_text(src)
 cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-M512M','-RTS','-sim','-u','-aggressive-conditions','-show-schedule','-g','mkBankMicro','-bdir',str(d),'-simdir',str(d),'-info-dir',str(d),str(d/'BankMicro.bsv')];t=time.monotonic()
 with (d/'build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT,timeout=60)
 log=(d/'build.log').read_text();row={'variant':variant,'wall':time.monotonic()-t,'exit':r.returncode}
 if (d/'mkBankMicro.sched').exists():row['rules']=len(re.findall(r'^Rule:',(d/'mkBankMicro.sched').read_text(),re.M))
 for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
  m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
 print(json.dumps(row),flush=True)
 with (b/'guard4-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
