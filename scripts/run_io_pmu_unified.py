#!/usr/bin/env python3
"""Qualify the unified reader and ordinary-port PMU contexts in real Bluesim.

An ideal ordered responder with 80-cycle latency is not an HBM bandwidth result.
All payload storage capacity assertions include issued, unreturned reads.
"""
import argparse, hashlib, json, re
from pathlib import Path
import run_io_pmu_shared_storage as hw

def sha(p):return hashlib.sha256(p.read_bytes()).hexdigest()
def source_stamp():
 paths=list((hw.E/'src').rglob('*.bsv'))+list((hw.E/'src').rglob('*.bsvh'))
 paths += [hw.E/'test'/name for name in ['SCU/elements/UnifiedIOIssueTest.bsv','SMU/PMUFifoContextsTest.bsv','SMU/PMUFifoReplayTest.bsv','SCU/Groups/IOPmuSharedStorageTest.bsv','SCU/Groups/IOPmuIndexedContextsTest.bsv','SCU/Groups/IOPmuBoundedSharedStorageTest.bsv','SMU/RMUConcurrentIngressTest.bsv','SMU/RMUSameLaneIngressTest.bsv','SMU/RMUIngressBackpressureTest.bsv','SMU/PMUFifoSaturatedReplayTest.bsv','SCU/Groups/IOPmuContextRetirementTest.bsv','SCU/Groups/IOPmuMetaTransitionTest.bsv','SCU/Groups/IOPmuLateAuxiliaryTest.bsv','SCU/Groups/IOPmuAuxiliaryMaskTest.bsv']]
 return {str(p.relative_to(hw.E)):sha(p) for p in sorted(paths)}
