"""Audit exact lowered broadcast channels against native placed endpoints."""
import argparse,collections,json,re
from pathlib import Path

def audit(out):
 p=out/'hwsim';groups=json.loads((p/'packing-final-details.json').read_text())
 native=json.loads((p/'spatial-attention-routes.json').read_text())['native_configs']
 consumers=collections.defaultdict(list)
 field=re.compile(r'\b(?:input|inputs|data_inputs|token_requests):\s*(\[[^\]]*\]|ChannelID \{ id: \d+ \})')
 channels=lambda s:list(map(int,re.findall(r'ChannelID \{ id: (\d+) \}',s)))
 for g in groups:
  for n in g['nodes']:
   for f in field.findall(n['operator']):
    for c in channels(f):consumers[c].append((g,n))
 edges=[];counts=collections.Counter();unverified=[]
 for g in groups:
  src=native[str(g['group'])];sc=[src['router'][0]//9,src['router'][1]//10]
  targets={t['group'] for t in src['targets']}
  for n in g['nodes']:
   if not n['operator'].startswith('Broadcast {'):continue
   outfield=re.search(r'outputs: \[([^\]]*)\]',n['operator'])
   for c in channels(outfield[1]):
    for dst,dn in consumers[c]:
     if dst['group']==g['group']:continue
     if dst['group'] not in targets:
      unverified.append([g['group'],dst['group'],c]);continue
     dp=native[str(dst['group'])]['router'];dc=[dp[0]//9,dp[1]//10]
     hops=abs(sc[0]-dc[0])+abs(sc[1]-dc[1])
     kind='local' if hops==0 else 'neighbor' if hops==1 else 'wide'
     counts[kind]+=1
     edges.append(dict(source=g['group'],destination=dst['group'],source_node=n['id'],destination_node=dn['id'],channel=c,source_chip=sc,destination_chip=dc,hops=hops,context=g['context'],kind=kind))
 return dict(out=str(out),counts=dict(counts),unverified_channels=unverified,edges=edges,
  note='Exact broadcast channel endpoints verified against native targets. Distance is Manhattan chiplet distance, not runtime packet path length.')
if __name__=='__main__':
 p=argparse.ArgumentParser(description=__doc__);p.add_argument('--out',type=Path,required=True);p.add_argument('--output',type=Path,required=True);a=p.parse_args()
 r=audit(a.out);a.output.write_text(json.dumps(r,indent=2)+'\n');print(r['counts'],'unverified',len(r['unverified_channels']))
