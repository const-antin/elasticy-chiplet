#!/usr/bin/env python3
"""Real Bluesim checks for same-SRAM IO double buffering (no extra prefetch RAM)."""
import argparse, collections, json, os, re, subprocess
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
E=ROOT/'elasticy'
BUILD=Path('build/io-pmu-shared')
DEFS='-D ADDRESS_STREAM_EXTERNAL_MEMORY -D SIM_SCALAR_BITS=16 -D IO_PMU_TRACE'

def build(top, source):
    cmd=['make','b_compile_mono','b_link',f'TOPFILE={source}',f'TOPMODULE={top}',
         f'BUILD_ROOT={BUILD}',f'B_SIM_BUILD_DIR={BUILD}/cache',f'BIN_DIR={BUILD}/bin',
         f'BSC_DEFS={DEFS}','NPROC=3','BSC_LINK_FLAGS=-parallel-sim-link 3 -Xc++ -O0']
    (E/BUILD).mkdir(parents=True,exist_ok=True)
    log=E/BUILD/f'{top}-build.log'
    with log.open('w') as f:
        subprocess.run(cmd,cwd=E,env=dict(os.environ,LC_ALL='C',LANG='C'),stdout=f,stderr=subprocess.STDOUT,check=True)
    assert not re.search(r'can\s+never\s+fire',log.read_text()), log

def run(top,name,flags=()):
    log=E/BUILD/f'{name}.log'
    with log.open('w') as f:
        subprocess.run([str(BUILD/'bin'/f'{top}_b_sim'),*flags],cwd=E,stdout=f,stderr=subprocess.STDOUT,check=True,timeout=120)
    s=log.read_text()
    assert re.search(r'(?m)^PASS(?: |:)',s) and not re.search(r'(?im)^FAIL|^Error:|fatal|timeout|mismatch',s),log
    return s

def intervals(cycles):
    gaps=[b-a for a,b in zip(cycles,cycles[1:])]
    longest=run=1
    for gap in gaps:
        run=run+1 if gap==1 else 1
        longest=max(longest,run)
    return dict(count=len(cycles),first=cycles[0],last=cycles[-1],mean_ii=sum(gaps)/len(gaps) if gaps else None,
                gap_histogram=dict(sorted(collections.Counter(gaps).items())),longest_ii1_run=longest)

