#!/usr/bin/env python3
"""Audit accepted BSV KV addresses and spills for bounded_spatial_attention.

The fixture stores each chiplet's external cache in [KV head, block, tile]
order. Both K and transposed V have four physical tiles per 16-token block.
Each accepted tile is mapped to 256 logical (kind, global token, KV head,
feature) addresses. A bitset checks element coverage and overlapping reads,
including overlaps between files/engines. Padding is accounted separately.
This is an address/control audit, not a numerical hardware assertion.
"""
import argparse
from collections import Counter
import json
import itertools
from pathlib import Path
import re
import numpy as np

READ=re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
WRITE=re.compile(r'\[AW_(TRACE|END) CC:(\d+) file_path_id:(\d+)')

def load_manifest(out):
    fixture=out/'step/bounded_spatial_attention_manifest.json'
    if fixture.exists():return json.loads(fixture.read_text())
    full=json.loads((out/'step/gpt_oss_layer_manifest.json').read_text())
    return dict(attention=full['flashdecode'],readers=full['streams'],full_layer=True)


def audit_generated(out):
    """Enumerate the emitted byte-stride coefficients, independently of dfsim."""
    manifest=load_manifest(out)
    readers={r['node_id']:r for r in manifest['readers'] if r['category']=='kv_read'}
    found={}
    for line in (out/'hwsim/graph/PackedConfigs.bsv').read_text().splitlines():
        if 'Tag_AddressStream' not in line:continue
        match=re.search(r'file_path_id: (\d+)',line)
        if not match or int(match[1]) not in readers:continue
        fid=int(match[1])
        assert re.search(r'base: 0,',line), 'fixture cache image must start at zero'
        shape=re.search(r'shape: (.*?), stride:',line)[1]
        stride=re.search(r'stride: (.*?), base:',line)[1]
        dims=list(map(int,re.findall(r'Cons\((\d+),',shape)))
        steps=[int(m[1] or m[2]) for m in re.finditer(r'Cons\((?:\((\d+) \* fromInteger|(0),)',stride)]
        assert len(dims)==len(steps)>0, f'unrecognized stride expression for {fid}'
        addresses=[sum(i*s for i,s in zip(pos,steps))
            for pos in itertools.product(*(range(max(1,d)) for d in dims))]
        count=readers[fid]['elements']//256
        assert sorted(addresses)==list(range(count)), f'non-bijective physical KV walk: {fid}'
        assert fid not in found, f'duplicate KV reader configuration: {fid}'
        found[fid]=count
    assert found.keys()==readers.keys(), 'missing KV reader configuration'
    return dict(passed=True,scope='Generated BSV configuration enumeration; not runtime evidence',
        readers=len(found),physical_tiles=sum(found.values()),duplicates=0,missing=0)


