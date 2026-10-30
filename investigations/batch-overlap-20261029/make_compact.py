from pathlib import Path
p=Path(__file__).resolve().parent
s=(p/'attention_baseline.py').read_text()
# Generalize the existing streamed query API to also accept current K/V streams.
s=s.replace('query_stream=None, split_output_heads=True):','query_stream=None, split_output_heads=True, current_k_stream=None, current_v_stream=None):')
s=s.replace('query_streams=None, split_output_heads=True):','query_streams=None, split_output_heads=True, current_k_streams=None, current_v_streams=None):')
s=s.replace('or len(current_k)!=kv_heads or len(current_v)!=kv_heads:', 'or (current_k_stream is None and (len(current_k)!=kv_heads or len(current_v)!=kv_heads)):')
s=s.replace('    key_now=schedule(current_k); value_now=schedule(current_v)','    key_now=current_k_stream if current_k_stream is not None else schedule(current_k)\n    value_now=current_v_stream if current_v_stream is not None else schedule(current_v)')
s=s.replace('or len(current_k)!=config.num_key_value_heads or len(current_v)!=config.num_key_value_heads:', 'or (current_k_streams is None and (len(current_k)!=config.num_key_value_heads or len(current_v)!=config.num_key_value_heads)):')
s=s.replace('current_k[kl:kh],current_v[kl:kh],','None if current_k is None else current_k[kl:kh],None if current_v is None else current_v[kl:kh],')
s=s.replace('query_stream=None if query_streams is None else query_streams[h],split_output_heads=split_output_heads)', 'query_stream=None if query_streams is None else query_streams[h],split_output_heads=split_output_heads,\n            current_k_stream=None if current_k_streams is None else current_k_streams[h],\n            current_v_stream=None if current_v_streams is None else current_v_streams[h])')
# Fail early on mismatched optional stream lists.
s=s.replace('    kv_per_partition=config.num_key_value_heads//hp', '''    if (current_k_streams is None) != (current_v_streams is None):
        raise ValueError('provide both current K and V stream lists')
    if current_k_streams is not None and (len(current_k_streams)!=hp or len(current_v_streams)!=hp):
        raise ValueError('one current K/V stream per head partition required')
    kv_per_partition=config.num_key_value_heads//hp''')
s=s.replace('current_v_stream=None):','current_v_stream=None, streaming_partials=False):')
s=s.replace('current_v_streams=None):','current_v_streams=None, streaming_partials=False):')
s=s.replace('current_v_stream=None if current_v_streams is None else current_v_streams[h])','current_v_stream=None if current_v_streams is None else current_v_streams[h],streaming_partials=streaming_partials)')
s=s.replace('    def merge(a,b):', """    def drain(node, streaming):
        # Preserve a full drain at phase boundaries; within the overlapping
        # phase, one completed query head can move on immediately.
        row=own(RepeatStatic(graph,node,1,group_id=gid)) if streaming else node
        held=own(Bufferize(graph,row,1,group_id=gid))
        replay=own(Streamify(graph,held,[],1,group_id=gid))
        return own(Flatten(graph,replay,0,1,group_id=gid)) if streaming else replay
    def merge(a,b):""")