def parse_group(s):
    store=[dict(cycle=int(t),config=int(k),port=int(p),end=bool(int(e)),occupied=int(o)) for t,k,p,e,o in
           re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=(\d+) end=(\d+) occupied=(\d+)',s)]
    out=[dict(cycle=int(t),config=int(k),index=int(i)) for t,k,i in re.findall(r'DB_OUT cycle=(\d+) config=(\d+) index=(\d+)',s)]
    ends=[dict(cycle=int(t),config=int(k)) for t,k in re.findall(r'DB_END cycle=(\d+) config=(\d+)',s)]
    states=[dict(cycle=int(t),config=int(k),event=n) for t,k,n in re.findall(r'DB_STATE cycle=(\d+) config=(\d+) event=(\w+)',s)]
    for k,n in enumerate((1024,2048,1024)):
        rows=[e for e in store if e['config']==k]
        assert len(rows)==n+1 and rows[-1]['end'] and sum(e['end'] for e in rows)==1
        assert [e['index'] for e in out if e['config']==k]==list(range(n))
        assert sum(e['config']==k for e in ends)==1
    assert max(e['occupied'] for e in store)<=1024
    a_end=next(e['cycle'] for e in ends if e['config']==0)
    b=[e['cycle'] for e in store if e['config']==1 and not e['end']]
    assert min(b)<a_end, 'no overlapping contexts'
    assert sum(t<9000 for t in b)<64, 'full SRAM did not backpressure B'
    a_close=next(e['cycle'] for e in store if e['config']==0 and e['end'])
    b_cfg=next(e['cycle'] for e in states if e['config']==1 and e['event']=='input_config')
    return dict(passed=True,events=dict(store=store,out=out,ends=ends,states=states),
                a_input_end_to_b_first_store=b[0]-a_close,b_config_to_first_store=b[0]-b_cfg,
                b_store=intervals(b),b_store_after_unblock=intervals([t for t in b if t>=10001]),
                b_output=intervals([e['cycle'] for e in out if e['config']==1]),
                b_tiles_before_a_output_end=sum(t<a_end for t in b),max_observed_occupied=max(e['occupied'] for e in store))

def footprint():
    source=E/BUILD/'cache/mkSynthBSV_PMU.cxx'
    reference=json.loads((ROOT/'tests/fixtures/io_pmu/pmu-sram-baseline.json').read_text())
    pat=r'INST_pmu_mem_bram_memory\(simHdl,\s*"pmu_mem_bram_memory",\s*this,\s*\(tUInt8\)0u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u,\s*(\d+)u\)'
    values=tuple(map(int,re.search(pat,source.read_text()).groups()))
    baseline=tuple(reference[key] for key in ('address_bits','word_bits','frames','ports'))
    assert values==baseline==(10,4105,1024,2),(values,baseline)
    group=(E/BUILD/'cache/mkReconfigurableIO_3META_PMU.cxx').read_text()
    assert 'prefetch_bank' not in group
    request = re.search(r'INST_memory_request_queue\(simHdl,\s*"memory_request_queue",\s*this,\s*(\d+)u,\s*2u,',group)
    request_bits = 4226 if 'RAMULATOR_IO' in DEFS else 4193
    assert request and int(request[1]) == request_bits
    assert len(re.findall(r'INST_pmu_inputs_[0-3]_rv\(simHdl,\s*"pmu_inputs_[0-3]_rv",\s*this,\s*4131u,',group))==4
    assert re.search(r'INST_pmu_shared_response\(simHdl, "pmu_shared_response", this, 4105u, 4u,',source.read_text())
    return dict(address_bits=values[0],word_bits=values[1],frames=values[2],ports=values[3],
                payload_bytes=1024*512,tagged_sram_bits=4105*1024,baseline_identical=True,
                extra_prefetch_sram_bits=0,response_pipeline_tiles=4,
                audited_pipeline_scope="legacy input lanes, shared responses, group request queue; not total group storage",
                added_fixed_payload_pipeline_tiles=10,added_fixed_payload_pipeline_bytes=5120,
                added_pipeline_fraction_of_sram=10/1024,
                added_fixed_pipeline_bits_including_tags=4*4131+4*4105+2*request_bits,
                pipeline_breakdown={"legacy_input_lanes":4,"shared_response":4,"memory_requests_write_payload":2})

def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--skip-build',action='store_true');args=p.parse_args()
    (E/BUILD).mkdir(parents=True,exist_ok=True)
    if not args.skip_build:
        build('mkPMUSharedCapacityTest','test/SMU/PMUSharedCapacityTest.bsv')
        build('mkIOPmuSharedStorageTest','test/SCU/Groups/IOPmuSharedStorageTest.bsv')
    cap=run('mkPMUSharedCapacityTest','capacity')
    cap_stalls=run('mkPMUSharedCapacityTest','capacity-stalls',('+output-stalls',))
    assert 'PASS FIFO_CONTEXTS' in cap_stalls
    assert 'FIFO_FULL capacity=1024 successor_reserved=0' in cap
    assert 'PASS FIFO_CONTEXTS normal_data_ports=1 frames=1024 tiles=3089 ends=4' in cap
    cases={name:parse_group(run('mkIOPmuSharedStorageTest',name,flags)) for name,flags in
           [('ideal',()),('meta',('+meta',)),('memory-stalls',('+response-stalls',))]}
    report=dict(scope='Native-width Bluesim, existing SRAM, preloaded configs, ideal or explicitly stalled responder; not DRAM occupancy or numerical GEMV.',
                capacity_passed=True,cases=cases,footprint=footprint(),definitions=DEFS)
    (E/BUILD/'results.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps({name:{k:v for k,v in result.items() if k!='events'} for name,result in cases.items()},indent=2))
if __name__=='__main__': main()
