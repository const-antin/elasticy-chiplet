"""Audit exact configured read addresses and complete physical PMU traffic counters."""
import argparse,collections,hashlib,itertools,json,re
from pathlib import Path
from audit_endpoint import READ

def addresses(row):
 for ix in itertools.product(*(range(n) for n in row['shape'])):yield row['base']+sum(i*s for i,s in zip(ix,row['byte_strides']))

def audit(read_contract,memory_contract,paths):
 readers={r['file_id']:r for r in read_contract['readers']};streams={f:iter(addresses(r)) for f,r in readers.items()};counts=collections.Counter();seen=collections.defaultdict(set);stats={};log_hashes={}
 expected={(e['node'],e['x'],e['y']):e for e in memory_contract['endpoints']};assert len(expected)==memory_contract['expected_records']
 for node,path in paths.items():
  h=hashlib.sha256()
  with path.open('rb') as inp:
   for raw in inp:
    h.update(raw);s=raw.decode();m=READ.search(s)
    if m:
     _,fid,addr,bits=map(int,m.groups());assert fid in readers,('unknown reader',fid)
     r=readers[fid];assert r['node']==node,('wrong node',fid,node,r['node'])
     target=next(streams[fid],None);assert target is not None,('extra read',fid,counts[fid],addr)
     assert addr==target,('wrong/missing/duplicate ordered address',fid,counts[fid],addr,target)
     assert bits==r['bits_per_beat'],('wrong width',fid,bits,r['bits_per_beat'])
     counts[fid]+=1;seen[fid].add(addr)
    if s.startswith('MEMORY_TRAFFIC '):
     row=json.loads(s[len('MEMORY_TRAFFIC '):]);key=(node,row['x'],row['y']);assert key in expected,('unexpected PMU',key);assert key not in stats,('duplicate PMU counters',key)
     assert row['counter_bits']==64
     for k in ['storage_spill_write_tiles','storage_reload_read_tiles','neighbor_store_tiles','neighbor_hosted_tiles','local_store_tiles','evictions']:
      assert isinstance(row[k],int) and row[k]>=0,(key,k)
     stats[key]=row
  log_hashes[str(path)]=h.hexdigest()
 for fid,r in readers.items():
  assert counts[fid]==r['total_tiles'],('missing reads',fid,counts[fid],r['total_tiles'])
  assert next(streams[fid],None) is None,('plan count mismatch',fid)
 assert stats.keys()==expected.keys(),('missing PMU counters',sorted(expected.keys()-stats.keys())[:20],len(expected.keys()-stats.keys()))
 by_chiplet=collections.defaultdict(collections.Counter)
 for key,row in stats.items():
  e=expected[key];t=by_chiplet[e['chiplet']]
  for k in ['storage_spill_write_tiles','storage_reload_read_tiles','neighbor_store_tiles','neighbor_hosted_tiles','local_store_tiles','evictions']:t[k]+=row[k]
  t['pmu_records']+=1
 per_file=[dict(file_id=f,phase=r['phase'],tiles=counts[f],unique_addresses=len(seen[f]),planned_repeated_addresses=counts[f]-len(seen[f])) for f,r in readers.items()]
 return dict(passed=True,scope=__doc__+'\nAddress identities include file ID; no global tensor-shard disjointness or numerical claim.',readers_verified=len(readers),read_tiles=sum(counts.values()),simulator_read_bytes=sum(counts[f]*r['bits_per_beat']//8 for f,r in readers.items()),pmu_records_verified=len(stats),spill_write_tiles=sum(t['storage_spill_write_tiles'] for t in stats.values()),reload_read_tiles=sum(t['storage_reload_read_tiles'] for t in stats.values()),by_chiplet={str(k):dict(v) for k,v in sorted(by_chiplet.items())},readers=per_file,log_sha256=log_hashes)

def main():
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--address-contract',type=Path,required=True);p.add_argument('--memory-contract',type=Path,required=True);p.add_argument('--run-dir',type=Path,required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 r=json.loads(a.address_contract.read_text());m=json.loads(a.memory_contract.read_text());nodes={x['node'] for x in r['readers']+m['endpoints']};result=audit(r,m,{n:a.run_dir/f'chip_{n}.log' for n in nodes});a.output.write_text(json.dumps(result,indent=2)+'\n');print(json.dumps({k:v for k,v in result.items() if k not in ['readers','log_sha256','scope','by_chiplet']},indent=2))
if __name__=='__main__':main()
