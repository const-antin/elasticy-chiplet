#!/usr/bin/env python3
from pathlib import Path
import os,re,subprocess,sys
DECL='''
#include <cstdio>
#include <cstdint>
extern uint64_t pmu_obs_copy_time, pmu_obs_flip_time;
extern unsigned pmu_obs_copy_vp, pmu_obs_copy_set, pmu_obs_copy_addr, pmu_obs_copy_nk;
extern bool pmu_obs_copy_pending;
'''
DEF='''
uint64_t pmu_obs_copy_time=0, pmu_obs_flip_time=0;
unsigned pmu_obs_copy_vp=0, pmu_obs_copy_set=0, pmu_obs_copy_addr=0, pmu_obs_copy_nk=0;
bool pmu_obs_copy_pending=false;
'''
def instrument_function(s,name,head='',tail=''):
 marker='void MOD_mkSynthBSV_PMU::'+name+'()\n{';assert s.count(marker)==1,name
 start=s.index(marker);end=s.find('\nvoid ',start+len(marker));end=len(s) if end<0 else end
 body=s[start:end];pos=body.rfind('\n}');assert pos>=0
 body=body[:pos]+tail+body[pos:];body=body.replace(marker,marker+'\n'+head,1)
 return s[:start]+body+s[end:]
for arg in sys.argv[1:]:
 p=Path(arg)
 if p.name not in ('mkSynthBSV_PMU.cxx','mkPMULinkMigrationTest.cxx','model_mkPMULinkMigrationTest.cxx'):continue
 s=p.read_text()
 if 'PMU_MIGRATION_OBSERVER_PATCH' in s:continue
 s='// PMU_MIGRATION_OBSERVER_PATCH: printf and memory peek only\n'+DECL+s
 if p.name=='mkSynthBSV_PMU.cxx':
  s=DECL+DEF+s
  head='''  if (INST_pmu_rg_evict_idx.METH_read()==7) {
    pmu_obs_copy_time=bk_now(sim_hdl); pmu_obs_copy_vp=INST_pmu_rg_evict_vp.METH_read();
    pmu_obs_copy_set=INST_pmu_rg_evict_dst_set.METH_read(); pmu_obs_copy_addr=(pmu_obs_copy_set<<3)|7;
    pmu_obs_copy_nk=INST_pmu_rg_evict_saved_nk.METH_read(); pmu_obs_copy_pending=true;
    std::fprintf(stderr,"MIG_COPY_REQUEST time=%llu vp=%u dst_set=%u idx=7 NK=%u\\n",(unsigned long long)pmu_obs_copy_time,pmu_obs_copy_vp,pmu_obs_copy_set,pmu_obs_copy_nk);
  }
'''
  s=instrument_function(s,'RL_pmu_do_eviction_finish_step',head=head)
  head='''  pmu_obs_flip_time=bk_now(sim_hdl);
  std::fprintf(stderr,"MIG_MAP_FLIP_REQUEST time=%llu vp=%u src_set=%u dst_set=%u\\n",(unsigned long long)pmu_obs_flip_time,(unsigned)INST_pmu_rg_evict_vp.METH_read(),(unsigned)INST_pmu_rg_evict_src_set.METH_read(),(unsigned)INST_pmu_rg_evict_dst_set.METH_read());
'''
  s=instrument_function(s,'RL_pmu_do_eviction_complete',head=head)
  for suffix in ('T','F'):
   head='''  { uint64_t raw=INST_pmu_link_upd_fifo.METH_first(); unsigned vp=(raw>>24)&2047; unsigned idx=(raw>>21)&7; unsigned map=INST_pmu_v2p_C.METH_sub(vp);
    std::fprintf(stderr,"MIG_APPLY_LINK time=%llu branch='''+suffix+''' prev_vp=%u idx=%u NK=%u next_ref=%u mapping=%u tier=%u evicting=%u evict_vp=%u evict_phase=%u\\n",(unsigned long long)bk_now(sim_hdl),vp,idx,(unsigned)(raw&3),(unsigned)((raw>>2)&524287),map,(map>>10)&1,(unsigned)INST_pmu_rg_evicting.METH_read(),(unsigned)INST_pmu_rg_evict_vp.METH_read(),(unsigned)INST_pmu_rg_evict_phase.METH_read()); }
'''
   s=instrument_function(s,'RL_pmu_apply_link_update_'+suffix,head=head)
 elif p.name=='mkPMULinkMigrationTest.cxx':
  needle='void MOD_mkPMULinkMigrationTest::RL_tick()\n{';assert s.count(needle)==1
  head='''
  if (pmu_obs_copy_time) {
    if (INST_rmu_pmu.INST_pmu_link_upd_fifo.METH_notEmpty()) {
      uint64_t raw=INST_rmu_pmu.INST_pmu_link_upd_fifo.METH_first();
      if (((raw>>24)&2047)==0 && ((raw>>21)&7)==7 && (raw&3)==3) {
        unsigned m=INST_rmu_pmu.INST_pmu_v2p_C.METH_sub(0);
        std::fprintf(stderr,"MIG_PENDING_PATCH time=%llu mapping=%u valid=%u kind=%u evicting=%u evict_vp=%u phase=%u\\n",(unsigned long long)bk_now(sim_hdl),m,(m>>11)&1,(m>>10)&1,(unsigned)INST_rmu_pmu.INST_pmu_rg_evicting.METH_read(),(unsigned)INST_rmu_pmu.INST_pmu_rg_evict_vp.METH_read(),(unsigned)INST_rmu_pmu.INST_pmu_rg_evict_phase.METH_read());
      }
    }
    unsigned map=INST_rmu_pmu.INST_pmu_v2p_B.METH_sub(0);
    std::fprintf(stderr,"MIG_CLOCK time=%llu cycle=%u target_vp=0 mapping=%u tier=%u last_copy_time=%llu last_flip_time=%llu\\n",(unsigned long long)bk_now(sim_hdl),(unsigned)INST_cycle.METH_read(),map,(map>>10)&1,(unsigned long long)pmu_obs_copy_time,(unsigned long long)pmu_obs_flip_time);
  }
'''
  s=s.replace(needle,needle+head,1)
 else:
  needle='INST_top.INST_rmu_pmu.INST_pmu_oc_nk_bram_memory.clkA((tUInt8)1u, (tUInt8)1u);';assert s.count(needle)==1
  tail='''
  if (pmu_obs_copy_pending && bk_now(simHdl)>=pmu_obs_copy_time) {
    const unsigned int* value=INST_top.INST_rmu_pmu.INST_pmu_oc_nk_bram_memory.data_index(pmu_obs_copy_addr);
    std::fprintf(stderr,"MIG_PHYSICAL_NK_COMMIT time=%llu request_time=%llu vp=%u dst_set=%u idx=7 requested_NK=%u observed_NK=%u\\n",(unsigned long long)bk_now(simHdl),(unsigned long long)pmu_obs_copy_time,pmu_obs_copy_vp,pmu_obs_copy_set,pmu_obs_copy_nk,value?(*value&3):99);
    pmu_obs_copy_pending=false;
  }
'''
  s=s.replace(needle,needle+tail,1)
 p.write_text(s)
sys.exit(subprocess.call([os.environ.get('PMU_REAL_CXX', 'clang++')]+sys.argv[1:]))
