from pathlib import Path
from concurrent.futures import ThreadPoolExecutor
import subprocess,json,time,re,os,sys
p=Path('/tmp/gpt-oss-psg-tiles-128k');q=p/'patched-link-v2';c=q/'cxx';lib=Path('/Users/hossfeld/.local/opt/bsc/lib/Bluesim')
def run(cmd):
 print('COMMAND',json.dumps(list(map(str,cmd))),flush=True)
 subprocess.run(list(map(str,cmd)),check=True)
def compile_one(name):
 t=time.time();src=c/name;obj=src.with_suffix('.part.o')
 run(['/usr/bin/clang++','-fbracket-depth=4096','-fno-strict-aliasing','-O0','-Wall','-Wno-unused','-D_FILE_OFFSET_BITS=64','-I'+str(lib),'-Wno-uninitialized','-fPIC','-c','-I'+str(c),'-o',obj,src])
 print(name,'completed',time.time()-t,'seconds',flush=True)
 return obj
if '--link-only' not in sys.argv:
 with ThreadPoolExecutor(max_workers=2) as pool:list(pool.map(compile_one,['schedule_part_38.cxx','model_mkDamNode.cxx']))
parts=[f.with_suffix('.part.o') for f in sorted(c.glob('schedule_part_*.cxx'))]+[c/'model_mkDamNode.part.o']
assert len(parts)==40 and all(f.exists() for f in parts)
run(['ld','-r','-o',c/'model_mkDamNode.o',*parts])
objects=(c/'compile_mkDamNode.mk').read_text().splitlines()[0].split()[1:]
assert all(Path(f).exists() for f in objects)
run(['/usr/bin/clang++','-dynamiclib','-fPIC','-exported_symbols_list',lib/'bs_mach-o_export_map.txt','-o',q/'node.so',*objects,p/'model/node_bridge.o',lib/'libbskernel.a',lib/'libbsprim.a','-lm'])
run(['strip','-u','-x',q/'node.so'])
src=(c/'model_mkDamNode.cxx').read_text();m=re.search(r'get_creation_time\(\)\s*\{[\s\S]*?return\s+(\d+)',src);assert m
launcher=Path('/tmp/gpt-oss-comm-psg-gridn1-probe/model/node').read_text();launcher=re.sub(r'--creation_time \d+', '--creation_time '+m.group(1),launcher)
(q/'node').write_text(launcher);(q/'node').chmod(0o755)
print('O0 resume and native link completed',flush=True)
d=json.loads((q/'o0-restart.json').read_text());d['finished']=time.time();d['wall_seconds']=d['finished']-d['started'];(q/'o0-restart.json').write_text(json.dumps(d,indent=2)+'\n')
