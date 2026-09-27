from pathlib import Path
import subprocess,time,json,re
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for n in (4,16):
 for v in ('action-union','explicit-owner'):
  d=b/f'ack-{n}-{v}';d.mkdir(exist_ok=True)
  src=f'''package AckMicro;
import Vector::*;
interface Ifc;
method Action offer(Vector#({n},Maybe#(Bit#(256))) data, UInt#(TLog#({n})) selected);
method Vector#({n},UInt#(32)) counts();
method Bit#(256) outputData();
endinterface
(* synthesize *) module mkAckMicro(Ifc);
Vector#({n},Reg#(UInt#(32))) counters <- replicateM(mkReg(0));
Wire#(Vector#({n},Maybe#(Bit#(256)))) data <- mkDWire(replicate(tagged Invalid));
Wire#(UInt#(TLog#({n}))) selected <- mkDWire(0);
Reg#(Bit#(256)) outputReg <- mkReg(0);
'''
  if v=='action-union':src+=f'''function Maybe#(Tuple2#(Bit#(256),Action)) choice(Integer i);
Maybe#(Tuple2#(Bit#(256),Action)) out=tagged Invalid;
if(data[i] matches tagged Valid .payload) out=tagged Valid tuple2(payload, action counters[i]<=counters[i]+1; endaction);
return out;
endfunction
rule consume;
Vector#({n},Maybe#(Tuple2#(Bit#(256),Action))) choices=genWith(choice);
if(choices[selected] matches tagged Valid {{.payload,.ack}}) begin outputReg<=payload;ack();end
endrule
'''
  else:src+=f'''rule consume;
if(data[selected] matches tagged Valid .payload) begin
 outputReg<=payload;
 for(Integer i=0;i<{n};i=i+1) if(selected==fromInteger(i)) counters[i]<=counters[i]+1;
end
endrule
'''
  src+=f'''method Action offer(Vector#({n},Maybe#(Bit#(256))) incoming, UInt#(TLog#({n})) select);
data<=incoming; selected<=select;
endmethod
method Vector#({n},UInt#(32)) counts();
Vector#({n},UInt#(32)) values=newVector;
for(Integer i=0;i<{n};i=i+1) values[i]=counters[i];
return values;
endmethod
method Bit#(256) outputData()=outputReg;
endmodule
endpackage
''';(d/'AckMicro.bsv').write_text(src)
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkAckMicro','-bdir',str(d),'-simdir',str(d),str(d/'AckMicro.bsv')];start=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'n':n,'variant':v,'wall':time.monotonic()-start,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'ack-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
