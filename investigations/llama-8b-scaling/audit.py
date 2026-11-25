"""Audit a completed detached operator simulation and record exact per-cycle bytes."""
from pathlib import Path
import collections,csv,hashlib,json,math,re,sys
import numpy as np
import gzip
n=int(sys.argv[1])
run=Path(sys.argv[2])
O=Path(sys.argv[3])
O.mkdir(parents=True,exist_ok=True)
with gzip.open(Path(__file__).resolve().parent/'inputs'/f'{n}.json.gz','rt') as f:
    frozen=json.load(f)
manifest=frozen['manifest']
graph={'files':frozen['files']}
contract={'nodes':frozen['roles']}
reader_plan=frozen['plan']
del frozen
result=json.loads((run/'result.json').read_text())
assert result['status']=='complete'
cfg=json.loads((run/'runtime.json').read_text())
cal=dict(bsv_clock_extra_offset=1)
cycles=result['cycles'];warmup=result['warmup_cycles'];config_cycles=result['configuration_cycles'];reset=result.get('reset_warmup_cycles',0)
clock_offset=config_cycles+reset+cal['bsv_clock_extra_offset']
length=warmup+cycles
streams={e['node_id']:e for e in manifest['streams']};roles=contract['nodes'];files={e['id']:e for e in graph['files']}
expected={e['file_path_id']:e['total_tiles'] for e in reader_plan}
read=np.zeros((13,length),dtype=np.int64);write=np.zeros(length,dtype=np.int64)
metadata=np.zeros(length,dtype=np.int64);logical_owners=np.zeros((n,length),dtype=np.int64)
pattern=re.compile(r'\[AR_TRACE CC:(\d+) file_path_id:(\d+) address:(\d+) bits:(\d+)\]')
wp=re.compile(r'\[AW_TRACE CC:(\d+) ')
actual_by_node={};readers=[];writers=[];pmu=collections.Counter();pmu_count=0;warnings=collections.Counter();source_hashes={}
for index,node in enumerate(cfg['nodes']):
    path=run/f'node-{index}-{node["kind"]}.log'
    if node['kind'] not in ('AddressStream','Bufferize'):continue
    fid=node.get('original_file_id');f=files.get(fid);entry=streams.get(fid,{})
    phase=roles.get(str(fid),{}).get('phase',3);rank=entry.get('rank',roles.get(str(fid),{}).get('rank'))
    observed=0;ends=0;addresses=set();dupes=0;outside=0;bits_set=set();last=-1;first=None
    counter_records=[]
    with path.open() as log:
      for line in log:
        if 'MEMORY_TRAFFIC ' in line:counter_records.append(json.loads(line.split('MEMORY_TRAFFIC ',1)[1]))
        if 'WARNING' in line or 'Warning' in line:
            warnings['warning_lines']+=1
            if 'v2p' in line.lower():warnings['v2p_lines']+=1
        if node['kind']!='AddressStream':continue
        hit=pattern.search(line)
        if hit:
            cc,local_fid,address,bits=map(int,hit.groups());t=cc-clock_offset
            assert local_fid==0,'native per-instance file localization changed'
            assert f is not None and not f['write'],fid
            assert 0<=t<length,(fid,cc,t,length)
            assert bits>0 and bits%8==0
            actual_by_node.setdefault(index,[]).append(t)
            bits_set.add(bits);observed+=1
            dupes+=address in addresses;addresses.add(address)
            assert address%(bits//8)==0,(fid,address,bits)
            first=t if first is None else min(first,t);last=max(last,t)
            byte_count=bits//8 if f['metadata'] else bits//cfg.get('scalar_bits',4)*2
            if not f['metadata']:assert bits==math.prod(f['tile_shape'])*4
            read[phase,t]+=byte_count
            if rank is not None:logical_owners[rank,t]+=byte_count
            if f['metadata']:metadata[t]+=byte_count
        wh=wp.search(line)
        if wh:
            assert f is not None and f['write'],fid
            t=int(wh[1])-clock_offset;assert 0<=t<length
            write[t]+=4 if f['metadata'] else math.prod(f['tile_shape'])*2
            observed+=1
            first=t if first is None else min(first,t);last=max(last,t)
        if '[AW_END ' in line:ends+=1
    source_hashes[path.name]=hashlib.file_digest(path.open('rb'),'sha256').hexdigest()
    if node['kind']=='Bufferize':
        assert len(counter_records)==1,(index,len(counter_records));pmu_count+=1
        for key in ('storage_spill_write_tiles','storage_reload_read_tiles','offchip_reads','offchip_writes','neighbor_store_tiles','neighbor_hosted_tiles'):
            pmu[key]+=counter_records[0][key]
        continue
    assert f is not None,fid
    info=dict(file_id=fid,node_index=index,name=entry.get('name','metadata'),phase=phase,rank=rank,
        events=observed,first_cycle_from_execution_start=None if first is None else first-warmup,
        last_cycle_from_execution_start=last-warmup,metadata=f['metadata'])
    if f['write']:
        assert result['received'][index]==observed+1,(fid,observed,result['received'][index])
        assert ends==1,(fid,ends)
        assert entry.get('category') in ('kv_write','activation_write'),entry
        batch=manifest['batch_size'];width=entry['elements']//batch
        count=math.ceil(batch/f['tile_shape'][0])*math.ceil(width/f['tile_shape'][1])
        assert observed==count,(fid,observed,count)
        info.update(end_count=ends,expected_tiles=count);writers.append(info)
    else:
        assert result['sent'][index]==observed+1,(fid,observed,result['sent'][index])
        assert observed==expected[fid],(fid,observed,expected[fid])
        info.update(expected_tiles=expected[fid],duplicate_addresses=dupes,unique_addresses=len(addresses),bits_per_beat=sorted(bits_set))
        # Weight/KV streams are one-pass in the new graph. Other readers may replay constants.
        if entry.get('category') in ('weights','kv_read'):
            assert dupes==0,(fid,entry,dupes)
            assert len(bits_set)==1,(fid,bits_set)
            stride=next(iter(bits_set))//8
            expected_addresses=set(range(0,expected[fid]*stride,stride))
            assert addresses==expected_addresses,(fid,'address coverage mismatch',len(expected_addresses-addresses),len(addresses-expected_addresses))
            info['exact_address_coverage']=True
        readers.append(info)
assert pmu_count==sum(n['kind']=='Bufferize' for n in cfg['nodes'])
# Final residual writers follow the output shards in the layer manifest.
write_streams = {e['node_id']: e for e in manifest['streams'] if e['category'] in ('activation_write', 'kv_write')}
assert len(writers) == sum(f['write'] for f in files.values()) == len(write_streams)
assert {w['file_id'] for w in writers} == set(write_streams)
kv_writes = [e for e in write_streams.values() if e['category']=='kv_write']
assert {e['name'] for e in kv_writes} == {f'{kind}{head}' for kind in ('k','v') for head in range(manifest['config']['num_kv_heads'])}
assert all(e['elements']==manifest['batch_size']*manifest['config']['head_dim'] for e in kv_writes)
output_streams = [e for e in write_streams.values() if e['category']=='activation_write']
assert {e['name'] for e in output_streams} == {f'output.{i}' for i in range(len(output_streams))}
assert sum(e['elements'] for e in output_streams)==manifest['batch_size']*manifest['config']['hidden_dim']
assert len(readers)==sum(not f['write'] for f in files.values())
assert max(result['peak_occupancy'])<=20
# Every physical cache tile was visited exactly once; check full unique address coverage.
kv=[r for r in readers if streams.get(r['file_id'],{}).get('category')=='kv_read']
assert len(kv)==2*n and all(r['duplicate_addresses']==0 for r in kv)
coverage=[]
for head in range(8):
 for kind in ('k','v'):
  entries=[e for e in manifest['streams'] if e['category']=='kv_read' and e['kv_head_range']==[head,head+1] and e['name'].endswith('.'+kind)]
  positions=collections.Counter(t for e in entries for t in range(*e['token_range'],e['token_stride']))
  assert set(positions)==set(range(8191)) and max(positions.values())==1
  coverage.append(dict(head=head,kind=kind,missing=0,duplicates=0,readers=len(entries)))
partition_audit=dict(KV_readers=len(kv),coverage=coverage)
(O/'context-ownership-audit.json').write_text(json.dumps(partition_audit,indent=2)+'\n')
assert warmup==reset==0 and config_cycles==1 and clock_offset==2
assert all(v==0 for v in pmu.values()),dict(pmu)
assert result['read_chiplets']==n and result['read_tiles_per_chiplet_cycle']==1 and not result['unrestricted_offchip_credits']
slots=np.zeros((n,length),dtype=np.int16)
admitted=collections.defaultdict(list);granted=collections.defaultdict(list)
for filename,target in [('read-admissions.jsonl',admitted),('read-grants.jsonl',granted)]:
 for line in (run/filename).read_text().splitlines():
  t,i,chip,phase=json.loads(line);assert cfg['nodes'][i]['read_client']==dict(chiplet=chip,phase=phase)
  target[i].append(t)
  if filename=='read-admissions.jsonl':slots[chip,t]+=1
assert slots.max()==1
assert dict(admitted)==actual_by_node
for i,ts in admitted.items():assert set(ts)<=set(granted[i])
assert max(collections.Counter((t,cfg['nodes'][i]['read_client']['chiplet']) for i,ts in granted.items() for t in ts).values())==1
prefetch=[]
for i,node in enumerate(cfg['nodes']):
 if node['kind']!='IOPrefetch':continue
 log=(run/f'node-{i}-IOPrefetch.log').read_text()
 m=re.search(r'PREFETCH_STATS capacity=(\d+) peak=(\d+) stored=(\d+) read=(\d+) blocked=(\d+) occupied=(\d+)',log);assert m,i
 cap,peak,stored,drained,blocked,occ=map(int,m.groups());assert cap==1024 and peak<=cap and stored==drained and occ==0
 ri=node['prefetch_for_node'];assert stored==len(admitted[ri]);assert result['received'][i]==result['sent'][i]==stored+1
 counters=json.loads(log.split('MEMORY_TRAFFIC ')[1].splitlines()[0])
 assert all(counters[k]==0 for k in ('offchip_reads','offchip_writes','storage_spill_write_tiles','storage_reload_read_tiles'))
 prefetch.append(dict(node=i,reader=ri,capacity_tiles=cap,peak_tiles=peak,stored_tiles=stored,blocked_cycles=blocked))
assert len(prefetch)==len(readers)
all_read=read.sum(axis=0);total=int(all_read.sum());peak_bytes=n*512
expected_total=sum(expected[f['id']]*(4 if f['metadata'] else math.prod(f['tile_shape'])*2) for f in files.values() if not f['write'])
assert total==expected_total
assert int(write.sum())==sum(w['events'] for w in writers)*512
assert logical_owners.max()<=512 and all_read.max()<=peak_bytes
phase_stats=[dict(phase=i,name=manifest['phases'][str(i)],bytes=int(read[i].sum()),first_read_cycle=int(np.flatnonzero(read[i])[0]),last_read_cycle=int(np.flatnonzero(read[i])[-1])) for i in range(13) if read[i].sum()]
arbitration=json.loads((run/'read-arbitration.json').read_text())
assert sum(arbitration['issued'])==int(slots.sum())
lower=dict(total_requests=int(slots.sum()),request_lower_bound_cycles=int(slots.sum(axis=1).max()))
assert int(slots.sum())==lower['total_requests'] and cycles>=lower['request_lower_bound_cycles']
D=O/'analysis';D.mkdir(exist_ok=True)
report=dict(status='complete',scope='One Llama 3-8B layer, BS1, context8192; logical chiplet plan; detached real BSV operators with shared per-chiplet read arbitration, no physical NoC or placement; mock tensors, real metadata',
 chiplets=n,run=str(run),execution_cycles=cycles,configuration_cycles=config_cycles,end_to_end_cycles=cycles+config_cycles,
 minimum_cycles_from_chiplet_read_counts=lower['request_lower_bound_cycles'],cycles_above_read_count_bound=cycles-lower['request_lower_bound_cycles'],warmup_cycles=0,clock_offset=clock_offset,read_bytes_bf16_physical=total,write_bytes_bf16_physical=int(write.sum()),metadata_bytes_native=int(metadata.sum()),
 read_requests=int(slots.sum()),read_grants=sum(arbitration['grants']),unused_grants=sum(arbitration['grants'])-sum(arbitration['issued']),contested_cycles_per_chiplet=arbitration['contested_cycles'],read_capacity_bytes_per_cycle=peak_bytes,read_capacity_tiles_per_chiplet_cycle=1,
 mbu_execution_pct=100*total/(peak_bytes*cycles),mbu_end_to_end_pct=100*total/(peak_bytes*(cycles+config_cycles)),
 slot_utilization_pct=100*int(slots.sum())/(n*cycles),per_chiplet_mbu_pct=(100*logical_owners.sum(axis=1)/(512*cycles)).tolist(),
 maximum_reads_per_chiplet_cycle=int(slots.max()),maximum_bytes_per_chiplet_cycle=int(logical_owners.max()),
 last_layer_output_cycle=max(r['last_cycle_from_execution_start'] for r in writers if r['name'].startswith('output.')),
 host_times={k:v for k,v in result.items() if k.endswith('wall_secs')},ordinary_pmu_coverage=pmu_count,ordinary_pmu_counters=dict(pmu),
 prefetch_pmu_coverage=len(prefetch),prefetch_capacity_per_context_tiles=1024,prefetch_pmus=prefetch,
 reader_coverage=len(readers),sink_coverage=len(writers),kv_physical_tiles=sum(r['events'] for r in kv),
 phase_stats=phase_stats,readers=readers,writers=writers,warnings=dict(warnings),log_sha256=source_hashes,
 audit=dict(exact_ar_trace_vs_admissions=True,one_grant_per_chiplet_cycle=True,all_reads_granted=True,weights_and_kv_exact_read_once=True,all_expected_tiles_and_ends=True,all_prefetch_pmus_drained=True,no_pmu_spill_reload=True))
(D/'summary.json').write_text(json.dumps(report,indent=2)+'\n')
np.savez_compressed(D/'bandwidth.npz',phase_bytes=read,chiplet_bytes=logical_owners,slots=slots,metadata_bytes=metadata,write_bytes=write)
