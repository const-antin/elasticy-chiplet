#!/usr/bin/env python3
"""Two GEMV timing schedules on one reused MMU and a real four-node fabric."""
import argparse,json,re
from run_io_pmu_shared_storage import ROOT,E,BUILD,build,run,intervals
TOP='mkIOSharedFoldedGemvTest'
def parse(text):
    m=re.findall(r'PASS SHARED_FOLDED_GEMV cycles=(\d+) weight_tiles=4096 vector_tiles=128 output_tiles=64',text)
    assert len(m)==1
    reads=[dict(cycle=int(t),kind=k,config=int(c),index=int(i),bytes=512) for t,k,c,i in
           re.findall(r'GEMV_READ cycle=(\d+) kind=(W|X) config=(\d+) index=(\d+) bytes=512',text)]
    writes=[dict(cycle=int(t),config=int(c),row=int(r)) for t,c,r in
            re.findall(r'GEMV_WRITE cycle=(\d+) config=(\d+) row=(\d+)',text)]
    for c in range(2):
        for kind,n in [('W',2048),('X',64)]:
            assert [r['index'] for r in reads if r['kind']==kind and r['config']==c]==list(range(n))
        assert [r['row'] for r in writes if r['config']==c]==list(range(32))
    assert len(set(r['cycle'] for r in reads))==len(reads), 'shared memory beat budget exceeded'
    traffic=[json.loads(x) for x in re.findall(r'MEMORY_TRAFFIC (\{.*\})',text)]
    assert len(traffic)==6
    assert all(t['storage_spill_write_tiles']==t['storage_reload_read_tiles']==0 for t in traffic)
    ts=sorted(r['cycle'] for r in reads)
    b_start=min(r['cycle'] for r in reads if r['kind']=='W' and r['config']==1)
    a_last=max(r['cycle'] for r in writes if r['config']==0)
    bstores=[int(t) for t,c,e in re.findall(r'DB_STORE cycle=(\d+) config=(\d+) port=\d+ end=(\d+)',text) if int(c)==1 and int(e)==0]
    assert b_start<a_last and bstores and min(bstores)-1<a_last, 'missing prefetch/compute overlap'
    occupancy=[int(x) for x in re.findall(r'DB_STORE .* occupied=(\d+)',text)]
    assert occupancy and max(occupancy)<=1024
    return dict(passed=True,quiet_completion_cycle=int(m[0]),memory_read=intervals(ts),
        first_to_last_read_utilization=len(reads)/(ts[-1]-ts[0]+1),
        start_to_last_read_utilization=len(reads)/(ts[-1]+1),
        first_read_to_last_output_utilization=len(reads)/(max(r['cycle'] for r in writes)-ts[0]+1),
        first_read_to_last_output_cycles=max(r['cycle'] for r in writes)-ts[0]+1,
        last_output_cycle=max(r['cycle'] for r in writes),
        maximum_io_pmu_occupied_frames=max(occupancy),
        weight_b_first_response=b_start,gemv_a_last_write=a_last,
        weight_b_responses_before_a_last_write=sum(r['kind']=='W' and r['config']==1 and r['cycle']<a_last for r in reads),
        weight_b_sram_tiles_before_a_last_write=sum(t-1<a_last for t in bstores),
        events=dict(reads=reads,writes=writes),traffic=traffic)
def main():
    p=argparse.ArgumentParser(description=__doc__);p.add_argument('--skip-build',action='store_true');a=p.parse_args()
    if not a.skip_build:build(TOP,'test/System/IOSharedFoldedGemvTest.bsv')
    cases={name:parse(run(TOP,'gemv-'+name,flags)) for name,flags in [('ideal',()),('memory-stalls',('+memory-stalls',))]}
    result=dict(scope='Control/timing GEMV schedules; existing tensor ALU uses addition placeholders, not BF16 arithmetic. Real schedulers, handshakes and 2x2 local hybrid fabric. Ideal shared 512-byte/cycle read port; second case with one unavailable cycle in five. No Ramulator/DRAM bus-occupancy claim.',
                logical_gemvs=2,matrix_shape=[512,1024],tile_shape=[16,16],physical_mmus=1,
                io_pmu_payload_bytes=524288,source_connections_per_link=20,cases=cases)
    (E/BUILD/'gemv-results.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps({k:{n:v for n,v in c.items() if n not in ('events','traffic')} for k,c in cases.items()},indent=2))
if __name__=='__main__':main()