def pmu_metrics(s,require_ii1):
 assert 'FIFO_FULL capacity=1024 successor_reserved=0' in s
 assert 'PASS FIFO_CONTEXTS normal_data_ports=1 frames=1024 tiles=3089 ends=4' in s
 result={}
 for k,n in [(0,1024),(1,2048),(3,17)]:
  result[str(k)]={}
  for event in ['STORE','OUT']:
   rows=[(int(t),int(i)) for t,i in re.findall('FIFO_'+event+r' cycle=(\d+) context='+str(k)+r' index=(\d+)',s)]
   assert [i for _,i in rows]==list(range(n)),(k,event)
   result[str(k)][event]=hw.intervals([t for t,_ in rows])
 if require_ii1:
  assert result['0']['STORE']['gap_histogram']=={1:1023},result['0']['STORE']
  assert result['0']['OUT']['gap_histogram']=={1:1023},result['0']['OUT']
 return result

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--build-dir',type=Path,default=Path('build/io-pmu-unified'));a=p.parse_args()
 hw.BUILD=a.build_dir.resolve();hw.BUILD.mkdir(parents=True,exist_ok=True)
 before=source_stamp();results={'scope':__doc__,'definitions':hw.DEFS,'sources':before,'issue':{},'pmu':{},'group':{}}
 hw.build('mkUnifiedIOIssueTest','test/SCU/elements/UnifiedIOIssueTest.bsv')
 for mode,flags in [('indexed',()),('self',('+self',)),('pulse',('+pulse',)),('address',('+address',)),('kv-last',('+kv-last',)),('kv-full',('+kv-full',))]:
  s=hw.run('mkUnifiedIOIssueTest','issue-'+mode,flags);results['issue'][mode]=s.strip()
 hw.build('mkPMUFifoContextsTest','test/SMU/PMUFifoContextsTest.bsv')
 for mode,flags in [('ideal',()),('stalls',('+output-stalls',))]:
  s=hw.run('mkPMUFifoContextsTest','pmu-'+mode,flags);results['pmu'][mode]=pmu_metrics(s,mode=='ideal')
 hw.build('mkIOPmuSharedStorageTest','test/SCU/Groups/IOPmuSharedStorageTest.bsv')
 for mode,flags in [('ideal',()),('meta',('+meta',)),('stalls',('+response-stalls',))]:
  s=hw.run('mkIOPmuSharedStorageTest','group-'+mode,flags);results['group'][mode]=hw.parse_group(s)
 hw.build('mkPMUFifoReplayTest','test/SMU/PMUFifoReplayTest.bsv')
 results['replay']=hw.run('mkPMUFifoReplayTest','replay').strip()
 hw.build('mkIOPmuIndexedContextsTest','test/SCU/Groups/IOPmuIndexedContextsTest.bsv')
 results['indexed_group']={}
 for mode,flags in [('ideal',()),('stalls',('+response-stalls',))]:
  s=hw.run('mkIOPmuIndexedContextsTest','indexed-'+mode,flags);results['indexed_group'][mode]=hw.parse_group(s)
 hw.build('mkIOPmuBoundedSharedStorageTest','test/SCU/Groups/IOPmuBoundedSharedStorageTest.bsv')
 results['bounded']={}
 for mode in ['small-quota','three-short','blocked-context','linked-prefix','linked-suffix','bypass-prefix','bypass-suffix']:
  s=hw.run('mkIOPmuBoundedSharedStorageTest','bounded-'+mode,('+'+mode,))
  results['bounded'][mode]=re.findall(r'(?m)^PASS.*$',s)
  if mode=='small-quota':
   prefix=[x for x in re.findall(r'DB_READ cycle=(\d+) config=1 index=(\d+)',s) if int(x[0])<9000]
   assert len(prefix)==7,('successor must use its own seven-frame quota',len(prefix))
 results['concurrent_ingress']={}
 for top in ['RMUConcurrentIngressTest','RMUSameLaneIngressTest','RMUIngressBackpressureTest','PMUFifoSaturatedReplayTest']:
  hw.build('mk'+top,'test/SMU/'+top+'.bsv')
  results['concurrent_ingress'][top]=hw.run('mk'+top,top+'-qualification').strip()
  if top=='RMUConcurrentIngressTest':
   results['concurrent_ingress']['gapped']=hw.run('mk'+top,top+'-gapped-qualification',('+gapped',)).strip()
 results['context_lifetime']={}
 for top in ['IOPmuContextRetirementTest','IOPmuMetaTransitionTest','IOPmuAuxiliaryMaskTest']:
  hw.build('mk'+top,'test/SCU/Groups/'+top+'.bsv')
  results['context_lifetime'][top]=hw.run('mk'+top,top+'-qualification').strip()
 hw.build('mkIOPmuLateAuxiliaryTest','test/SCU/Groups/IOPmuLateAuxiliaryTest.bsv')
 results['late_auxiliary']={}
 for mode,flags in [('late',()),('remap',('+remap',)),('passthrough',('+passthrough',)),('early',('+early',))]:
  results['late_auxiliary'][mode]=hw.run('mkIOPmuLateAuxiliaryTest','late-auxiliary-'+mode,flags).strip()
 assert source_stamp()==before,'Source changed during qualification'
 cxx=(hw.BUILD/'cache/mkSynthBSV_PMU.cxx').read_text()
 m=re.search(r'INST_pmu_mem_bram_memory\(simHdl,\s*"pmu_mem_bram_memory",\s*\*?this,\s*\(tUInt8\)0u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u\)',cxx)
 assert m and tuple(map(int,m.groups()))==(10,4105,1024,2),'Physical SRAM changed'
 group=(hw.BUILD/'cache/mkReconfigurableIO_3META_PMU.cxx').read_text()
 assert re.search(r'INST_queued_io_engine_outputQueue\(simHdl,\s*"queued_io_engine_outputQueue",\s*this,\s*4096u,\s*2u,',group),'Unexpected deep response payload buffer'
 results['sram']={'frames':1024,'word_bits':4105,'ports':2,'payload_bytes':524288}
 results['artifacts']={str(q.relative_to(hw.BUILD)):sha(q) for q in hw.BUILD.rglob('*') if q.is_file() and q.suffix in ('.so','.log')}
 (hw.BUILD/'unified-results.json').write_text(json.dumps(results,indent=2)+'\n')
 print(json.dumps({'passed':True,'results':str(hw.BUILD/'unified-results.json')},indent=2))
if __name__=='__main__':main()
