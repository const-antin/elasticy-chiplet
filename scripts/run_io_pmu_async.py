#!/usr/bin/env python3
"""Native Bluesim asynchronous IO/PMU tests. Does not claim full-layer performance."""
import argparse,hashlib,json,re
from pathlib import Path
import run_io_pmu_shared_storage as hw

def main():
    ap=argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--skip-build',action='store_true')
    ap.add_argument('--build-dir',type=Path)
    ap.add_argument('--diagnostics',action='store_true',help='Enable observer-only IO, credit and SRAM state traces')
    args=ap.parse_args();hw.BUILD=args.build_dir or Path('build/io-pmu-async-diagnostics' if args.diagnostics else 'build/io-pmu-async')
    if args.diagnostics:hw.DEFS+=' -D IO_ASYNC_DIAGNOSTICS'
    root=hw.E/hw.BUILD;root.mkdir(parents=True,exist_ok=True)
    bounded='mkIOPmuBoundedSharedStorageTest';close='mkIOPmuAsyncInputCloseTest';full='mkIOPmuAsyncFullPayloadTest'
    if not args.skip_build:
        for top in [bounded,close,full]:hw.build(top,'test/SCU/Groups/'+top[2:]+'.bsv')
    cases={'blocked-context':['+blocked-context'],'fifo':[], 'three-short':['+three-short'],
        'three-short-meta-stalls':['+three-short','+meta','+response-stalls'],
        'quota':['+small-quota','+meta','+response-stalls'],
        'linked-prefix':['+linked-prefix','+meta','+response-stalls'],
        'linked-suffix':['+linked-suffix','+small-quota'],
        'bypass-prefix':['+bypass-prefix','+response-stalls'],
        'bypass-suffix':['+bypass-suffix','+small-quota','+response-stalls']}
    results={}
    for name,flags in cases.items():
        s=hw.run(bounded,name,flags)
        if args.diagnostics:
            for marker in ['ASYNC_READER ','ASYNC_CREDIT ','ASYNC_SRAM ','ASYNC_GROUP ']:assert marker in s,(name,marker)
        ends=re.findall(r'DB_END cycle=\d+ config=(\d+)',s)
        assert ends==([] if name=='blocked-context' else ['0','1','2'])
        peak=max(map(int,re.findall(r'DB_STORE .* occupied=(\d+)',s)));assert peak<=1024
        if name.startswith('three-short'):
            first=int(re.search(r'DB_OUT cycle=(\d+) config=0 index=0\b',s)[1])
            stores=[int(k) for t,k in re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=\d+ end=0',s) if int(t)<first]
            assert stores==[0]*64+[1]*64+[2]*64
        result={'passed':True,'peak_frames':peak}
        if name=='fifo':
            assert peak==1024
            result['output']={}
            for k,n in enumerate([1024,2048,1024]):
                cycles=[int(t) for t in re.findall(r'DB_OUT cycle=(\d+) config='+str(k)+r' index=\d+',s)]
                assert len(cycles)==n and all(b-a==1 for a,b in zip(cycles,cycles[1:]))
                result['output'][k]={'tiles':n,'first':cycles[0],'last':cycles[-1],'ii':1}
        results[name]=result
    for top,label in [(close,'delayed-close'),(full,'full-future-payload')]:
        for mode,flags in [('fifo',[]),('linked',['+linked']),('writer',['+writer'])]:
            name=label+'-'+mode;s=hw.run(top,name,flags)
            if top==full:
                pre=[int(o) for t,o in re.findall(r'DB_STORE cycle=(\d+) config=1 port=\d+ end=0 occupied=(\d+)',s) if int(t)<2000]
                assert len(pre)==1024 and max(pre)==1023
            results[name]={'passed':True,'payload_and_end_checked_in_hardware_test':top==full}
    cxx=(root/'cache/mkSynthBSV_PMU.cxx').read_text()
    m=re.search(r'INST_pmu_mem_bram_memory\(simHdl,\s*"pmu_mem_bram_memory",\s*\*?this,\s*\(tUInt8\)0u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u\)',cxx)
    assert m and tuple(map(int,m.groups()))==(10,4105,1024,2)
    sources=['src/SCU/Groups/Reconfigurable_IO_3META_PMU.bsv','src/SMU/BSV_PMU.bsv','src/SCU/elements/AddressStream.bsv','src/SCU/elements/ReconfigurableIOUnit.bsv','src/Scheduler/IOPrefetchScheduler.bsv']
    proof={'scope':'Native-width component behavior; not full Llama performance or all configurations',
        'cases':results,'sram':{'frames':1024,'tagged_bits':4105,'ports':2},
        'source_sha256':{f:hashlib.sha256((hw.E/f).read_bytes()).hexdigest() for f in sources},
        'definitions':hw.DEFS}
    (root/'async-results.json').write_text(json.dumps(proof,indent=2)+'\n')
    print(json.dumps({'passed':len(results),'result':str(root/'async-results.json')},indent=2))
if __name__=='__main__':main()
