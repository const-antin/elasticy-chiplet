"""Account for primary IO reads and physical PMU reloads without mixing clocks.

The useful-read MBU retains start-to-final-output-End timing. PMU BRAM accesses
are additional traffic, timed separately from their earlier credit admission.
Pool totals and PMU credit balances are checked, but their sum is not a proof
of per-cycle shared admission: that requires the arbiter/delivery contract.
"""
import collections, hashlib, json, re

READ=re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
EVENT=re.compile(r'^ASYNC_PMU_READ cc=(\d+) x=(\d+) y=(\d+) grant=([01]) load=([01]) accum=([01])$')

def audit(config,composition_report,report,contract,memory_contract,endpoint,paths,offset,bin_cycles=128):
    assert config['offchip_read_refill']==config['offchip_refill_period']==1
    assert config['read_phase_priority'] is True
    composition=config['composition'];chips=composition['chiplets'];members=composition['members']
    assert composition_report['composition']==composition
    assert len(members)==len(config['nodes'])==len(paths)
    pools=composition_report['credit_pools']
    assert len(pools)==chips and {p['chiplet'] for p in pools}==set(range(chips))
    for p in pools:
        expected=[i for i,m in enumerate(members) if m['chiplet']==p['chiplet'] and m['credit_client']]
        assert p['members']==expected and expected,('credit domain mismatch',p)
        assert 0<=p['read_grants']<=p['cycles'],('pool exceeds one-credit refill',p)
    assert sum(p['read_grants'] for p in pools)==report['offchip_read_grants']
    assert max(p['cycles'] for p in pools)==report['offchip_pool_cycles']
    expected={(e['node'],e['x'],e['y']):e for e in memory_contract['endpoints']}
    assert len(expected)==memory_contract['expected_records']
    readers={r['file_id']:r for r in contract['readers']}
    start=endpoint['start_cycle'];finish=endpoint['final_output_end_cycle'];duration=finish-start
    assert start==report['start_cycle'] and duration==endpoint['start_to_final_output_end_cycles']>0
    primary=collections.Counter();actual=collections.Counter();grants=collections.Counter()
    by_file=collections.Counter();stats={};balances=collections.defaultdict(lambda:[0,0,-1])
    window_primary=collections.Counter();window_load=collections.Counter();window_accum=collections.Counter();hashes={}
    for node,path in paths.items():
        h=hashlib.sha256()
        with path.open('rb') as stream:
            for raw in stream:
                h.update(raw);line=raw.decode().strip();m=READ.search(line)
                if m:
                    cc,fid,_,_=map(int,m.groups());cc-=offset
                    assert fid in readers and readers[fid]['node']==node
                    chip=readers[fid]['chiplet'];assert chip==members[node]['chiplet']
                    assert start<=cc<finish
                    by_file[fid]+=1;primary[chip,cc]+=1
                    assert primary[chip,cc]<=1,('primary IO exceeds one tile per cycle',chip,cc)
                    window_primary[chip,(cc-start)//bin_cycles]+=1
                m=EVENT.fullmatch(line)
                if m:
                    cc,x,y,g,load,accum=map(int,m.groups());cc-=offset;key=(node,x,y)
                    assert key in expected,('unmapped PMU event',key)
                    chip=expected[key]['chiplet'];assert chip==members[node]['chiplet']
                    assert members[node]['credit_client'],('PMU outside credit domain',key)
                    assert load+accum<=1,('PMU port collision',key,cc)
                    b=balances[key];assert cc>b[2],('duplicate/out-of-order PMU cycle',key,cc)
                    b[0]+=g;b[1]+=load+accum;b[2]=cc
                    assert b[1]<=b[0],('PMU spent ungranted credits',key,cc,b[:2])
                    grants[chip]+=g;actual[chip,cc]+=load+accum
                    if start<=cc<finish:
                        window_load[chip,(cc-start)//bin_cycles]+=load
                        window_accum[chip,(cc-start)//bin_cycles]+=accum
                if line.startswith('MEMORY_TRAFFIC '):
                    row=json.loads(line[len('MEMORY_TRAFFIC '):]);key=(node,row['x'],row['y'])
                    assert key in expected and key not in stats,('missing/unexpected/duplicate endpoint',key)
                    stats[key]=row
        hashes[str(path)]=h.hexdigest()
    assert stats.keys()==expected.keys(),('missing PMU coverage',len(stats),len(expected))
    for key,row in stats.items():
        g,r,_=balances[key]
        assert g==row['offchip_read_grants'] and r==row['offchip_reads'],('PMU event/counter mismatch',key)
        assert r==row['storage_reload_read_tiles'],('physical/reload counters diverge',key,r,row['storage_reload_read_tiles'])
    for fid,row in readers.items():assert by_file[fid]==row['read_tiles'],('incomplete primary reader',fid)
    assert sum(by_file.values())==endpoint['read_tiles']
    assert hashes==endpoint['log_sha256'],'endpoint/credit audit log mutation'
    per_chip=[]
    for p in sorted(pools,key=lambda r:r['chiplet']):
        chip=p['chiplet'];useful=sum(v for (c,_),v in primary.items() if c==chip)
        reloads=sum(v for (c,t),v in actual.items() if c==chip and start<=t<finish)
        all_reload=sum(v for (c,t),v in actual.items() if c==chip)
        assert useful+grants[chip]<=p['read_grants'],('component traffic/grants exceed shared pool total',chip)
        per_chip.append(dict(chiplet=chip,primary_read_tiles=useful,pmu_physical_read_tiles=reloads,
                             pmu_reads_outside_endpoint_interval=all_reload-reloads,
                             pmu_received_grants=grants[chip],pool_issued_grants=p['read_grants'],
                             useful_read_mbu_percent=100*useful/duration,
                             traffic_including_pmu_reads_percent=100*(useful+reloads)/duration))
    bins=[]
    for chip in range(chips):
        for b in range((duration+bin_cycles-1)//bin_cycles):
            width=min(bin_cycles,duration-b*bin_cycles)
            bins.append(dict(chiplet=chip,first_execution_cycle=b*bin_cycles,cycles=width,
                             primary=window_primary[chip,b],pmu_load=window_load[chip,b],pmu_accum=window_accum[chip,b]))
    useful=sum(x['primary_read_tiles'] for x in per_chip);reloads=sum(x['pmu_physical_read_tiles'] for x in per_chip)
    coincident=max((primary[k]+actual[k] for k in primary.keys()|actual.keys()),default=0)
    return dict(passed=True,scope=__doc__,start_cycle=start,final_output_end_cycle=finish,duration_cycles=duration,
                primary_reads=useful,pmu_physical_reads_in_interval=reloads,pmu_records_verified=len(stats),
                useful_read_mbu_percent=100*useful/(chips*duration),
                traffic_including_pmu_reads_percent=100*(useful+reloads)/(chips*duration),
                maximum_coincident_primary_request_and_pmu_bram_access=coincident,
                per_cycle_shared_admission_proven=False,per_chiplet=per_chip,bins=bins,log_sha256=hashes)
