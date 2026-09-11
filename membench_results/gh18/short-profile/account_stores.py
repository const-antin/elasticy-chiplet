from pathlib import Path
import json,re,collections
O=Path(__file__).resolve().parent
all_rows=[]
for folder in sorted(O.glob('baseline-n*-limit*')):
 x=json.loads((folder/'signals.json').read_text());verified=json.loads((folder/'verified.json').read_text());log=(folder/'simulation.log').read_text()
 stores=[int(t)//10 for t in re.findall(r'\[(\d+)\] PMU\[0,0\] (?:STORE_DBG:|STORE_COOLDOWN_OVERLAP)',log)]
 assert len(stores)==32*verified['N']
 samples={r['t']//10+1:r for r in x['rows']}
 def valid(r,n):
  a=r.get(n);return a is not None and bool(a>>(x['widths'][n]-1)&1)
 def tile(r):
  a=r.get('pmu1_pmu_w_data_in_msg');return valid(r,'pmu1_pmu_w_data_in_msg') and ((a>>1053)&31)==0
 observed=[c for c,r in samples.items() if tile(r) and r.get('pmu1_pmu_w_data_in_accept')==1]
 assert stores==observed,(folder.name,'waveform/log cycle mismatch',set(stores)^set(observed))
 counts=collections.Counter();details=[]
 for c in range(stores[0],stores[-1]+1):
  r=samples[c];credit=r['pmu1_rank_count_r'];present=tile(r);cleanup=[]
  if r.get('pmu1_pmu_fifo_pending_ack_dealloc.DEQ')==1:cleanup.append('deallocation')
  if r.get('pmu1_pmu_fifo_evict_remove.DEQ')==1:cleanup.append('eviction_list_remove')
  if c in stores:why='stored'
  elif not present:
   if valid(r,'input_fifos_0_rv') and credit>verified['limit']:why='logical_credit'
   elif not valid(r,'input_fifos_0_rv'):why='input_not_available'
   else:why='input_presentation'
  elif not valid(r,'pmu1_pmu_rg_next_free'):why='no_prefetched_address'
  elif r.get('pmu1_pmu_rg_emit_cooldown'):why='emit_cooldown'
  elif valid(r,'pmu1_pmu_rg_pending_token_out') and ((r['pmu1_pmu_w_data_in_msg']>>25)&15)>=r['pmu1_pmu_rg_rank']:why='token_output_pending'
  elif cleanup:why='+'.join(cleanup)
  elif r.get('pmu1_pmu_fifo_ec_patch.FULL_N')==0:why='eviction_patch_queue_full'
  else:why='unattributed'
  counts[why]+=1;details.append({'cycle':c,'cause':why,'credit':credit,'data_present':present,'cleanup_active':cleanup})
 row={'N':verified['N'],'limit':verified['limit'],'measurement':'PMU accepted data, inclusive first-to-last cycles; attribution priority: input/credit, address, cooldown, token, cleanup','first_store':stores[0],'last_store':stores[-1],'counts':dict(counts),'cycles':details}
 (folder/'store-accounting.json').write_text(json.dumps(row,indent=2)+'\n');all_rows.append(row)
 print(folder.name,dict(counts),'unattributed cycles',[d['cycle'] for d in details if d['cause']=='unattributed'])
(O/'store-accounting.json').write_text(json.dumps(all_rows,indent=2)+'\n')
