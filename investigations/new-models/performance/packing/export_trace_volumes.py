"""Pin exact DFSIM channel tile counts to a protobuf for opt-in placement.
Requires complete trace/export from that graph; missing producers fail closed.
Compiler-inserted rank15 barriers inherit their input volume inside the placer.
"""
import argparse,hashlib,json,pathlib
p=argparse.ArgumentParser(description=__doc__);p.add_argument('graph',type=pathlib.Path);p.add_argument('trace',type=pathlib.Path);p.add_argument('--output',type=pathlib.Path,required=True);a=p.parse_args()
g=json.loads((a.trace/'df-graph.json').read_text());counts=json.loads((a.trace/'channel-counts.json').read_text());assert counts['exit_code']==0
producers={}
for n in g['nodes']:
 if n['graph_node_id']>=900000000:continue
 for ch in n.get('out_channels',[]):
  if ch in producers:assert producers[ch]==n['graph_node_id']
  producers[ch]=n['graph_node_id']
channels={};unbound=[]
for e in g['edges']:
 ch=e['dam_ch']
 if ch not in producers:unbound.append(e['graph_edge']);continue
 if str(ch) not in counts['counts']:
  unbound.append(e['graph_edge']);continue
 channels[e['graph_edge']]={'producer_id':producers[ch],'tiles':counts['counts'][str(ch)].get('Tile',0)}
result={'graph_sha256':hashlib.sha256(a.graph.read_bytes()).hexdigest(),'channels':channels,'unbound_trace_edges':unbound}
a.output.write_text(json.dumps(result,indent=2)+'\n');print(f'{len(channels)} exact channels; {len(unbound)} unbound auxiliary edges (any required by placement will fail)')
