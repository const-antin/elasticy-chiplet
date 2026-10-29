from pathlib import Path
base=Path(__file__).resolve().parent
# Keep the proven batched projections/attention construction, replace only the
# per-request unrolled router/FFN with one temporal request stream.
s=(base/'gpt_oss_batched.py').read_text()
a=s.index('    post_all,router_all=post,router')
b=s.index("    output = add(hold(residual",a)
original=(base/'gpt_oss_baseline.py').read_text()
oa=original.index('    expert_indices = None\n',original.index('def build_layer'))
ob=original.index("    output = add(hold(residual",oa)
body=original[oa:ob]
body=body.replace('expert_indices = [PromoteOuter(graph, indices, group_id=phase_group)]','expert_indices = [indices]')
body=body.replace('        selected_logits = PromoteOuter(graph, selected_logits, group_id=phase_group)\n','')
body=body.replace('n for n in graph if n not in routing_before','n for n in graph if n not in routing_before and n.chiplet_placement is None')
body=body.replace('from end_to_end.gpt_oss_experts import build_expert_waves','from end_to_end.gpt_oss_experts_streamed import build_expert_waves')
prefix='''    from step_py.ops import RetileStreamify,Flatten,RepeatStatic,Accum,PromoteOuter
    from step_py.datatype import Tile,Float32
    from step_py.functions import accum_fn,init_fn
    def request_stream(matrix):
        rows=RetileStreamify(graph,matrix,split_row=True,group_id=phase_group)
        return rows
    post=request_stream(post)
    router_matrix=router
    # A singleton inside the request axis makes Shuffle operate independently
    # on each request. Shuffling the request axis itself would mix expert IDs.
    router=RepeatStatic(graph,request_stream(router),1,group_id=phase_group)
'''
suffix='''    def request_matrix(stream,width,group):
        matrix=Accum(graph,stream,Tile(Float32(),(batch,width)),accum_fn.RetileRow(),
            init_fn.Empty((0,width),Float32()),1,False,1024,group_id=group)
        return PromoteOuter(graph,matrix,group_id=group)
    mixture=request_matrix(mixture,c.hidden_size,20)
    routing=request_matrix(routing,c.experts_per_token,phase_group)
    router=router_matrix
    graph.graph['live_topk'].update(batch_size=batch,request_axis='outer to expert slots')
    graph.graph['live_topk_requests']=[graph.graph['live_topk']]
    graph.graph['batch_size']=batch
    graph.graph['batch_schedule']='shared projection weights; streamed request/expert axes'
    phase_group=21
'''
s=s[:a]+prefix+body+suffix+s[b:]
s=s.replace("    def hold(a, role):\n", """    def hold(a, role):
        if buffer_reconvergence and role.startswith('routing.'):
            from step_py.ops import RepeatStatic,Flatten
            row=RepeatStatic(graph,a,1,group_id=a.group_id)
            held=Bufferize(graph,row,1,group_id=a.group_id)
            replay=Streamify(graph,held,[],1,group_id=a.group_id)
            out=Flatten(graph,replay,0,1,group_id=a.group_id)
            bypass_buffers.append(dict(node_id=held.instance_id,replay_id=replay.instance_id,role=role,scope='one request'))
            return out
""")
(base/'gpt_oss_streamed.py').write_text(s)
e=(base/'experts_baseline.py').read_text()
e=e.replace("    if get_stream(inputs).shape != (1,1) or get_stream(routing_weights).shape != (1,1):\n        raise ValueError('expert waves require one-row source streams [1,1]')",'''    shape=get_stream(inputs).shape
    if len(shape)!=2 or shape[0]!=1 or get_stream(routing_weights).shape!=shape:
        raise ValueError(f'expert waves require matching [1,batch] row streams: {shape}, {get_stream(routing_weights).shape}')
    batch=int(shape[1])
    if batch < 1 or (batch > 1 and expert_indices is None):
        raise ValueError('batched expert waves require runtime indices')''')
e=e.replace('(0,1),(1,waves)', '(0,1),(batch,waves)')
e=e.replace('pad_matrix,(0,),(1,),route_width','pad_matrix,(0,),(batch,),route_width')
e=e.replace('schedule=dict(tensor_parallel=',"schedule=dict(batch_size=batch,request_axis='outer to expert slots',tensor_parallel=")
(base/'gpt_oss_experts_streamed.py').write_text(e)
compile(s,'gpt_oss_streamed','exec');compile(e,'gpt_oss_experts_streamed','exec')
