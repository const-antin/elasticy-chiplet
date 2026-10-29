from pathlib import Path
s=(Path(__file__).resolve().parent/'gpt_oss_baseline.py').read_text()
s=s.replace('reduction_topology="tree", neighbor_collectives=False, batch_local_projections=False):','reduction_topology="tree", neighbor_collectives=False, batch_local_projections=False,\n                overlap_attention_merge=False):')
s=s.replace("    if x.shape != (1, c.hidden_size):\n        raise ValueError('single decode layer requires x shape [1, hidden_size]')\n    if k_cache.shape != v_cache.shape or tuple(k_cache.shape[1:]) != (c.num_key_value_heads, c.head_dim):\n        raise ValueError('cache shape must be [past, KV heads, head_dim]')",'''    batch = x.shape[0]
    if x.ndim != 2 or x.shape[1] != c.hidden_size or batch not in (1,2,4,8,16):
        raise ValueError('expected [batch, hidden], batch in 1/2/4/8/16')
    if k_cache.shape != v_cache.shape or k_cache.ndim != 4 or k_cache.shape[0] != batch or tuple(k_cache.shape[2:]) != (c.num_key_value_heads,c.head_dim):
        raise ValueError('independent caches must be [batch,past,KV,dim]')
    if attention_grid_shape is None or batch_local_projections or not live_topk:
        raise ValueError('batched experiment requires spatial attention, separate projections, and live top-k')
    if reduction_topology != 'linear':
        raise ValueError('batched experiment requires neighbor linear reductions')''')
