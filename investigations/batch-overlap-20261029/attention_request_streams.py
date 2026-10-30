"""Spatial GQA decode using the shared online-softmax Scan kernel.

Each chiplet processes one KV block against a matrix of its GQA queries.
Only query matrices and running states are retained across KV blocks.
"""
from dataclasses import dataclass
from math import ceil, log2
from types import SimpleNamespace
import torch
from step_py.ops import (LinearOffChipLoad, BinaryMap, UnaryMap, Bufferize,
    Streamify, RepeatStatic, StaticReassemble, Flatten, PromoteOuter, Parallelize,
    balanced_chiplet_grid, Accum, RetileStreamify, FlatmapCounter, RepeatRef, Reshape)
from step_py.utility_ops import MetadataGen
from step_py.functions import map_fn, accum_fn, init_fn
from step_py.datatype import Tile, Float32
from step_py.kernels.online_softmax import _online_softmax_tail


@dataclass(frozen=True)
class SpatialAttentionConfig:
    """Model-independent dimensions for single-token causal GQA decode."""
    num_attention_heads: int
    num_key_value_heads: int
    head_dim: int

    def __post_init__(self):
        if any(type(v) is not int or v<1 for v in (
                self.num_attention_heads,self.num_key_value_heads,self.head_dim)):
            raise ValueError('attention dimensions must be positive integers')
        if self.num_attention_heads%self.num_key_value_heads:
            raise ValueError('query heads must divide evenly into KV-head groups')


@dataclass
class SpatialAttentionGraph:
    heads: list
    partials: list
    manifest: list
    schedule: dict
    head_streams: list | None = None


