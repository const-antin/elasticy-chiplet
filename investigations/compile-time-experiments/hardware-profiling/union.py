from pathlib import Path
import subprocess,time,json,re
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for n in (16,64):
 for variant in ('tagged-wire','packed-wire'):
  for rep in range(2):
   d=b/f'union-{n}-{variant}-{rep}';d.mkdir(exist_ok=True)
   src='''package UnionMicro;
import Vector::*;
typedef union tagged {Bit#(256) Tile; Tuple2#(Bit#(32),Bool) Ref;} Data deriving(Bits,Eq,FShow);
typedef union tagged {Tuple3#(Data,UInt#(8),UInt#(8)) DataBody; void EndToken;} Body deriving(Bits,Eq,FShow);
typedef struct {Body body; UInt#(8) stream;} Message deriving(Bits,Eq,FShow);
interface Ifc;
method Action offer(Bit#(SizeOf#(Message)) inputBits);
method Bit#(256) result();
endinterface
(* synthesize *) module mkUnionMicro(Ifc);
'''
   if variant=='tagged-wire':src+='Wire#(Maybe#(Message)) inputMessage <- mkDWire(tagged Invalid);\n'
   else:src+='Wire#(Maybe#(Bit#(SizeOf#(Message)))) inputWire <- mkDWire(tagged Invalid);\nMaybe#(Message) inputMessage = unpack(pack(inputWire));\n'
   src+=f'Vector#({n},Reg#(Bit#(256))) results <- replicateM(mkReg(0));\n'
   src+=f'''for(Integer i=0;i<{n};i=i+1) begin
rule consume(inputMessage matches tagged Valid .cm &&& cm.body matches tagged DataBody {{.dataValue,.st,.tst}} &&& dataValue matches tagged Tile .tile &&& cm.stream==fromInteger(i));
results[i]<=tile ^ zeroExtend(pack(st)) ^ (zeroExtend(pack(tst)) << 8);
endrule
end
method Action offer(Bit#(SizeOf#(Message)) inputBits);
'''
   src+=('inputMessage <= tagged Valid unpack(inputBits);' if variant=='tagged-wire' else 'inputWire <= tagged Valid inputBits;')
   src+=f'''endmethod
method Bit#(256) result();
Bit#(256) out=0;
for(Integer i=0;i<{n};i=i+1) out=out^results[i];
return out;
endmethod
endmodule
endpackage
''';(d/'UnionMicro.bsv').write_text(src)
   cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkUnionMicro','-bdir',str(d),'-simdir',str(d),str(d/'UnionMicro.bsv')]
   start=time.monotonic()
   with (d/'build.log').open('w') as f:r=subprocess.run(cmd,stdout=f,stderr=subprocess.STDOUT)
   log=(d/'build.log').read_text();result={'n':n,'variant':variant,'rep':rep,'wall':time.monotonic()-start,'exit':r.returncode}
   for key,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
    m=re.search(pat,log);result[key]=int(m[1].replace(',','')) if m else None
   print(json.dumps(result),flush=True)
   with (b/'union-results.jsonl').open('a') as f:f.write(json.dumps(result)+'\n')
