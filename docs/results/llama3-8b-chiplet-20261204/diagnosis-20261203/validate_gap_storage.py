from pathlib import Path
import json,hashlib,bisect
D=Path(__file__).resolve().parent;A=Path('/Users/hossfeld/Documents/ChatGPT/Elasticy-Chiplet Paper/outputs/llama-placed-scan-scaling/diagnosis-20261203');results=[]
# Hardware diagnostics emit cc one tick ahead of the worker cycle;
# the accepted endpoint audit explicitly records trace_cycle_offset=1.
for n,node,start,end,occupied,pages in [(64,164,23901,24387,1016,127),(128,534,42240,42534,1008,126)]:
 p=D/f'sram-{n}-{node}.json';states=[s for s in json.loads(p.read_text()) if s['type']=='ASYNC_SRAM'];times=[int(s['cc'])-1 for s in states]
 assert times==sorted(times)
 for cc in range(start,end):
  s=states[bisect.bisect_right(times,cc)-1]
  assert int(s['write'])-int(s['released'])==occupied,(n,cc,s)
  assert int(s['free_sets'])==0 and int(s['sets'])==128,(n,cc,s)
  assert int(s['mapped'],16).bit_count()==pages,(n,cc,s)
 after=[s for s in states if int(s['cc'])-1 in [end,end+1,end+2]]
 assert len(after)==3 and int(after[0]['free_sets'])==1 and int(after[1]['free_sets'])==0
 assert int(after[2]['write'])-int(after[2]['released'])==occupied+1
 results.append({'chiplets':n,'physical_model':node,'checked_cycles':end-start,'live_fifo_tiles':occupied,'fifo_pages':pages,'physical_total_pages':128,'page_capacity_tiles':8,'free_pages_during_interval':0,'non_fifo_pages':128-pages,'following_turnover_cycles':2,'next_cycle_accepts_another_tile':True,'sram_log_sha256':hashlib.sha256(p.read_bytes()).hexdigest()})
(A/'gap-storage-validation.json').write_text(json.dumps({'status':'passed','trace_cycle_offset':1,'scope':'SRAM ring occupancy/free-page evidence checked per worker cycle. Non-FIFO attribution additionally uses configuration/memory-traffic evidence in gap-explanations.json. Original four-state audit retained unchanged.','cases':results},indent=2));print(results)