def _build_head_partition(graph, queries, current_k, current_v, k_cache,
                           v_cache, sinks, config, *, window_size=None, position=None,
                           grid_shape=(8, 8), local_chunks=1, tile_tokens=16,
                           chiplet_domain=1, input_group=0, scan_group=2, merge_group=3,
                           rank_offset=0, head_offset=0, kv_offset=0,
                           physical_grid_shape=None, feedback_buffer=False, reduction_topology="tree", query_stream=None, split_output_heads=True, current_k_stream=None, current_v_stream=None, streaming_partials=False):
    """Merge unnormalized states along rows, then column zero, then divide.

    Shards own balanced ranges of GLOBAL token indices including the current
    token. The current token is a separate live partial on its owning chiplet;
    cached tokens use masked streaming tiles. Optional attention sinks are merged once per head
    at the partition root. Empty states use a finite max seed and exactly zero l/O.
    """
    gy,gx=grid_shape
    physical_grid_shape=physical_grid_shape or grid_shape
    physical_width=physical_grid_shape[1]
    if any(type(x) is not int or x < 1 for x in (gy,gx,local_chunks,tile_tokens)):
        raise ValueError('grid dimensions, local_chunks and tile_tokens must be positive integers')
    heads,kv_heads,d=config.num_attention_heads,config.num_key_value_heads,config.head_dim
    repeats=heads//kv_heads
    if (queries is not None and len(queries)!=heads) or (current_k_stream is None and (len(current_k)!=kv_heads or len(current_v)!=kv_heads)):
        raise ValueError('query and current KV head counts do not match config')
    past=k_cache.shape[0]; total=past+1; count=gy*gx
    position=past if position is None else position
    if position < past:
        raise ValueError("position cannot precede cached past tokens")
    cache_start=position-past
    window_start=max(cache_start,position+1-window_size) if window_size is not None else cache_start
    manifest=[]; roles={}; engines=[]; routes=[]
    gid=scan_group
    rank=0
    role='query_schedule'
    def own(node):
        node.on_chiplet(domain=chiplet_domain,shard=rank+rank_offset,grid_shape=physical_grid_shape)
        roles[node.instance_id]=dict(node_id=node.instance_id,rank=rank+rank_offset,role=role,
                                     operator=type(node).__name__)
        return node
    def binary(a,b,fn,st_from_input=0):
        return own(BinaryMap(graph,a,b,fn,False,1024,group_id=gid,st_from_input=st_from_input))
    def unary(a,fn):
        return own(UnaryMap(graph,a,fn,False,1024,group_id=gid))
    def load(value,name,category,shape,stride,tile):
        node=own(LinearOffChipLoad(value.contiguous(),stride,shape,*tile,1,group_id=gid))
        graph.add_node(node)
        manifest.append(dict(name=name,category=category,elements=value.numel(),
                             bytes=int(node.off_chip_traffic()),node_id=node.instance_id,
                             rank=rank+rank_offset))
        return node
    def radix(n):
        if n <= 3: return n
        for r in (2, 3):
            if n % r == 0: return r
        raise ValueError('head schedule needs a count factorizable into 2 and 3')
    def schedule(streams):
        # Bounded-fanin round-robin merge. Interleave even/odd substreams so
        # the tree emits ascending head IDs rather than bit-reversed IDs.
        def combine(items):
            if len(items)==1: return items[0]
            r=radix(len(items))
            children=[combine(items[i::r]) for i in range(r)]
            return StaticReassemble(graph,children,merge_rank=1,group_id=input_group)
        merged=combine(streams)
        flat=Flatten(graph,merged,0,1,group_id=input_group)
        return PromoteOuter(graph,flat,group_id=input_group)
    if query_stream is None:
        query_stream=schedule(queries)
        # Fold only the fixed GQA head axis into a query matrix. The KV block
        # axis remains the innermost scan axis; no sequence-sized replay exists.
        query_matrices=[]
        for h in range(kv_heads):
            q=schedule(queries[h*repeats:(h+1)*repeats])
            query_matrices.append(PromoteOuter(graph,Accum(graph,q,Tile(Float32(),(repeats,d)),
                accum_fn.RetileRow(),init_fn.Empty((0,d),Float32()),1,False,1024,
                group_id=input_group),group_id=input_group))
        grouped_queries=schedule(query_matrices)
    else:
        # A producer may already stream ascending query heads. Retile only
        # each fixed GQA family; do not demultiplex and reassemble its heads.
        if tuple(query_stream.stream.shape)!=(1,heads) or query_stream.stream.stream_dtype.shape!=(1,d):
            raise ValueError('query stream must be [1, heads] of [1, head_dim] tiles')
        shaped=own(Reshape(graph,query_stream,repeats,0,False,group_id=input_group))
        grouped_queries=own(Accum(graph,shaped,Tile(Float32(),(repeats,d)),
            accum_fn.RetileRow(),init_fn.Empty((0,d),Float32()),1,False,1024,group_id=input_group))
        # The live-token branch may wait for the local scan. Drain its fixed
        # query-head batch independently so it cannot block GQA matrix assembly.
        held=own(Bufferize(graph,query_stream,1,group_id=input_group))
        query_stream=own(Streamify(graph,held,[],1,group_id=input_group))
    key_now=current_k_stream if current_k_stream is not None else schedule(current_k)
    value_now=current_v_stream if current_v_stream is not None else schedule(current_v)
    def expand_gqa(source):
        return Flatten(graph,RepeatStatic(graph,source,repeats,group_id=input_group),0,1,group_id=input_group)
    key_now=expand_gqa(key_now); value_now=expand_gqa(value_now)
    def drain(node, streaming):
        # Preserve a full drain at phase boundaries; within the overlapping
        # phase, one completed query head can move on immediately.
        row=own(RepeatStatic(graph,node,1,group_id=gid)) if streaming else node
        held=own(Bufferize(graph,row,1,group_id=gid))
        replay=own(Streamify(graph,held,[],1,group_id=gid))
        return own(Flatten(graph,replay,0,1,group_id=gid)) if streaming else replay
    def merge(a,b):
        maximum=binary(a[0],b[0],map_fn.Max())
        factors=[unary(binary(s[0],maximum,map_fn.Sub()),map_fn.Exp()) for s in (a,b)]
        outputs=[binary(binary(a[i],factors[0],map_fn.Mul()),
                        binary(b[i],factors[1],map_fn.Mul()),map_fn.Add()) for i in (1,2)]
        return (maximum,*outputs)
    partials=[]
    for rank in range(count):
        gid=scan_group; role='local_attention'
        begin=rank*total//count; end=(rank+1)*total//count
        read_begin=max(begin,window_start-cache_start)
        cached_end=max(read_begin,min(end,past)); valid=max(0,cached_end-read_begin)
        steps=max(local_chunks,ceil(ceil(valid/tile_tokens)/local_chunks)*local_chunks)
        padded=steps*tile_tokens
        # One external pass in [KV head, block] order. Grouped matmuls reuse
        # each block across query rows inside the bounded matrix operation.
        def kv_stream(cache,name,transposed=False):
            packed=torch.zeros(kv_heads,padded,d,device=cache.device,dtype=cache.dtype)
            if valid:
                packed[:,:valid]=cache[read_begin:cached_end].transpose(0,1)
            tiles=packed.reshape(kv_heads,steps,tile_tokens,d)
            if transposed:
                tiles=tiles.transpose(-1,-2).contiguous()
            src=load(tiles,f'flash.{rank+rank_offset}.{name}','kv_read',(kv_heads,steps),
                     (steps,1), (d,tile_tokens) if transposed else (tile_tokens,d))
            manifest[-1].update(useful_bytes=valid*kv_heads*d*src.n_byte,
                padding_bytes=(padded-valid)*kv_heads*d*src.n_byte,
                kv_head_range=[kv_offset,kv_offset+kv_heads],
                token_range=[read_begin+cache_start,cached_end+cache_start])
            return src
        keys=kv_stream(k_cache,'k'); values=kv_stream(v_cache,'v',True)
        received=own(RepeatStatic(graph,grouped_queries,steps,group_id=gid))
        scores=unary(binary(received,keys,map_fn.Matmul(True)),map_fn.MulImmediate(float(d**-.5)))
        # A scalar block counter generates the mask, with O(1) source storage.
        # MaskCol interprets a wrapped negative count as zero valid columns.
        role='mask_generation'
        mask_steps=own(MetadataGen(torch.tensor(steps,dtype=torch.uint64),group_id=gid))
        extent=own(RepeatStatic(graph,mask_steps,kv_heads,group_id=gid))
        pos=unary(own(FlatmapCounter(graph,extent,group_id=gid)),map_fn.MulImmediate(tile_tokens))
        length=own(MetadataGen(torch.tensor(valid,dtype=torch.uint64),group_id=gid))
        lengths=own(RepeatRef(graph,own(RepeatStatic(graph,length,kv_heads,group_id=gid)),pos,group_id=gid))
        remaining=binary(lengths,pos,map_fn.Sub())
        mask=unary(remaining,map_fn.MaskCol(Tile(Float32(),(1,tile_tokens))))
        # 0/1 -> -inf/0 without 0 * infinity (which would create NaNs).
        bias=binary(unary(mask,map_fn.AddImmediate(-1.0)),mask,map_fn.Div())
        role='local_attention'
        # Keep the dynamic mask shape first, but inherit the tensor score
        # boundaries. Scalar mask markers lack the two physical tile axes;
        # taking them collapses every block into one native row-max reduction.
        scores=binary(bias,scores,map_fn.Add(),st_from_input=1)
        counter=own(MetadataGen(torch.tensor(steps//local_chunks,dtype=torch.uint64),group_id=gid))
        before=set(graph)
        state=_online_softmax_tail(graph,SimpleNamespace(query_per_kvhead=repeats,
                num_kv_heads=kv_heads,head_dim=d),scores,values,counter,
                {name:1024 for name in ('matmul','exp','multv','tile_wise_rowsum',
                                       'intra_tile_rowsum','softmax_div')},gid,
                chunk_factor=local_chunks,chunk_ctr_metadata=counter,
                scores_masked=True,return_partial=True,feedback_buffer=feedback_buffer)
        for node in set(graph)-before:
            own(node)
        # Restore the public per-query-head partial stream only after the
        # block scan and local chunk merge have finished.
        state=tuple(own(RetileStreamify(graph,n,split_row=True,group_id=gid))
                    for n in state)
        role='partial_drain'
        # Greedy scan-phase PMUs hold the small final states across any late
        # global-merge configuration. Never put a bare TakeLast across phases.
        drained=[]
        for index,node in enumerate(state):
            if index==0 and count==1 and sinks is None:
                # The final maximum already feeds this merge's scale factors;
                # normalization needs only l/O, so do not create an unused tap.
                drained.append(node)
                continue
            drained.append(drain(node,streaming_partials))
        gid=merge_group
        state=tuple(drained)
        role='current_token'
        if begin<=past<end:
            logit=unary(binary(query_stream,key_now,map_fn.Matmul(True)),map_fn.MulImmediate(float(d**-.5)))
            ones=load(torch.ones(heads,1,1),f'flash.{rank+rank_offset}.current.ones','constants',(heads,),(1,),(1,1))
            state=merge(state,(logit,ones,value_now))
        partials.append(state)
        engines.append(dict(rank=rank+rank_offset,grid=[(rank+rank_offset)//physical_width,(rank+rank_offset)%physical_width],token_range=[begin+cache_start,end+cache_start],
                            cached_range=[read_begin+cache_start,cached_end+cache_start],
                            kv_head_range=[kv_offset,kv_offset+kv_heads],
                            query_head_range=[head_offset,head_offset+heads],
                            visible_cached_tokens=valid,
                            current_token=begin<=past<end,local_chunks=local_chunks,
                            padded_tokens=padded,steps=steps,heads=heads,kv_heads=kv_heads,
                            query_receiver=received.instance_id,
                            partial_nodes=[n.instance_id for n in drained]))
    gid=merge_group
    def tree(items,axis,first_level):
        nonlocal rank,role,gid
        level=first_level
        while len(items)>1:
            gid=merge_group+level
            nxt=[]
            for i in range(0,len(items),2):
                if i+1==len(items): nxt.append(items[i]); continue
                a,rank=items[i]; b,source=items[i+1]; role='global_'+axis+'_merge'
                result=merge(a,b)
                # Drain each level before later levels configure on this chiplet.
                # Only these small PMUs remain live across the phase boundary.
                final_level=level==row_levels+column_levels-1
                result=tuple(node if index==0 and final_level and sinks is None else
                    own(Streamify(graph,own(Bufferize(graph,node,1,group_id=gid)),
                                  [],1,group_id=gid)) for index,node in enumerate(result))
                routes.append(dict(source=source+rank_offset,destination=rank+rank_offset,axis=axis,
                                   merge_level=level,phase_group=gid,
                                   partial_nodes=[n.instance_id for n in b],
                                   output_nodes=[n.instance_id for n in result],
                                   elements=heads*(d+2)))
                nxt.append((result,rank))
            items=nxt
            level+=1
        return items[0]
    if reduction_topology == "linear":
        from step_py.kernels.reduction import linear_grid_reduce
        def combine(left, right, destination):
            nonlocal rank, role, gid
            a, _ = left; b, source = right
            rank=destination; gid=merge_group
            axis='row' if source//gx == rank//gx else 'column'
            role='global_'+axis+'_merge'
            result=merge(a,b)
            # Small final-state buffers preserve draining across the normalize
            # boundary. Every neighbor merge runs in this SAME phase.
            # Concurrent merges have no phase boundary between them. Stream
            # their partial states directly; the local FlashDecode drains and
            # final root drain retain the phase-boundary storage.
            if not streaming_partials:
                result=tuple(drain(node,False) for node in result)
            routes.append(dict(source=source+rank_offset,destination=rank+rank_offset,axis=axis,
                merge_level=0,phase_group=gid,partial_nodes=[n.instance_id for n in b],
                output_nodes=[n.instance_id for n in result],elements=heads*(d+2)))
            return result,rank
        (global_state,rank),_=linear_grid_reduce(
            [((state,r),r) for r,state in enumerate(partials)],gx,combine)
        if streaming_partials:
            global_state=tuple(drain(node,False) for node in global_state)
        gid=merge_group+int(count>1)
    else:
        row_levels=ceil(log2(gx)); column_levels=ceil(log2(gy))
        rows=[tree([(partials[y*gx+x],y*gx+x) for x in range(gx)],'row',0) for y in range(gy)]
        global_state,rank=tree(rows,'column',row_levels)
        gid=merge_group+row_levels+column_levels
    if sinks is not None:
        role='sink'
        sink=load(sinks.reshape(heads,1,1),f'flash.{rank_offset}.sinks','weights',(heads,),(1,),(1,1))
        ones=load(torch.ones(heads,1,1),f'flash.{rank_offset}.sink.ones','constants',(heads,),(1,),(1,1))
        zeros=load(torch.zeros(heads,1,d),f'flash.{rank_offset}.sink.zeros','constants',(heads,),(1,),(1,d))
        global_state=merge(global_state,(sink,ones,zeros))
    role='normalize'
    output=binary(global_state[2],global_state[1],map_fn.Div())
    flat=own(Flatten(graph,output,0,1,group_id=gid)) if split_output_heads else None
    outputs=[None]*heads
    def split_heads(source, indices):
        if len(indices)==1:
            outputs[indices[0]]=own(PromoteOuter(graph,source,group_id=gid))
            return
        r=radix(len(indices))
        node=own(Parallelize(graph,source,0,r,group_id=gid))
        for i in range(r): split_heads((node,i),indices[i::r])
    if split_output_heads:split_heads(flat,list(range(heads)))
    else:outputs=[]
    schedule_info=dict(implementation='online_flashdecode',grid_shape=list(grid_shape),
        chiplet_count=count,local_chunks=local_chunks,tile_tokens=tile_tokens,
        chiplet_domain=chiplet_domain,query_position=position,engines=engines,global_routes=routes,
        node_roles=roles,query_source=grouped_queries.instance_id,output_rank=rank+rank_offset,
        output_node=output.instance_id,sink_copies=int(sinks is not None),current_token_copies=1,
        local_external_kv_bytes=sum(x['bytes'] for x in manifest if x['category']=='kv_read'),
        global_merge_payload_elements=sum(x['elements'] for x in routes),
        phase_groups=dict(local=scan_group,global_merge=merge_group,
                          merge_levels=list(range(merge_group,gid)),normalize=gid))
    return SpatialAttentionGraph(outputs,partials,manifest,schedule_info,[output])


def build_spatial_attention(graph, queries, current_k, current_v, k_cache,
                           v_cache, config, *, sinks=None, window_size=None, position=None,
                           head_parallel_degree=1, sequence_parallel_degree=None,
                           grid_shape=None, local_chunks=1, tile_tokens=16,
                           chiplet_domain=1, input_group=0, scan_group=2, merge_group=3,
                           feedback_buffer=False, reduction_topology="tree", query_streams=None, split_output_heads=True, current_k_streams=None, current_v_streams=None, streaming_partials=False):
    """Build streaming single-token attention, including the live current K/V.

    ``queries`` contains one [1, head_dim] tile stream per query head;
    ``current_k`` and ``current_v`` contain one per KV head. Cache tensors
    have shape [past_tokens, KV_heads, head_dim] and exclude the current token.
    Alternatively pass queries=None and query_streams, one [1, Q/HP] stream
    of [1, head_dim] tiles per head partition in ascending query-head order.
    This avoids splitting and reassembling an already serialized projection.
    split_output_heads=False similarly returns only head_streams, one ordered
    normalized [1,Q/HP] stream per partition; heads is then empty.
    Queries and keys must already have any positional encoding applied.
    ``position`` is the global index of the current token; cached positions
    are the immediately preceding contiguous indices. A window includes the
    current token. Optional sinks are one logit per query head, merged once.

    Returns per-query-head output streams, per-chiplet unnormalized partials,
    a reader manifest (useful and padding bytes separately), and logical
    ownership/reduction metadata. The compiler determines physical placement.
    ``input_group`` schedules input heads and lets the kernel compose after
    earlier model phases. Local scan finals drain into PMUs before
    ``merge_group`` is configured.
    reduction_topology="linear" runs row/column neighbor merges in one phase;
    "tree" retains separate balanced-tree levels. Both normalize only at the root.
    Reduction levels occupy consecutive phase groups starting there, followed
    by a final sink/normalization phase (reported in ``schedule.phase_groups``).
    ``local_chunks`` controls interleaved scans within each chiplet, independently
    of both spatial degrees. See spatial_attention.md for limits and examples.

    Logical rank = head_partition * sequence_parallel_degree + sequence_partition.
    GQA groups stay intact: KV heads (and their queries) are partitioned together.
    Each rectangular sequence subgrid reduces only its own head partition.
    """
    from dataclasses import replace
    if (queries is not None and len(queries)!=config.num_attention_heads) or (current_k_streams is None and (len(current_k)!=config.num_key_value_heads or len(current_v)!=config.num_key_value_heads)):
        raise ValueError('query and current KV head counts do not match config')
    if k_cache.shape!=v_cache.shape or tuple(k_cache.shape[1:])!=(config.num_key_value_heads,config.head_dim):
        raise ValueError('cache shape must be [past_tokens, KV heads, head_dim]')
    if sinks is not None and tuple(sinks.shape)!=(config.num_attention_heads,):
        raise ValueError('sinks must contain one logit per query head')
    if window_size is not None and (type(window_size) is not int or window_size<1):
        raise ValueError('window_size must be a positive integer or None')
    if position is not None and (type(position) is not int or position<k_cache.shape[0]):
        raise ValueError('position must be an integer at least past_tokens')
    if any(type(v) is not int or v<1 for v in (head_parallel_degree,local_chunks,tile_tokens)):
        raise ValueError('head_parallel_degree, local_chunks and tile_tokens must be positive integers')
    if grid_shape is not None and (len(grid_shape)!=2 or
            any(type(v) is not int or v<1 for v in grid_shape)):
        raise ValueError('grid_shape must contain two positive integers')
    if any(type(v) is not int or v<0 for v in (input_group,scan_group,merge_group)):
        raise ValueError('phase groups must be nonnegative integers')
    if not input_group<=scan_group<merge_group:
        raise ValueError('require input_group <= scan_group < merge_group')
    if reduction_topology not in ("tree", "linear"):
        raise ValueError("reduction_topology must be tree or linear")
    hp=head_parallel_degree
    if sequence_parallel_degree is None:
        grid_shape=grid_shape or (8,8)
        sequence_parallel_degree=grid_shape[0]*grid_shape[1]//hp if hp else 0
    sp=sequence_parallel_degree
    if any(type(v) is not int or v<1 for v in (hp,sp)):
        raise ValueError('head_parallel_degree and sequence_parallel_degree must be positive integers')
    if hp>config.num_key_value_heads or config.num_key_value_heads%hp:
        raise ValueError('head parallel degree must divide the number of KV heads')
    grid_shape=grid_shape or balanced_chiplet_grid(hp*sp)
    if grid_shape[0]*grid_shape[1]!=hp*sp:
        raise ValueError('grid chiplet count must equal head_parallel_degree * sequence_parallel_degree')
    rows,cols=grid_shape
    if sp>=cols and sp%cols==0:
        local_grid=(sp//cols,cols)
    elif sp<cols and cols%sp==0:
        local_grid=(1,sp)
    else:
        raise ValueError('sequence partitions must form rectangular blocks of the physical grid')
    if queries is None and query_streams is None:raise ValueError('queries or query_streams required')
    if queries is not None and query_streams is not None:raise ValueError('provide queries or query_streams, not both')
    if query_streams is not None and len(query_streams)!=hp:raise ValueError('one query stream per head partition required')
    if (current_k_streams is None) != (current_v_streams is None):
        raise ValueError('provide both current K and V stream lists')
    if current_k_streams is not None and (len(current_k_streams)!=hp or len(current_v_streams)!=hp):
        raise ValueError('one current K/V stream per head partition required')
    kv_per_partition=config.num_key_value_heads//hp
    queries_per_kv=config.num_attention_heads//config.num_key_value_heads
    q_per_partition=kv_per_partition*queries_per_kv
    local_config=replace(config,num_attention_heads=q_per_partition,
                          num_key_value_heads=kv_per_partition)
    heads=[];head_streams=[];partials=[];manifest=[];engines=[];routes=[];roles={};partitions=[]
    for h in range(hp):
        kl=h*kv_per_partition; kh=kl+kv_per_partition
        ql=h*q_per_partition; qh=ql+q_per_partition
        part=_build_head_partition(graph,None if queries is None else queries[ql:qh],None if current_k is None else current_k[kl:kh],None if current_v is None else current_v[kl:kh],
            k_cache[:,kl:kh],v_cache[:,kl:kh],None if sinks is None else sinks[ql:qh],local_config,
            window_size=window_size,position=position,grid_shape=local_grid,
            local_chunks=local_chunks,tile_tokens=tile_tokens,chiplet_domain=chiplet_domain,
            input_group=input_group,scan_group=scan_group,merge_group=merge_group,rank_offset=h*sp,
            head_offset=ql,kv_offset=kl,physical_grid_shape=grid_shape,feedback_buffer=feedback_buffer,reduction_topology=reduction_topology,
            query_stream=None if query_streams is None else query_streams[h],split_output_heads=split_output_heads,
            current_k_stream=None if current_k_streams is None else current_k_streams[h],
            current_v_stream=None if current_v_streams is None else current_v_streams[h],streaming_partials=streaming_partials)
        heads.extend(part.heads);head_streams.extend(part.head_streams);partials.extend(part.partials);manifest.extend(part.manifest)
        for engine in part.schedule['engines']:
            engine.update(head_partition=h,sequence_partition=engine['rank']-h*sp)
        for route in part.schedule['global_routes']: route['head_partition']=h
        engines.extend(part.schedule['engines']);routes.extend(part.schedule['global_routes'])
        roles.update(part.schedule['node_roles'])
        partitions.append(dict(head_partition=h,kv_head_range=[kl,kh],query_head_range=[ql,qh],
            ranks=list(range(h*sp,(h+1)*sp)),query_source=part.schedule['query_source'],
            output_rank=part.schedule['output_rank'],output_node=part.schedule['output_node']))
    useful=sum(e.get('useful_bytes',0) for e in manifest)
    padding=sum(e.get('padding_bytes',0) for e in manifest)
    schedule=dict(implementation='online_flashdecode',reduction_topology=reduction_topology,grid_shape=list(grid_shape),
        chiplet_count=hp*sp,head_parallel_degree=hp,sequence_parallel_degree=sp,
        local_chunks=local_chunks,tile_tokens=tile_tokens,chiplet_domain=chiplet_domain,
        feedback_buffer=feedback_buffer,engines=engines,global_routes=routes,node_roles=roles,head_partitions=partitions,
        output_ranks=[p['output_rank'] for p in partitions],
        sink_copies_per_head=int(sinks is not None),current_token_copies_per_head=1,
        local_external_kv_bytes=useful+padding,useful_kv_bytes=useful,padding_kv_bytes=padding,
        global_merge_payload_elements=sum(e['elements'] for e in routes),
        query_position=k_cache.shape[0] if position is None else position,
        phase_groups=part.schedule['phase_groups'])
    return SpatialAttentionGraph(heads,partials,manifest,schedule,head_streams)
