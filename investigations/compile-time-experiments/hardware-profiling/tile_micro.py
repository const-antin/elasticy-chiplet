from pathlib import Path
import subprocess,time,json,re,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
for count in (4,16):
 for variant in ('loops','bitwise'):
  d=b/f'tile-{count}-{variant}';d.mkdir(exist_ok=True)
  body='''Bit#(256) out=0;
for(Integer i=0;i<256;i=i+1) begin
Int#(1) a=unpack(x[i:i]);Int#(1) b=unpack(y[i:i]);out[i:i]=pack(a+b);
end
return out;''' if variant=='loops' else 'return x ^ y;'
  src='package TileMicro;\nimport Vector::*;\nfunction Bit#(256) addTile(Bit#(256) x,Bit#(256) y);\n'+body+'\nendfunction\n'+f'''
interface Ifc;
method Vector#({count},Bit#(256)) sum(Vector#({count},Bit#(256)) a,Vector#({count},Bit#(256)) b);
endinterface
(* synthesize *) module mkTileMicro(Ifc);
method Vector#({count},Bit#(256)) sum(Vector#({count},Bit#(256)) a,Vector#({count},Bit#(256)) b);
Vector#({count},Bit#(256)) result=newVector;
for(Integer i=0;i<{count};i=i+1) result[i]=addTile(a[i],b[i]);
return result;
endmethod
endmodule
endpackage
''';(d/'TileMicro.bsv').write_text(src)
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-M512M','-RTS','-sim','-u','-g','mkTileMicro','-bdir',str(d),'-simdir',str(d),str(d/'TileMicro.bsv')];t=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'calls':count,'variant':variant,'wall':time.monotonic()-t,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'tile-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
