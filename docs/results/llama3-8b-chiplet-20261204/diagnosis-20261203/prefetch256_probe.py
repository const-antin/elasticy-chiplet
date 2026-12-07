from pathlib import Path
import ctypes as C,json,os,collections
B=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129');R=B/'whole-tile-ooc-20261202/cases/256/run';D=B/'diagnostic-20261203/prefetch-probe';D.mkdir(exist_ok=True);cfg=json.loads((R/'runtime.json').read_text());os.chdir(cfg['data_dir'])
class Frame(C.Structure):
 _fields_=[(k,C.c_uint32) for k in ['opcode','input_mask','ready','accepted','output_mask','status']]+[('cycle',C.c_uint64),('inputs',(C.c_uint32*64)*4),('outputs',(C.c_uint32*64)*4)]
libs={}
def create(i,label):
 n=cfg['nodes'][i];path=n['model']
 if path not in libs:
  l=C.CDLL(path);l.native_create.argtypes=[C.POINTER(C.c_uint32),C.c_char_p,C.c_char_p,C.c_uint32];l.native_create.restype=C.c_void_p;l.native_step.argtypes=[C.c_void_p,C.POINTER(Frame)];l.native_step.restype=C.c_int;l.native_error.argtypes=[C.c_void_p];l.native_error.restype=C.c_char_p;l.native_destroy.argtypes=[C.c_void_p];libs[path]=l
 l=libs[path];h=l.native_create((C.c_uint32*512)(*n['config']),str(D/(label+'.log')).encode(),n.get('file_path','').encode(),1);assert h
 return l,h
def step(l,h,opcode=0,token=None,ready=15):
 f=Frame();f.opcode=opcode;f.ready=ready
 if token is not None:f.input_mask=1;f.inputs[0][:]=token
 assert l.native_step(h,C.byref(f))==0,l.native_error(h);return f
l,h=create(6346,'reader');assert step(l,h,1).status&1;tokens=[]
for t in range(3000):
 f=step(l,h)
 if f.output_mask&1:tokens.append(list(f.outputs[0]))
 if f.status&2:break
step(l,h,2);l.native_destroy(h);assert len(tokens)==513,len(tokens)
results=[]
for name,hold,interval in [('stream',0,1),('hold',4000,1),('slow',0,14),('late_slow',4000,14)]:
 l,h=create(158528,name);assert step(l,h,1).status&1;k=0;got=[];done=False
 for t in range(20000):
  f=step(l,h,token=tokens[k] if k<len(tokens) else None,ready=1 if t>=hold and t%interval==0 else 0)
  if f.accepted&1:k+=1
  if f.output_mask&1:got.append(list(f.outputs[0]))
  if f.status&2:done=True;break
 step(l,h,2);l.native_destroy(h);d=dict(case=name,accepted=k,outputs=len(got),done=done,cycles=t+1,exact=got==tokens);results.append(d);print(json.dumps(d),flush=True)
(D/'result.json').write_text(json.dumps(results,indent=2))
