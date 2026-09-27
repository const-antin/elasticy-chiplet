from pathlib import Path
import subprocess,shutil,os
b=Path('/tmp/pmu-build-profile');d=b/'meta-equivalence';d.mkdir(exist_ok=True);exe='/Users/konstantinhossfeld/bluespec_compiler/bin/bsc';srcroot=b/'baseline/src'
for f in (b/'meta-4-inline').glob('*.bo'):
 if f.name!='MetaMicro.bo':shutil.copy2(f,d/f.name)
shutil.copy2(b/'baseline/layout/NodeLayout.bsv',d/'NodeLayout.bsv')
src='package MetaEquivalence;\nimport Vector::*;\nimport Parameters::*;\nimport Types::*;\nimport MetaControlTypes::*;\n'
s=(srcroot/'SCU/Operators/UnifiedMeta.bsv').read_text();fn=s[s.index('function ChannelMessageBits metaRender'):];fn=fn[:fn.index('endfunction')+11]
src+=fn.replace('metaRender','oldRender')+'\n(* noinline *)\n'+fn.replace('metaRender','newRender')+'''
(* synthesize *) module mkMetaEquivalence(Empty);
Reg#(UInt#(17)) count <- mkReg(0);
Reg#(UInt#(32)) raw_differences <- mkReg(0);
Reg#(Bit#(32)) random <- mkReg(32'h78123456);
rule check;
Vector#(NUM_PORTS,Maybe#(ChannelMessageBits)) inputs=newVector;
for(Integer i=0;i<valueOf(NUM_PORTS);i=i+1) begin
ChannelMessage m=unpack(0);
m.id.pid=fromInteger(i);
m.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(random+fromInteger(i)),truncate(count),0);
if(pack(count)[1:0]==1) m.body=tagged Tag_Data tuple3(tagged Tag_Ref tuple2(zeroExtend(random),pack(count)[2]==1),truncate(count),0);
if(pack(count)[1:0]==2) m.body=tagged Tag_EndToken;
inputs[i]=random[i]==1 ? tagged Valid pack(m) : tagged Invalid;
end
MetaResult result=unpack(0);
result.payload=unpack(truncate(pack(count%5)));
result.reference_op=unpack(truncate(pack(count%3)));
result.input_port=truncate(count);
result.value=zeroExtend(random);
result.st=truncate(count);result.tst=0;
let oldBits=oldRender(result,unpack(random[0:0]),inputs);
let newBits=newRender(result,unpack(random[0:0]),inputs);
ChannelMessage oldMessage=unpack(oldBits);ChannelMessage newMessage=unpack(newBits);
if(oldMessage!=newMessage) $fatal(1,"Meta render mismatch case %0d",count);
if(oldBits!=newBits) raw_differences<=raw_differences+1;
random <= (random<<1) ^ (random[31]==1 ? 32'h04c11db7 : 0);
if(count==65535) begin $display("PASS65536MetaRendercomparisons raw_padding_differences=%0d",raw_differences);$finish(0);end
count<=count+1;
endrule
endmodule
endpackage
''';(d/'MetaEquivalence.bsv').write_text(src)
paths=[str(srcroot)]+[str(x) for x in srcroot.rglob('*') if x.is_dir()]
common=[exe,'+RTS','-M512M','-RTS','-sim','-cpp','-Xcpp','-Wno-invalid-pp-token','-D','CHIPLET_SYSTEM','-D','CHIPLET_GRID_N=1','-D','SIM_SCALAR_BITS=1','-D','NODE_LAYOUT','-p','+:'+':'.join(paths),'-bdir',str(d),'-simdir',str(d)]
commands=[common+['-u','-g','mkMetaEquivalence',str(d/'MetaEquivalence.bsv')],common+['-e','mkMetaEquivalence','-o',str(d/'test')],[str(d/'test')]]
with (d/'test.log').open('w') as f:
 for c in commands:
  r=subprocess.run(c,cwd=d,env=dict(os.environ,LC_ALL='C'),stdout=f,stderr=subprocess.STDOUT)
  if r.returncode:break
print(r.returncode,(d/'test.log').read_text()[-1600:])
