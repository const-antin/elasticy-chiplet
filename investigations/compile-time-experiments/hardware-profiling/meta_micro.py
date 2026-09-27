from pathlib import Path
import subprocess,time,json,re,shutil,os
b=Path('/tmp/pmu-build-profile');exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc';srcroot=b/'baseline/src'
s=(srcroot/'SCU/Operators/UnifiedMeta.bsv').read_text();fn=s[s.index('function ChannelMessageBits metaRender'):];fn=fn[:fn.index('endfunction')+11]
for count in (4,12):
 for variant in ('inline','noinline'):
  d=b/f'meta-{count}-{variant}';d.mkdir(exist_ok=True);shutil.copy2(b/'baseline/layout/NodeLayout.bsv',d/'NodeLayout.bsv')
  src='''package MetaMicro;
import Vector::*;
import Parameters::*;
import Types::*;
import MetaControlTypes::*;
'''+('(* noinline *)\n' if variant=='noinline' else '')+fn+f'''
interface Ifc;
method Vector#({count},ChannelMessageBits) render(Vector#({count},MetaResult) results, Scalar fill, Vector#(NUM_PORTS,Maybe#(ChannelMessageBits)) inputs);
endinterface
(* synthesize *) module mkMetaMicro(Ifc);
method Vector#({count},ChannelMessageBits) render(Vector#({count},MetaResult) results, Scalar fill, Vector#(NUM_PORTS,Maybe#(ChannelMessageBits)) inputs);
Vector#({count},ChannelMessageBits) values=newVector;
for(Integer i=0;i<{count};i=i+1) values[i]=metaRender(results[i],fill,inputs);
return values;
endmethod
endmodule
endpackage
''';(d/'MetaMicro.bsv').write_text(src)
  paths=[str(srcroot)]+[str(x) for x in srcroot.rglob('*') if x.is_dir()]
  cmd=['/usr/bin/time','-l',exe,'+RTS','-s','-M512M','-RTS','-sim','-cpp','-Xcpp','-Wno-invalid-pp-token','-u','-v','-show-stats','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=1','-D','SIM_SCALAR_BITS=1','-D','NODE_LAYOUT','-p','+:'+':'.join(paths),'-g','mkMetaMicro','-bdir',str(d),'-simdir',str(d),str(d/'MetaMicro.bsv')];t=time.monotonic()
  with (d/'build.log').open('w') as f:r=subprocess.run(cmd,cwd=d,env=dict(os.environ,LC_ALL="C"),stdout=f,stderr=subprocess.STDOUT)
  log=(d/'build.log').read_text();row={'calls':count,'variant':variant,'wall':time.monotonic()-t,'exit':r.returncode}
  for k,pat in [('allocated',r'([\d,]+) bytes allocated'),('residency',r'([\d,]+) bytes maximum residency'),('rss',r'(\d+)  maximum resident set size')]:
   m=re.search(pat,log);row[k]=int(m[1].replace(',','')) if m else None
  print(json.dumps(row),flush=True)
  with (b/'meta-results.jsonl').open('a') as f:f.write(json.dumps(row)+'\n')
