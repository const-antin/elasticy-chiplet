from pathlib import Path
import subprocess,time,json,re,shutil
root=Path('/Users/konstantinhossfeld/git/kunle/elasticy-integrated/.worktrees/new-models-main-integration')
base=Path('/tmp/pmu-build-profile');bsc='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc'
layouts={}
for p in (root/'elasticy/sim/dam/artifacts/node-cache').glob('.*-*/layout/NodeLayout.bsv'):
 s=p.read_text(); m=re.search(r'typedef (\d+) LAYOUT_NUM_NEIGHBOR_ENDPOINTS',s)
 if not m:continue
 n=int(m[1])
 if n in (5,6):layouts[n]=p
for n in (5,6):
 for calls in (1,11):
  for variant in ('baseline','packed-route'):
   d=base/f'route-{n}-{calls}-{variant}'; d.mkdir(exist_ok=True);shutil.copy2(layouts[n],d/'NodeLayout.bsv')
   s=(base/variant/'src/SMU/PMUTypes.bsv').read_text();f=s[s.index('function Maybe#(PMUDir) routingDirection'):];f=f[:f.index('`else')]+ 'endfunction\n';f=f.replace('`ifdef NODE_LAYOUT','')
   source='package Micro;\nimport Vector::*;\nimport NodeLayout::*;\ntypedef UInt#(3) PMUCoord;\ntypedef enum { DIR_N, DIR_S, DIR_W, DIR_E } PMUDir deriving (Bits, Eq, FShow);\n'+f+f'''interface RouteIfc;
method Vector#({calls},Maybe#(PMUDir)) routes(Vector#({calls},Tuple4#(PMUCoord,PMUCoord,PMUCoord,PMUCoord)) ins);
endinterface
(* synthesize *) module mkMicro(RouteIfc);
method Vector#({calls},Maybe#(PMUDir)) routes(Vector#({calls},Tuple4#(PMUCoord,PMUCoord,PMUCoord,PMUCoord)) ins);
Vector#({calls},Maybe#(PMUDir)) result = newVector;
for(Integer i=0;i<{calls};i=i+1) begin
match {{.fx,.fy,.tx,.ty}} = ins[i]; result[i]=routingDirection(fx,fy,tx,ty);
end
return result;
endmethod
endmodule
endpackage
'''
   (d/'Micro.bsv').write_text(source)
   command=['/usr/bin/time','-l',bsc,'+RTS','-s','-RTS','-sim','-u','-v','-show-stats','-g','mkMicro','-p','+:'+str(d),'-bdir',str(d),'-simdir',str(d),str(d/'Micro.bsv')]
   start=time.monotonic()
   with (d/'build.log').open('w') as log:r=subprocess.run(command,stdout=log,stderr=subprocess.STDOUT)
   result={'n':n,'calls':calls,'variant':variant,'wall':time.monotonic()-start,'exit':r.returncode};print(json.dumps(result),flush=True)
   with (base/'micro-results.jsonl').open('a') as out:out.write(json.dumps(result)+'\n')
