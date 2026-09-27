from pathlib import Path
import hashlib,json,re,shutil,subprocess,time,sys
source=Path(sys.argv[1]);dest=Path(sys.argv[2]);lib=Path('/Users/konstantinhossfeld/bluespec_compiler/lib/Bluesim');compiler='/opt/homebrew/opt/llvm/bin/clang++'
assert not dest.exists()
def hashes(root):return {str(f.relative_to(root)):hashlib.sha256(f.read_bytes()).hexdigest() for f in root.rglob('*') if f.is_file()}
before=hashes(source);shutil.copytree(source,dest);(dest/'production-manifest.json').write_text(json.dumps(before,indent=2))
commands=[];start=time.time()
for kind in ['PMU','MMU','IO','CU']:
 p=dest/'cxx'/f'mk{kind}Scheduler.cxx'
 if not p.exists():continue
 s=p.read_text();s='#include <cstdio>\n'+s
 literal=re.search(r'static std::string const (\w+)\("SCHED_NOTFIN ',s)[1]
 pattern=r'dollar_display\(sim_hdl,\s*this,.*?&'+literal+r',.*?\);'
 # Restrict search to the existing debug rule, avoiding earlier dollar_display calls.
 begin=s.index(f'void MOD_mk{kind}Scheduler::RL_sc_dbg_not_finished()');end=s.index('\n}\n',begin)+3;chunk=s[begin:end]
 match=re.search(pattern,chunk,re.S);assert match
 diagnostic='''{
  const unsigned diag_loc = INST_sc_relocated_location.METH_read();
  const unsigned diag_effective_loc = (diag_loc & 4096u) ? (diag_loc & 4095u) : PORT_location;
  const unsigned diag_mapped = INST_sc_presently_mapped.METH_read();
  const bool diag_ready = INST_sc_ready_fifo.METH_notEmpty();
  const unsigned long long diag_head = diag_ready ? INST_sc_ready_fifo.METH_first() : 0;
  std::printf("SCHED_STATE kind=KIND loc=(%u,%u) mappedValid=%u mappedSID=%u mappedOrder=%u resourceOrder=%u flush=%u deliveryNE=%u deliveryNF=%u requestNE=%u requestNF=%u readyNE=%u readySID=%u readyOrder=%u\\n", (diag_effective_loc>>6)&63u,diag_effective_loc&63u,(diag_mapped>>19)&1u,(diag_mapped>>3)&65535u,diag_mapped&7u,unsigned(INST_sc_resource_order_level.METH_read()),unsigned(INST_sc_flush_state.METH_read()),unsigned(INST_sc_delivery_fifo.METH_notEmpty()),unsigned(INST_sc_delivery_fifo.METH_notFull()),unsigned(INST_sc_request_from_ic.METH_notEmpty()),unsigned(INST_sc_request_from_ic.METH_notFull()),unsigned(diag_ready),unsigned((diag_head>>24)&65535u),unsigned(diag_head&7u));
  ORIGINAL
}'''.replace('KIND',kind).replace('ORIGINAL',match[0])
 chunk=chunk[:match.start()]+diagnostic+chunk[match.end():];s=s[:begin]+chunk+s[end:]
 begin=s.index(f'MOD_mk{kind}Scheduler::METH_next_config_get()');brace=s.index('{',begin)
 next_diag='''
  const unsigned diag_next_loc = INST_sc_relocated_location.METH_read();
  const unsigned diag_next_effective = (diag_next_loc & 4096u) ? (diag_next_loc & 4095u) : PORT_location;
  const unsigned long long diag_next_head = INST_sc_ready_fifo.METH_first();
  std::printf("SCHED_NEXT kind=KIND loc=(%u,%u) SID=%u order=%u resourceOrder=%u\\n",(diag_next_effective>>6)&63u,diag_next_effective&63u,unsigned((diag_next_head>>24)&65535u),unsigned(diag_next_head&7u),unsigned(INST_sc_resource_order_level.METH_read()));
'''.replace('KIND',kind)
 s=s[:brace+1]+next_diag+s[brace+1:];p.write_text(s)
 cmd=[compiler,'-fbracket-depth=4096','-O3','-Wall','-Wno-unused','-D_FILE_OFFSET_BITS=64','-O0','-I'+str(lib),'-Wno-uninitialized','-fPIC','-c','-o',str(p.with_suffix('.o')),str(p)];commands.append(cmd)
 with (dest/f'compile-{kind}.log').open('w') as log:subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True)
# Existing model.o already contains split schedule parts via ld -r.
objects=sorted((dest/'cxx').glob('*.o'));assert not any('.part.o' in str(p) for p in objects)
cmd=[compiler,'-fbracket-depth=4096','-O3','-Wall','-Wno-unused','-D_FILE_OFFSET_BITS=64','-dynamiclib','-fPIC','-exported_symbols_list',str(lib/'bs_mach-o_export_map.txt'),'-o',str(dest/'node.so'),*map(str,objects),str(dest/'node_bridge.o'),str(lib/'libbskernel.a'),str(lib/'libbsprim.a'),'-lm'];commands.append(cmd)
with (dest/'relink.log').open('w') as log:subprocess.run(cmd,stdout=log,stderr=subprocess.STDOUT,check=True)
assert hashes(source)==before,'Production cache changed'
(dest/'instrumentation.json').write_text(json.dumps({'production_cache':str(source),'source_unchanged':True,'commands':commands,'wall_seconds':time.time()-start,'patched_files':[f'cxx/mk{k}Scheduler.cxx' for k in ['PMU','MMU','IO','CU'] if (dest/'cxx'/f'mk{k}Scheduler.cxx').exists()]},indent=2));print(dest)