s=s.replace('            held=own(Bufferize(graph,node,1,group_id=gid))\n            drained.append(own(Streamify(graph,held,[],1,group_id=gid)))','            drained.append(drain(node,streaming_partials))')
s=s.replace('            result=tuple(own(Streamify(graph,own(Bufferize(graph,node,1,group_id=gid)),\n                                       [],1,group_id=gid)) for node in result)','            if not streaming_partials:\n                result=tuple(drain(node,False) for node in result)')
s=s.replace('        gid=merge_group+int(count>1)','        if streaming_partials:\n            global_state=tuple(drain(node,False) for node in global_state)\n        gid=merge_group+int(count>1)')
(p/'attention_request_streams.py').write_text(s)
s=(p/'gpt_oss_streamed.py').read_text()
a=s.index('        query_rows=[split_batch(n) for n in queries]')
b=s.index('        if overlap_attention_merge:',a)
s=s[:a]+'''        from step_py.ops import RetileStreamify,StaticReassemble,Parallelize,Flatten,Accum,PromoteOuter
        from step_py.datatype import Tile,Float32
        from step_py.functions import accum_fn,init_fn
        from step_py.kernels.attention_request_streams import build_spatial_attention
        def serial_heads(nodes):
            streams=[Flatten(graph,RetileStreamify(graph,n,split_row=True,group_id=0),0,1,group_id=0) for n in nodes]
            def interleave(items):
                if len(items)==1:return items[0]
                return StaticReassemble(graph,[interleave(items[::2]),interleave(items[1::2])],0,group_id=0)
            return PromoteOuter(graph,interleave(streams),group_id=0)
        query_streams=[serial_heads(queries[h*qper:(h+1)*qper]) for h in range(hp)]
        key_streams=[serial_heads(current_k[h*kvper:(h+1)*kvper]) for h in range(hp)]
        value_streams=[serial_heads(current_v[h*kvper:(h+1)*kvper]) for h in range(hp)]
        def cache_order(t):
            return t.reshape(batch,past,hp,kvper,c.head_dim).permute(1,2,0,3,4).reshape(past,hp*batch*kvper,c.head_dim)
        expanded=replace(c,num_attention_heads=batch*c.num_attention_heads,num_key_value_heads=batch*c.num_key_value_heads)
        sinks=weights['attn.sinks'].reshape(hp,1,qper).expand(hp,batch,qper).reshape(-1)
        flash = build_spatial_attention(graph,None,None,None,cache_order(k_cache),cache_order(v_cache),expanded,
            sinks=sinks,window_size=c.sliding_window if layer_index%2==0 else None,
            position=position,grid_shape=attention_grid_shape,
            local_chunks=attention_local_chunks,head_parallel_degree=hp,sequence_parallel_degree=sequence_parallel_degree,
            tile_tokens=attention_tile_tokens,chiplet_domain=chiplet_domain+1,
            feedback_buffer=attention_feedback_buffer,reduction_topology=reduction_topology,
            query_streams=query_streams,current_k_streams=key_streams,current_v_streams=value_streams,split_output_heads=False,streaming_partials=overlap_attention_merge)
''' +s[b:]
a=s.index('        attended_heads=[join_batch(')
b=s.index('        manifest.extend(flash.manifest)',a)
s=s[:a]+'''        # Split by original query head only. Each lane carries B request rows.
        attended_heads=[]
        gid=flash.schedule['phase_groups']['normalize']
        for partition,head_stream in enumerate(flash.head_streams):
            def split_heads(src,n):
                if n==1:return [src]
                node=Parallelize(graph,src,0,2,group_id=gid)
                even,odd=split_heads((node,0),n//2),split_heads((node,1),n//2)
                return [v for pair in zip(even,odd) for v in pair]
            for local_head,lane in enumerate(split_heads(Flatten(graph,head_stream,0,1,group_id=gid),qper)):
                before=set(graph)
                matrix=Accum(graph,PromoteOuter(graph,lane,group_id=gid),Tile(Float32(),(batch,c.head_dim)),accum_fn.RetileRow(),
                    init_fn.Empty((0,c.head_dim),Float32()),1,False,1024,group_id=gid)
                matrix=PromoteOuter(graph,matrix,group_id=gid)
                own_projection(set(graph)-before,partition*qper+local_head)
                attended_heads.append(matrix)
''' +s[b:]
# Remove the now-unused per-request unrolling helpers entirely.
a=s.index('    def split_batch(node):');b=s.index('    source = load(x,',a)
s=s[:a]+s[b:]
(p/'gpt_oss_compact.py').write_text(s)
compile(s,'gpt_oss_compact','exec')
