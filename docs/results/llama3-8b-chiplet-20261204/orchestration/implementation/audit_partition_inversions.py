"""Audit nested serial-partition/reassembly inversions after all lowering."""
from pathlib import Path
import re,json,sys,functools,collections,hashlib

def audit(path):
 p=Path(path);raw=p.read_bytes();nodes=([v.replace('\n','') for v in re.findall(r'(?ms)^\s*\d+ \[label="(.*?)"\];',raw.decode())] if p.suffix=='.dot' else json.loads(raw)['identity']['nodes']);assert nodes
 def field(s,name):
  m=re.search(r'\b'+name+r': (\[[^\]]*\]|ChannelID \{ id: \d+ \})',s);assert m,(name,s[:100]);return tuple(map(int,re.findall(r'ChannelID \{ id: (\d+) \}',m[1])))
 producers={};merges=[];ins={};kind={}
 for i,s in enumerate(nodes):
  k=s.split(' ',1)[0];kind[i]=k
  if k=='StepParallelize':
   ins[i]=field(s,'input')
   for lane,e in enumerate(field(s,'outputs')):producers[e]=(i,lane)
  elif k in ('Promote','Flatten','Broadcast','StepDeparallelize'):
   ins[i]=field(s,'input');outs=field(s,'outputs' if k in ('StepDeparallelize','Broadcast') else 'output')
   for e in outs:producers[e]=(i,None)
   if k=='StepDeparallelize':merges.append((i,ins[i]))
 visiting=set()
 @functools.lru_cache(None)
 def origins(e):
  if e not in producers or e in visiting:return frozenset()
  visiting.add(e);i,lane=producers[e];r=set()
  for u in (ins[i] if kind[i]!='StepDeparallelize' else []):r.update(origins(u))
  if lane is not None:r.add((i,lane))
  visiting.remove(e);return frozenset(r)
 missing={}
 for mi,inputs in merges:
  roots=[origins(e) for e in inputs]
  for a,ra in enumerate(roots):
   for rb in roots[a+1:]:
    bysplit=collections.defaultdict(list)
    for si,lane in rb:bysplit[si].append(lane)
    for si,la in ra:
     for lb in bysplit[si]:
      if la>lb:missing[(si,lb)]={'split_index':si,'lane':lb,'merge_index':mi,'split':nodes[si],'merge':nodes[mi]}
 return {'status':'passed' if not missing else 'requires_buffer','packing_sha256':hashlib.sha256(raw).hexdigest(),'nodes':len(nodes),'inversions':list(missing.values()),'cache':str(origins.cache_info())}
