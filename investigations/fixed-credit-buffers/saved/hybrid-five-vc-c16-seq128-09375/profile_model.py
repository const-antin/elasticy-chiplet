"""Passive generated-C++ endpoint/link trace; leaves hardware schedule unchanged."""
from pathlib import Path
import shutil,subprocess,json,hashlib,sys,os
root=Path(__file__).resolve().parents[4]; study=root/'example/out/issue52-study'
assert len(sys.argv)==3, 'Usage: profile_model.py MODEL_DIRECTORY FRESH_PROFILE_DIRECTORY'
src=Path(sys.argv[1]).resolve(); dst=Path(sys.argv[2]).resolve();assert not dst.exists(),dst
lib=Path(os.environ.get('BLUESIM_LIB','/Users/konstantinhossfeld/bluespec_compiler/lib/Bluesim'))
if not dst.exists():
 dst.mkdir();shutil.copytree(src/'cxx',dst/'cxx')
 for n in ['node','node_bridge.o','stackfix.dylib','model.json']:shutil.copy2(src/n,dst/n)
header=r'''
#include <cstdio>
#include "bluesim_kernel_api.h"
static unsigned long long hb(const tUWide& v,unsigned lo,unsigned n) {
 unsigned long long r=0;for(unsigned i=0;i<n;i++) r|=((unsigned long long)((v.data[(lo+i)/32]>>((lo+i)%32))&1))<<i;return r;
}
static void hk(const tUWide& k,unsigned off) {
 printf(" %llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu",hb(k,off+105,6),hb(k,off+99,6),hb(k,off+97,2),hb(k,off+91,6),hb(k,off+85,6),hb(k,off+69,16),hb(k,off+66,3),hb(k,off+64,2),hb(k,off,64));
}
static void he(Module* m,const char* e,const tUWide& k,const tUWide& p) {
 printf("HP %llu %s",(unsigned long long)bk_now(m->sim_hdl)/10,e);hk(k,0);printf(" %llu\n",hb(p,1055,3));
}
static void hf(Module* m,const char* e,const tUWide& f,int loc=-1,int dir=-1) {
 printf("HP %llu %s",(unsigned long long)bk_now(m->sim_hdl)/10,e);hk(f,1254);printf(" %llu %llu %llu %d %d\n",hb(f,1055,3),hb(f,1126,64),hb(f,1058,1),loc,dir);
}
'''
patches={
 'mkHybridSystemSource':{'put(tUWide ARG_put_payload)':'he(this,"PUT",INST_source_key.METH_read(),ARG_put_payload);', 'data_out_ack()':'hf(this,"INJ",INST_source_stage_rv.METH_port0__read());'},
 'mkHybridSystemDestination':{'put(tUWide ARG_put_flit)':'hf(this,"ARR",ARG_put_flit);','data_out_ack()':'he(this,"CON",INST_destination_accounting_active_key.METH_read(),INST_destination_payload.METH_first());'},
 'mkHybridVCRouterCore':{f'mesh_out_{i}_ack()':f'if(bk_now(sim_hdl)/10>=10000 && bk_now(sim_hdl)/10<15000) hf(this,"LINK",INST_selected_{i}.METH_wget(),INST_relocated.METH_read(),{i});' for i in range(4)}
}
for name,methods in patches.items():
 text=(src/'cxx'/f'{name}.cxx').read_text();text=header+'\n'+text
 # Header must follow generated includes for tUWide/Module types.
 text=text.replace(header+'\n','',1); pos=text.index('/* Literal declarations */');text=text[:pos]+header+text[pos:]
 for method,code in methods.items():
  marker=f'void MOD_{name}::METH_{method}\n{{';assert text.count(marker)==1,marker
  text=text.replace(marker,marker+'\n  '+code,1)
 path=dst/'cxx'/f'{name}.cxx';path.write_text(text)
 subprocess.run(['/usr/bin/clang++','-O0','-w','-D_FILE_OFFSET_BITS=64','-fPIC','-I'+str(lib),'-c',str(path),'-o',str(path.with_suffix('.o'))],check=True)
subprocess.run(['/usr/bin/clang++','-dynamiclib','-o',str(dst/'node.so'),*[str(p) for p in sorted((dst/'cxx').glob('*.o'))],str(dst/'node_bridge.o'),str(lib/'libbskernel.a'),str(lib/'libbsprim.a'),'-lpthread'],check=True)
m=json.loads((dst/'model.json').read_text());m['instrumentation']='passive generated-C++ committed endpoint and link events';m['artifact_sha256']={n:hashlib.sha256((dst/n).read_bytes()).hexdigest() for n in ['node','node.so','stackfix.dylib']};(dst/'model.json').write_text(json.dumps(m,indent=2)+'\n')
print(dst)
