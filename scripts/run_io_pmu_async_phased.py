#!/usr/bin/env python3
"""Reproduce phase-ranked, multi-context IO loading inside the existing PMU SRAM.
Native component tests only: no full-layer MBU or DRAM-occupancy claim.
"""
import argparse,hashlib,json,re
from pathlib import Path
import run_io_pmu_shared_storage as hw
from audit_io_prefetch_issue import audit as audit_issue
TOP='mkIOPmuAsyncFullPayloadTest'
DEFINES=' -D DAM_PHASED_READS -D DAM_PHASED_CONFIG -D DAM_SPLIT_LOWER -D RAMULATOR_IO -D IO_ASYNC_DIAGNOSTICS'

def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def inputs():
 paths=[p for tree in ('src','res','bsc-contrib/Libraries') for p in (hw.E/tree).rglob('*') if p.is_file() and p.suffix in ('.bsv','.bsvh','.h','.c','.cpp','.cxx','.mk')]
 paths += [hw.E/'test/SCU/Groups/IOPmuAsyncFullPayloadTest.bsv']
 return {'definitions':hw.DEFS,'source_sha256':{str(p.relative_to(hw.E)):sha(p) for p in sorted(set(paths))}}
def verify(mode,s):
 assert 'PASS IO_PMU_ASYNC_FULL_PAYLOAD' in s
 for marker in ['ASYNC_ISSUE ','ASYNC_SRAM ','ASYNC_GROUP ']:assert marker in s,marker
 pre=[int(o) for t,o in re.findall(r'DB_STORE cycle=(\d+) config=1 port=\d+ end=0 occupied=(\d+)',s) if int(t)<2000]
 short=mode.startswith('short')
 assert len(pre)==(64 if short else 1024),'B was not prefetched before A became ready'
 successor=[int(k) for t,k in re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=\d+ end=0 occupied=\d+',s) if int(t)<2000]
 assert len(successor)==(128 if short else 1024)
 request_audit=audit_issue(s)
 assert set(request_audit['counts'])<= {'issued','no_matching_read_credit','no_reserved_pmu_capacity_available','unexplained_ready_permitted_gap'},request_audit['counts']
 # Keep isolated context-transition gaps visible; long streams must sustain II=1.
 gaps=[x for x in request_audit['intervals'] if x['reason']=='unexplained_ready_permitted_gap']
 assert sum(x['end']-x['begin']+1 for x in gaps)<=4,gaps
 switches=[int(t) for t in re.findall(r'DB_STATE cycle=(\d+) config=\d+ event=input_config',s)]
 assert all(any(abs(cc-t)<=4 for t in switches) for x in gaps for cc in range(x['begin'],x['end']+1)),gaps
 if mode=='short-same':
  cycles=[int(t) for t in re.findall(r'\[AR_TRACE CC:(\d+)',s)]
  assert len(cycles)==128,cycles
  # Requests can lead the PMU input context; its transition is eight
  # outstanding requests into the next descriptor in this fixture.
  for block in (cycles[:64],cycles[64:]):
   steady=block[8:]
   assert steady==list(range(steady[0],steady[0]+56)),steady
  assert 1<=cycles[64]-cycles[63]<=8,cycles[64]-cycles[63]
 aw=re.findall(r'\[AW_TRACE CC:(\d+) file_path_id:(\d+) tensor_shape:[^\]]* st:(\d+) end:0\]',s)
 ae=re.findall(r'\[AW_END CC:(\d+) file_path_id:(\d+)',s)
 if mode=='writer':
  assert len(aw)==64 and [int(x[1]) for x in aw]==[0]*64
  assert [int(x[2]) for x in aw]==[0]*63+[1]
  assert len(ae)==1 and int(ae[0][1])==0 and int(ae[0][0])>int(aw[-1][0])
 else:assert not aw and not ae
 if not short:
  cycles=[int(t) for t in re.findall(r'\[AR_TRACE CC:(\d+)',s)]
  assert len(cycles)==1025 and cycles[:1021]==list(range(cycles[0],cycles[0]+1021)), 'Long stream failed II=1 before capacity tail'
 traffic=[json.loads(x) for x in re.findall(r'^MEMORY_TRAFFIC (.*)$',s,re.M)];assert len(traffic)==1
 actual=traffic[0];expected=(64,64) if mode=='linked' else (0,0)
 assert (actual['storage_spill_write_tiles'],actual['storage_reload_read_tiles'])==expected
 return dict(passed=True,future_B_stores_before_A_ready=len(pre),future_successor_stores_before_A_ready=len(successor),request_audit=request_audit,write_acceptance_tiles=len(aw),write_end_events=len(ae),pmu_traffic=actual,scope='Exact future read addresses, output payloads/Stops/Ends checked by BSV; RAM writer local acceptance/Stop/End checked here; linked case includes measured spill/reload.')
def footprint(root):
 s=(root/'cache/mkSynthBSV_PMU.cxx').read_text()
 m=re.search(r'INST_pmu_mem_bram_memory\(simHdl,\s*"pmu_mem_bram_memory",\s*\*?this,\s*\(tUInt8\)0u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u\)',s)
 assert m and tuple(map(int,m.groups()))==(10,4105,1024,2),'physical SRAM changed'
 assert re.search(r'INST_pmu_shared_response\(simHdl,\s*"pmu_shared_response",\s*\*?this,\s*4105u,\s*4u,',s),'unexpected response pipeline'
 return dict(frames=1024,tagged_bits_per_frame=4105,ports=2,shared_response_pipeline_tiles=4,extra_large_prefetch_sram_bits=0)
def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--build-dir',type=Path,default=Path('build/io-pmu-async-phased'));p.add_argument('--skip-build',action='store_true');a=p.parse_args()
 hw.BUILD=a.build_dir;hw.DEFS+=DEFINES;root=hw.E/hw.BUILD;root.mkdir(parents=True,exist_ok=True)
 stamp=root/'phase-build-inputs.json';before=inputs();binary=root/'bin'/f'{TOP}_b_sim.so'
 if a.skip_build:
  old=json.loads(stamp.read_text());assert old['inputs']==before and old['binary_sha256']==sha(binary),'stale phase build'
 else:
  hw.build(TOP,'test/SCU/Groups/IOPmuAsyncFullPayloadTest.bsv')
  assert inputs()==before,'sources changed during build'
  stamp.write_text(json.dumps(dict(inputs=before,binary_sha256=sha(binary)),indent=2)+'\n')
 results={}
 for mode in ['fifo','linked','writer','short-same','short-phased']:
  flags={'fifo':[],'linked':['+linked'],'writer':['+writer','+mock-tensor-writes'],'short-same':['+short','+same-phase'],'short-phased':['+short']}[mode]+['+trace-memory-addresses']
  s=hw.run(TOP,'phase-'+mode,flags);results[mode]=verify(mode,s)
  results[mode]['log_sha256']=sha(root/f'phase-{mode}.log')
 report=dict(scope=__doc__,cases=results,sram=footprint(root),build_stamp_sha256=sha(stamp))
 (root/'phase-results.json').write_text(json.dumps(report,indent=2)+'\n');print(json.dumps(dict(passed=len(results),result=str(root/'phase-results.json')),indent=2))
if __name__=='__main__':main()
