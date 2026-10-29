from pathlib import Path
p=Path(__file__).resolve().parent
s=(p/'gpt_oss_layer.py').read_text().replace('from end_to_end.gpt_oss_batched','from end_to_end.gpt_oss_streamed')
a=s.index("    if os.environ.get('GPT_OSS_TOPK_SIM_OVERRIDE','0')=='1':")
b=s.index('    phased=',a)
s=s[:a]+'''    if os.environ.get('GPT_OSS_TOPK_SIM_OVERRIDE','0')=='1':
        occupied={entry['node_id'] for entry in result.manifest}
        record=result.graph.graph['live_topk']
        mock_id=next(i for i in range(511,-1,-1) if i not in occupied)
        node=next(n for n in result.graph if n.instance_id==record['topk_id'])
        node.fn.mock_file=mock_id
        masks=[sum(1 << int(e) for e in ref['selected_experts']) for ref in refs]
        Path(f'{mock_id}.hex').write_text(''.join(f'{mask:064x}\\n' for mask in masks))
        record.update(mock_file=mock_id,selection='timed_simulation_override',mask_rows=batch)
''' +s[b:]
a=s.index('    for i in range(batch):\n        PHASE_NAMES')
b=s.index('    PHASE_NAMES={g:name',a)
s=s[:a]+"    PHASE_NAMES.update({20:'streamed_experts',21:'residual'})\n"+s[b:]
(p/'gpt_oss_streamed_program.py').write_text(s)
q=(p/'qualify_and_place.py').read_text().replace("'validation/campaign.json'","'validation/streamed-campaign.json'").replace('scripts/check_batch.py','scripts/check_streamed.py').replace("name=f'b{b}","name=f'streamed-b{b}").replace("example/out/b2_overlap","example/out/streamed_b2_overlap").replace("f'b2-overlap","f'streamed-b2-overlap")
(p/'qualify_streamed.py').write_text(q)