def audit(out,run):
    manifest=load_manifest(out)
    schedule=manifest['attention']
    assert schedule['tile_tokens']==16
    engines={e['rank']:e for e in schedule['engines']}
    readers={e['node_id']:e for e in manifest['readers'] if e['category']=='kv_read'}
    lo=min(e['token_range'][0] for e in engines.values())
    past=schedule['query_position']-lo
    heads=max(e['kv_head_range'][1] for e in engines.values())
    coverage={k:np.zeros((past,heads),dtype=np.uint64) for k in ('k','v')}
    expected=np.zeros((past,heads),dtype=np.uint64)
    all_features=np.uint64(2**64-1)
    for e in readers.values():
        if e['name'].endswith('.k'):
            a,b=e['token_range'];h0,h1=e['kv_head_range']
            # Check independently declared ownership too; overlapping files
            # cannot hide behind a set-union expected-address calculation.
            assert not expected[a-lo:b-lo,h0:h1].any(), 'overlapping ownership'
            expected[a-lo:b-lo,h0:h1]=all_features
    active_begin=min(e['token_range'][0] for e in readers.values())-lo
    assert not expected[:active_begin].any()
    assert (expected[active_begin:]==all_features).all(), 'gaps in required KV ownership'
    physical={fid:Counter() for fid in readers}
    memory={};writes=Counter();ends=Counter();first=None;last=None
    padding=0;useful=0;sim_bits=0;errors=[]
    for path in sorted(run.glob('chip_*.log')):
        for line in path.open():
            if any(t in line for t in ('ERROR:', 'FAIL:', 'FATAL', 'Fatal:')):errors.append(line.strip())
            if 'MEMORY_TRAFFIC ' in line:
                row=json.loads(line.split('MEMORY_TRAFFIC ',1)[1])
                memory[path.name,row['x'],row['y']]=row
            m=WRITE.search(line)
            if m:
                kind,cc,fid=m.groups();fid=int(fid)
                if kind=='END':ends[fid]+=1
                else:
                    assert not ends[fid], f'data after End: {fid}'
                    writes[fid]+=1
            m=READ.search(line)
            if not m:continue
            cc,fid,address,bits=map(int,m.groups())
            if fid not in readers:continue
            entry=readers[fid];engine=engines[entry['rank']]
            assert bits%256==0 and address%((bits+7)//8)==0
            tile=address//((bits+7)//8)
            physical[fid][tile]+=1
            assert physical[fid][tile]==1, f'duplicate external read file={fid} tile={tile}'
            max_tiles=entry['elements']//256
            assert tile<max_tiles, f'out-of-range external address file={fid} tile={tile}'
            h,within=divmod(tile,engine['steps']*4)
            block,feature=divmod(within,4)
            h+=entry['kv_head_range'][0]
            assert h<entry['kv_head_range'][1]
            begin=entry['token_range'][0]+block*16
            end=min(begin+16,entry['token_range'][1])
            n=max(0,end-begin)
            kind=entry['name'].rsplit('.',1)[1]
            mask=np.uint64((2**16-1)<<(feature*16))
            if n:
                selected=coverage[kind][begin-lo:end-lo,h]
                assert not (selected&mask).any(), f'duplicate logical {kind} addresses token={begin} head={h}'
                selected|=mask
            useful+=n*16;padding+=(16-n)*16;sim_bits+=bits
            first=cc if first is None else min(first,cc);last=cc if last is None else max(last,cc)
    assert not errors, errors[:10]
    for kind in ('k','v'):
        assert np.array_equal(coverage[kind],expected), f'incomplete {kind} logical address coverage'
    for fid,e in readers.items():
        assert len(physical[fid])==e['elements']//256, f'incomplete physical reader {fid}'
    assert memory, 'no PMU counters found'
    spill=sum(r['storage_spill_write_tiles'] for r in memory.values())
    reload=sum(r['storage_reload_read_tiles'] for r in memory.values())
    assert spill==reload==0, f'attention fixture spilled {spill} / reloaded {reload} tiles'
    execution=json.loads((run/'report.json').read_text())
    assert execution['execution_cycles']>0 and execution['global_done_cycle']<execution['simulated_cycles']
    if manifest.get('full_layer'):
        from check_gpt_oss_bluesim import expected_writers
        expected_outputs=expected_writers(out/'hwsim/graph/PackedConfigs.bsv',out/'step/gpt_oss_layer_manifest.json')
        assert writes==Counter({fid:row['tiles'] for fid,row in expected_outputs.items()}), f'wrong full-layer output counts: {writes}'
    else:
        assert len(writes)==64 and set(writes.values())=={4}, f'wrong output counts: {writes}'
    assert ends==Counter({fid:1 for fid in writes}), f'wrong End counts: {ends}'
    tiles=sum(sum(c.values()) for c in physical.values());window=last-first+1
    peak_sets_by_chip=Counter()
    for (chip,_,_),row in memory.items():
        if 'peak_onchip_sets' in row:
            peak_sets_by_chip[chip]+=row['peak_onchip_sets']
    # Sum of independent unit peaks is a conservative observed allocation
    # envelope, not a simultaneous live-payload peak or a static proof.
    observed_storage=dict(
        scope='Sum of observed per-PMU peak allocations, including unused frames; not simultaneous payload occupancy.',
        frames_per_set=8,per_chip_peak_set_sum=dict(peak_sets_by_chip),
        max_chip_allocated_frame_envelope=max(peak_sets_by_chip.values(),default=0)*8,
        max_single_pmu_peak_sets=max((r.get('peak_onchip_sets',0) for r in memory.values()),default=0))
    return dict(passed=True,scope='Real BSV control/address trace; synthetic tensor payloads. Numerical correctness is tested separately.',
        execution_cycles=execution['execution_cycles'],wall_seconds=execution['wall_seconds'],
        kv_first_cycle=first,kv_last_cycle=last,kv_read_window_cycles=window,
        kv_reads=tiles,required_logical_kv_elements=useful,padding_elements=padding,
        duplicate_logical_reads=0,duplicate_physical_reads=0,missing_logical_reads=0,
        useful_bf16_equivalent_bytes=useful*2,padding_bf16_equivalent_bytes=padding*2,
        physical_bf16_equivalent_bytes=tiles*256*2,
        padding_tile_equivalents=padding/256,
        other_data_beat_overhead_bf16_bytes=tiles*256*2-(useful+padding)*2,
        simulated_transfer_bytes=sim_bits//8,storage_spill_write_tiles=spill,storage_reload_read_tiles=reload,
        tiles_per_cycle_during_kv_reads=tiles/window,
        useful_bf16_bytes_per_cycle_during_kv_reads=useful*2/window,
        fraction_of_64_tiles_per_cycle=tiles/(64*window),
        whole_attention_tiles_per_cycle=tiles/execution['execution_cycles'],
        observed_pmu_storage=observed_storage,outputs=dict(writes),transport_mode=execution['transport_mode'],
        host_boundary_channel_depth=execution['channel_depth'])

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--out',type=Path,required=True);p.add_argument('--run',type=Path,required=True)
    a=p.parse_args();result=audit(a.out,a.run)
    (a.run/'bounded-attention-audit.json').write_text(json.dumps(result,indent=2)+'\n')
    print(json.dumps(result,indent=2))