s=s.replace("    selected = tuple(int(e) for e in selected_experts)\n", "    batch_selected = [tuple(map(int, row)) for row in selected_experts]\n    if len(batch_selected) != batch: raise ValueError('one top-k fixture per request')\n    selected = batch_selected[0]\n")
# Only builder's past count, not the reference.
a=s.index('def build_layer(')
s=s[:a]+s[a:].replace('    past = k_cache.shape[0]','    past = k_cache.shape[1]',1)
# Helpers implemented entirely with existing operators.
pos=s.index('    source = load(x,')
s=s[:pos]+'''    def split_batch(node):
        from step_py.ops import RetileStreamify, Flatten, Parallelize, PromoteOuter
        gid=node.group_id
        stream=RetileStreamify(graph,node,split_row=True,group_id=gid)
        stream=Flatten(graph,stream,0,1,group_id=gid)
        def split(src,n):
            if n==1:return [PromoteOuter(graph,src,group_id=gid)]
            p=Parallelize(graph,src,0,2,group_id=gid)
            even,odd=split((p,0),n//2),split((p,1),n//2)
            return [v for pair in zip(even,odd) for v in pair]
        before=set(graph)
        out=split(stream,batch)
        owner=node.chiplet_placement
        if owner is not None:
            for n in (set(graph)-before)|{stream,stream.input if hasattr(stream,'input') else stream}:
                if hasattr(n,'on_chiplet'):n.on_chiplet(domain=owner.domain,shard=owner.shard,grid_shape=owner.grid_shape)
        return out
    def join_batch(nodes,group):
        # Concatenate in request order, then assemble a B-row matrix.
        from step_py.ops import StaticReassemble, Flatten, Accum, PromoteOuter
        from step_py.datatype import Tile,Float32
        from step_py.functions import accum_fn,init_fn
        def combine(items):
            if len(items)==1:return items[0]
            return StaticReassemble(graph,[combine(items[::2]),combine(items[1::2])],1,group_id=group)
        joined=combine(nodes)
        flat=PromoteOuter(graph,Flatten(graph,joined,0,1,group_id=group),group_id=group)
        width=nodes[0].stream.stream_dtype.shape[1]
        packed=Accum(graph,flat,Tile(Float32(),(batch,width)),accum_fn.RetileRow(),
            init_fn.Empty((0,width),Float32()),1,False,1024,group_id=group)
        return PromoteOuter(graph,packed,group_id=group)
''' + s[pos:]
start=s.index('        flash = build_flashdecode_grid(')
end=s.index('        manifest.extend(flash.manifest)',start)
s=s[:start]+'''        from dataclasses import replace
        hp=head_parallel_degree
        qper=c.num_attention_heads//hp; kvper=c.num_key_value_heads//hp
        query_rows=[split_batch(n) for n in queries]
        key_rows=[split_batch(n) for n in current_k]
        value_rows=[split_batch(n) for n in current_v]
        qordered=[query_rows[h*qper+j][b] for h in range(hp) for b in range(batch) for j in range(qper)]
        kordered=[key_rows[h*kvper+j][b] for h in range(hp) for b in range(batch) for j in range(kvper)]
        vordered=[value_rows[h*kvper+j][b] for h in range(hp) for b in range(batch) for j in range(kvper)]
        def cache_order(t):
            return t.reshape(batch,past,hp,kvper,c.head_dim).permute(1,2,0,3,4).reshape(past,hp*batch*kvper,c.head_dim)
        expanded=replace(c,num_attention_heads=batch*c.num_attention_heads,num_key_value_heads=batch*c.num_key_value_heads)
        sinks=weights['attn.sinks'].reshape(hp,1,qper).expand(hp,batch,qper).reshape(-1)
        flash = build_flashdecode_grid(graph,qordered,kordered,vordered,cache_order(k_cache),cache_order(v_cache),sinks,expanded,
            layer_index=layer_index,position=position,grid_shape=attention_grid_shape,
            local_chunks=attention_local_chunks,head_parallel_degree=hp,sequence_parallel_degree=sequence_parallel_degree,
            tile_tokens=attention_tile_tokens,chiplet_domain=chiplet_domain+1,
            feedback_buffer=attention_feedback_buffer,reduction_topology=reduction_topology)
        if overlap_attention_merge:
            phases=flash.schedule['phase_groups']; old=set(phases['merge_levels']); scan=phases['local']
            for node in graph:
                if node.group_id in old: node.group_id=scan
            for route in flash.schedule['global_routes']:
                if route['phase_group'] in old:route['phase_group']=scan
            phases['global_merge']=scan; phases['merge_levels']=[scan] if old else []
        flash.schedule.update(batch_size=batch,overlap_attention_merge=overlap_attention_merge,
            request_head_order='head partition, request, local KV head, GQA query')
        for entry in flash.manifest:
            entry['batch_size']=batch
        attended_heads=[join_batch([flash.heads[(head//qper)*batch*qper+b*qper+head%qper]
            for b in range(batch)],flash.schedule['phase_groups']['normalize']) for head in range(c.num_attention_heads)]
''' +s[end:]
# The original MoE is retained per request, with independent live TopK. Projection matrices are batched.
start=s.index('    expert_indices = None\n',s.index('def build_layer'))
end=s.index("    output = add(hold(residual",start)
body=s[start:end]
body=body.replace('n for n in graph if n not in routing_before','n for n in graph if n not in routing_before and n.chiplet_placement is None')
body=body.replace('            distribute_root_io=neighbor_collectives)', '            distribute_root_io=neighbor_collectives, group_base=21+2*request)')
body=body.replace("        graph.graph['live_topk'] = dict(","        graph.graph['live_topk'] = dict(")
prefix='''    post_all,router_all=post,router
    post_rows,router_rows=split_batch(post),split_batch(router)
    mixtures=[];routings=[];expert_schedules=[];topk_schedules=[]
    for request in range(batch):
        phase_group=20+2*request
        selected=batch_selected[request]
        post,router=post_rows[request],router_rows[request]
'''
suffix='''        mixtures.append(mixture);routings.append(routing)
        expert_schedules.append(expert_kernel.schedule)
        topk_schedules.append(dict(graph.graph['live_topk'],request=request))
    phase_group=20+2*batch
    mixture=join_batch(mixtures,phase_group)
    routing=join_batch(routings,phase_group)
    post,router=post_all,router_all
    from types import SimpleNamespace
    expert_kernel=SimpleNamespace(output=mixture,schedule=dict(batch_size=batch,requests=expert_schedules,
        dispatch='independent runtime indices',expert_weight_reuse_across_requests=False))
    graph.graph['live_topk_requests']=topk_schedules
    graph.graph['batch_size']=batch
    graph.graph['batch_schedule']='shared projection weights; request-major expert waves'
'''
s=s[:start]+prefix+''.join('    '+line if line.strip() else line for line in body.splitlines(keepends=True))+suffix+s[end:]
# Return all selections rather than claiming a shared request selection.
s=s.replace('current_v, selected, manifest, expert_kernel)','current_v, tuple(batch_selected), manifest, expert_kernel)')
(Path(__file__).resolve().parent/'gpt_oss_batched.py').write_text(s)
compile(s,'gpt_oss_batched.py','exec')
