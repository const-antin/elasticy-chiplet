from pathlib import Path
s=(Path(__file__).resolve().parent/'program_baseline.py').read_text()
s=s.replace('from end_to_end.gpt_oss import GPTOSSConfig, synthetic_weights, reference_layer, build_layer','from end_to_end.gpt_oss import GPTOSSConfig, synthetic_weights, reference_layer\nfrom end_to_end.gpt_oss_batched import build_layer')
s=s.replace('    x = torch.randn(1,c.hidden_size,generator=generator)','    batch=int(os.environ.get("GPT_OSS_BATCH_SIZE","2"))\n    x = torch.randn(batch,c.hidden_size,generator=generator)')
s=s.replace('torch.randn(context-1,c.num_key_value_heads,c.head_dim,generator=generator)','torch.randn(batch,context-1,c.num_key_value_heads,c.head_dim,generator=generator)')
s=s.replace("    expected = reference_layer(x,k,v,w,c,layer_index=index)",'''    refs=[reference_layer(x[i:i+1],k[i],v[i],w,c,layer_index=index) for i in range(batch)]
    expected={name:torch.cat([r[name] for r in refs]) for name in ('output','router_logits','routing_weights')}
    expected['selected_experts']=torch.stack([r['selected_experts'] for r in refs])''')
s=s.replace('                         layer_index=index,store_prefix=OUTPUT_STEM,cache_tile_multiple=16,','                         layer_index=index,store_prefix=OUTPUT_STEM,cache_tile_multiple=16,\n                         overlap_attention_merge=os.environ.get("GPT_OSS_OVERLAP_MERGE","0")=="1",')
a=s.index("    if result.graph.graph.get('live_topk'):")
b=s.index("    for name in ('output','router_logits','routing_weights'):",a)
s=s[:a]+'''    for i,ref in enumerate(refs):
        expected['routing_weights'][i]=ref['routing_weights'][0,torch.argsort(ref['selected_experts'])]
    if os.environ.get('GPT_OSS_TOPK_SIM_OVERRIDE','0')=='1':
        occupied={entry['node_id'] for entry in result.manifest}
        for record,ref in zip(result.graph.graph['live_topk_requests'],refs):
            mock_id=next(i for i in range(511,-1,-1) if i not in occupied)
            occupied.add(mock_id)
            node=next(n for n in result.graph if n.instance_id==record['topk_id'])
            node.fn.mock_file=mock_id
            mask=sum(1 << int(e) for e in ref['selected_experts'])
            Path(f'{mock_id}.hex').write_text(f'{mask:064x}\\n')
            record.update(mock_file=mock_id,selection='timed_simulation_override')
    phased=os.environ.get('GPT_OSS_PHASED','0')=='1'
    global PHASE_NAMES
    PHASE_NAMES={0:'projection',2:'local_attention_and_merge' if os.environ.get('GPT_OSS_OVERLAP_MERGE')=='1' else 'local_attention',3:'attention_merge',4:'attention_normalize',5:'output_projection_router'}
    if os.environ.get('GPT_OSS_OVERLAP_MERGE')=='1':PHASE_NAMES.pop(3)
    for i in range(batch):
        PHASE_NAMES[20+2*i]=f'router_request_{i}'
        PHASE_NAMES[21+2*i]=f'experts_request_{i}'
    PHASE_NAMES[20+2*batch]='residual'
    PHASE_NAMES={g:name for g,name in PHASE_NAMES.items() if any(n.group_id==g for n in result.graph)}
''' +s[b:]
s=s.replace('import json\n','import json\nfrom pathlib import Path\n')
s=s.replace('json.dump(dict(config=c.__dict__, context=context, layer_index=index,','json.dump(dict(config=c.__dict__, context=context, layer_index=index,batch_size=batch,\n                       overlap_attention_merge=os.environ.get("GPT_OSS_OVERLAP_MERGE")=="1",\n                       live_topk_requests=result.graph.graph["live_topk_requests"],')
(Path(__file__).resolve().parent/'gpt_oss_layer.py').write_text(s)
compile(s,'gpt_oss_layer.py','exec')
