from pathlib import Path
import json,re,collections,sys,hashlib,gzip
b=Path('/home/hossfeld/.cache/elasticy/llama-r7-scaling-20261129');out=b/'diagnostic-20261203'
pat=re.compile(rb'\[CC:\s*(\d+)\].*?to \((\d+), (\d+)\): Flit: ChannelMessage \{ body: tagged (Tag_Data|Tag_EndToken).*?id: GlobalPortID \{ sid: StreamID \{ id:\s*(\d+), compute_type: (\w+) \}, pid:\s*(\d+) \}')
for n in [64,128]:
 r=b/'whole-tile-placed-20261202'/str(n);ep=json.loads((r/'audit/endpoint.json').read_text());start=ep['start_cycle']+ep['trace_cycle_offset'];ports=collections.defaultdict(lambda:[[],[]]);hashes={}
 for p in sorted((r/'hop10/run').glob('chip_*.log')):
  h=hashlib.sha256()
  for line in p.open('rb'):
   h.update(line)
   if b'VC Interconnect -> CU' not in line:continue
   m=pat.search(line)
   if not m:continue
   cc,x,y,kind,sid,typ,port=m.groups();t=int(cc)-start
   if t<0:continue
   key=b','.join([x,y,sid,typ,port]).decode();ports[key][kind==b'Tag_EndToken'].append(t)
  hashes[p.name]=h.hexdigest()
  assert hashes[p.name]==ep['log_sha256'][str(p)]
 with gzip.open(out/f'ports-{n}.json.gz','wt') as f:json.dump({'ports':dict(ports),'hashes':hashes,'start_raw_cycle':start},f)
 print(n,'ports',len(ports),'hashes verified',len(hashes),flush=True)
