"""Bounded shared-latent FlashDecode composition (native numerical Stage2).
One [B,D] cache block feeds both QK and PV. Unlike dense-GQA helper there is no
second value-cache read and no transpose/identity-matrix temporary. Plain PV
Matmul is a known subsequent hardware lowering requirement.
"""
from math import ceil
import torch
from step_py.ops import (UnaryMap,BinaryMap,Scan,TakeLast,Flatten,RepeatStatic,
                         Accum,Bufferize,Streamify,LinearOffChipLoad,FlatmapCounter,
                         RepeatRef,Broadcast,RetileStreamify,get_stream,PromoteOuter)
from step_py.utility_ops import MetadataGen,ConsumerContext
from step_py.datatype import Tile,Float32
from step_py.functions import map_fn as F,accum_fn,init_fn
SEED=-3.3895313892515355e38

def build_shared_latent_scan(graph,queries,blocks,bias,*,heads,width,steps,
        local_chunks=1,group_id=0,owner=None,reduce_group_id=None,v_blocks=None):
    """queries:[1] tile[H,D], blocks:[1,steps] tile[B,D], bias tile[1,B].
    All inputs must already have matching owner; output (m,l,O) has [1] shape.
    `bias` may be a generated causal/padding mask or sparse validity stream.
    No normalization or attention sink is inserted here.
    """
    if steps<local_chunks or steps%local_chunks:raise ValueError('steps must be positive multiple of C')
    rgid = group_id if reduce_group_id is None else reduce_group_id
    old=set(graph)
    def u(x,f,gid=group_id):return UnaryMap(graph,x,f,False,1024,group_id=gid)
    def b(x,y,f,gid=group_id):return BinaryMap(graph,x,y,f,False,1024,group_id=gid,st_from_input=0)
    q=RepeatStatic(graph,queries,steps,group_id=group_id)
    score=u(b(q,blocks,F.Matmul(True)),F.MulImmediate(width**-.5))
    score=BinaryMap(graph,bias,score,F.Add(),False,1024,group_id=group_id,st_from_input=1)
    ctr=MetadataGen(torch.tensor(steps//local_chunks,dtype=torch.uint64),group_id=group_id);graph.add_node(ctr)
    ctr=RepeatStatic(graph,ctr,1,group_id=group_id)
    row=Tile(Float32(),(heads,1));out=Tile(Float32(),(heads,width))
    sm=Scan(graph,u(score,F.RowWiseMax()),ctr,row,F.Max(),init_fn.Constant((heads,1),Float32(),SEED),True,False,1024,chunk_factor=local_chunks,group_id=group_id,feedback_buffer=True)
    smnext=Broadcast(graph,(sm,0),3,group_id=group_id)
    alpha=u(b((sm,1),(smnext,0),F.Sub()),F.Exp())
    p=u(b(score,(smnext,1),F.Sub()),F.Exp())
    if get_stream(blocks).stream_dtype.shape[0]==1:
        pv_blocks=Streamify(graph,Bufferize(graph,blocks,1,group_id=group_id,passthrough=True),[],1,group_id=group_id)
        pv=b(p,pv_blocks,F.Mul())
    elif v_blocks is not None:
        pv=b(p,v_blocks,F.Matmul(True))
    else:
        pv=b(p,blocks,F.Matmul(False))
    sl=Scan(graph,alpha,ctr,row,F.Mul(),init_fn.Zero((heads,1),Float32()),True,False,1024,in2=u(p,F.RowWiseSum()),fn2=F.Add(),chunk_factor=local_chunks,group_id=group_id,feedback_buffer=True)
    so=Scan(graph,alpha,ctr,out,F.Mul(),init_fn.Zero((heads,width),Float32()),True,False,1024,in2=pv,fn2=F.Add(),chunk_factor=local_chunks,group_id=group_id,feedback_buffer=True)
    finals=[TakeLast(graph,x,keep_last=local_chunks,group_id=group_id) for x in [(smnext,2),(sl,0),(so,0)]]
    if local_chunks==1:result=tuple(Flatten(graph,x,0,1,group_id=rgid) for x in finals)
    else:
        def reduce(x,tp,fn,seed):return Accum(graph,x,tp,fn,seed,1,False,1024,group_id=rgid)
        m=reduce(finals[0],row,accum_fn.Max(),init_fn.Constant((heads,1),Float32(),SEED))
        def hold(x):return Streamify(graph,Bufferize(graph,x,1,group_id=rgid),[],1,group_id=rgid)
        factor=u(b(hold(finals[0]),RepeatStatic(graph,m,local_chunks,group_id=rgid),F.Sub(),rgid),F.Exp(),rgid)
        l=reduce(b(hold(finals[1]),factor,F.Mul(),rgid),row,accum_fn.Add(),init_fn.Zero((heads,1),Float32()))
        o=reduce(b(hold(finals[2]),factor,F.Mul(),rgid),out,accum_fn.Add(),init_fn.Zero((heads,width),Float32()))
        result=(m,l,o)
    # Greedy final-state buffers stay in reduce phase, allowing consumers to drain.
    result=tuple(Streamify(graph,Bufferize(graph,x,1,group_id=rgid),[],1,group_id=rgid) for x in result)
    if owner is not None:
        for node in set(graph)-old:node.on_chiplet(**owner)
    graph.graph.setdefault('bounded_latent_engines',[]).append(dict(heads=heads,width=width,block_tokens=get_stream(blocks).stream_dtype.shape[0],local_chunks=local_chunks,steps=steps,query_elements=heads*width,state_elements=local_chunks*heads*(width+2),final_buffer_elements=local_chunks*heads*(width+2),cache_block_copies=1,requires_plain_matmul_lowering=True))
    return result

def linear_block_mask(graph,*,valid,steps,block_tokens,group_id=0,owner=None):
    """O(1) mask generator; no context-sized score/mask tensor in memory."""
    old=set(graph)
    def u(x,f):return UnaryMap(graph,x,f,False,1024,group_id=group_id)
    def b(x,y,f):return BinaryMap(graph,x,y,f,False,1024,group_id=group_id,st_from_input=0)
    count=MetadataGen(torch.tensor(steps,dtype=torch.uint64),group_id=group_id);graph.add_node(count)
    index=FlatmapCounter(graph,RepeatStatic(graph,count,1,group_id=group_id),group_id=group_id)
    extent=MetadataGen(torch.tensor(valid,dtype=torch.uint64),group_id=group_id);graph.add_node(extent)
    lengths=RepeatRef(graph,RepeatStatic(graph,extent,1,group_id=group_id),index,group_id=group_id)
    remaining=b(lengths,u(index,F.MulImmediate(block_tokens)),F.Sub())
    mask=u(remaining,F.MaskCol(Tile(Float32(),(1,block_tokens))))
    bias=b(u(mask,F.AddImmediate(-1.0)),mask,F.Div())
    if owner is not None:
        for node in set(graph)-old:node.on_chiplet(**owner)
    return bias

def dense_local_blocks(graph,cache,*,block_tokens,local_chunks,group_id=0,owner=None,with_transposed_v=False):
    """External cache representation; optional pre-transposed V stream for block_tokens > 1."""
    n,d=cache.shape;steps=max(local_chunks,ceil(ceil(n/block_tokens)/local_chunks)*local_chunks)
    storage=torch.zeros(1,steps,block_tokens,d,dtype=cache.dtype,device=cache.device)
    storage.reshape(-1,d)[:n]=cache
    node=LinearOffChipLoad(storage,(steps,1),(1,steps),block_tokens,d,1,group_id=group_id);graph.add_node(node)
    if owner is not None:node.on_chiplet(**owner)
    v_node=None
    if with_transposed_v and block_tokens > 1:
        v_storage=storage.transpose(-2,-1).contiguous()
        v_node=LinearOffChipLoad(v_storage,(steps,1),(1,steps),d,block_tokens,1,group_id=group_id);graph.add_node(v_node)
        if owner is not None:v_node.on_chiplet(**owner)
    info=dict(useful_elements=n*d,padding_elements=(steps*block_tokens-n)*d,reader_node=node.instance_id)
    if with_transposed_v:
        return node,v_node,steps,info
    return node,steps,info

def spatial_latent_attention(graph,queries,cache,*,grid_shape=(1,1),local_chunks=1,
        block_tokens=16,current=None,sinks=None,domain=1,group_id=0,selected_state=None,latest_value=None,return_partial=False,head_parallel_degree=1,sequence_parallel_degree=None,additional_segments=None,q_rows=None,return_row_blocks=False):
    """One latent sequence shard per chiplet; normalized output at chiplet0.
    `cache` is external latent-cache storage, not an on-chip temporary.
    Sparse callers must first produce owner-local live-address block readers;
    this dense entrypoint covers ratio128 and ordinary local windows.
    """
    count=grid_shape[0]*grid_shape[1]
    sp=count//head_parallel_degree if sequence_parallel_degree is None else sequence_parallel_degree
    if head_parallel_degree < 1 or sp < 1 or head_parallel_degree*sp != count:
        raise ValueError('HP * SP must equal grid chiplet count')
    if additional_segments:
        return _multi_region_attention(graph,queries,cache,grid_shape=grid_shape,hp=head_parallel_degree,sp=sp,local_chunks=local_chunks,current=current,sinks=sinks,domain=domain,group_id=group_id,selected_state=selected_state,latest_value=latest_value,return_partial=return_partial,additional_segments=additional_segments,q_rows=q_rows,return_row_blocks=return_row_blocks)
    if head_parallel_degree != 1:
        return _head_sequence_attention(graph,queries,cache,grid_shape=grid_shape,
            hp=head_parallel_degree,sp=sp,local_chunks=local_chunks,block_tokens=block_tokens,
            current=current,sinks=sinks,domain=domain,group_id=group_id,
            selected_state=selected_state,latest_value=latest_value,return_partial=return_partial,
            q_rows=q_rows,return_row_blocks=return_row_blocks)
    from spatial_common import SpatialTransport, slice_tile_one
    from step_py.ops import get_stream
    t=SpatialTransport(graph,grid_shape,domain=domain,group_id=group_id)
    h,d=get_stream(queries).stream_dtype.shape
    if t.rank(queries)!=0:queries=t.route(queries,0)
    received=t.broadcast(queries);parts={};traffic=[]
    id_rows=None;latest_rows=None
    if selected_state is not None:
        k=get_stream(selected_state).stream_dtype.shape[1]
        sparse_steps=ceil(k/local_chunks)*local_chunks
        ids=t.own(UnaryMap(graph,selected_state,F.TopKIdsToU64(sparse_steps),False,1024,group_id=group_id),0)
        while len(get_stream(ids).shape)<3:ids=t.own(PromoteOuter(graph,ids,group_id=group_id),0)
        id_rows=t.broadcast(ids)
        if latest_value is not None:latest_rows=t.broadcast(latest_value)
    t_scan = t.with_phase(group_id + 1)
    scan_gid = group_id + 1
    for rank in range(t.count):
        owner=dict(domain=domain,shard=rank,grid_shape=grid_shape)
        if selected_state is None:
            if latest_value is not None:raise ValueError('dense live entry must be merged separately')
            local=cache[rank::t.count]
            blocks,steps,info=dense_local_blocks(graph,local,block_tokens=block_tokens,local_chunks=local_chunks,group_id=scan_gid,owner=owner)
            bias=linear_block_mask(graph,valid=len(local),steps=steps,block_tokens=block_tokens,group_id=scan_gid,owner=owner)
        else:
            from deepseek_v4_pro.owner_reader import OwnerRandomOffChipLoad
            steps=sparse_steps
            def un(x,f):return t_scan.own(UnaryMap(graph,x,f,False,1024,group_id=scan_gid),rank)
            def bi(x,y,f):return t_scan.own(BinaryMap(graph,x,y,f,False,1024,group_id=scan_gid),rank)
            ids=t_scan.own(RetileStreamify(graph,id_rows[rank],split_row=False,group_id=scan_gid),rank)
            valid=un(ids,F.OwnerMask(t.count,rank,len(cache)))
            cached=len(cache)-(latest_value is not None)
            blocks=t_scan.own(OwnerRandomOffChipLoad(graph,cache[:cached][rank::t.count],ids,owner_rank=rank,owner_shards=t.count,global_tiles=cached,group_id=scan_gid),rank)
            reader=blocks
            if latest_value is not None:
                newmask=bi(valid,un(ids,F.OwnerMask(t.count,rank,cached)),F.Sub())
                live=t_scan.own(RepeatStatic(graph,latest_rows[rank],steps,group_id=scan_gid),rank)
                blocks=bi(blocks,bi(live,newmask,F.Mul()),F.Add())
            bias=un(valid,F.Log())
            info=dict(reader_node=reader.instance_id,selected_slots=k,masked_padding_slots=steps-k,actual_traffic_audit=f'RandomOffChipLoad_{reader.instance_id}.json',global_cached_rows=cached,global_logical_rows=len(cache),read_passes=1)

        parts[rank]=build_shared_latent_scan(graph,received[rank],blocks,bias,heads=h,width=d,steps=steps,local_chunks=local_chunks,group_id=scan_gid,owner=owner,reduce_group_id=group_id+2)
        info.update(rank=rank,logical_addresses=list(range(rank,len(cache),t.count)) if selected_state is None else None,read_passes=1)
        traffic.append(info)
    t_merge = t.with_phase(group_id + 3)
    merge_gid = group_id + 3
    def u(x,f,rank):return t_merge.own(UnaryMap(graph,x,f,False,1024,group_id=merge_gid),rank)
    def b(x,y,f,rank):return t_merge.own(BinaryMap(graph,x,y,f,False,1024,group_id=merge_gid,st_from_input=0),rank)
    def merge(a,bb,rank):
        am=t_merge.own(Broadcast(graph,a[0],2,group_id=merge_gid),rank);bm=t_merge.own(Broadcast(graph,bb[0],2,group_id=merge_gid),rank)
        m=b((am,0),(bm,0),F.Max(),rank)
        fa=u(b((am,1),m,F.Sub(),rank),F.Exp(),rank);fb=u(b((bm,1),m,F.Sub(),rank),F.Exp(),rank)
        return m,b(b(a[1],fa,F.Mul(),rank),b(bb[1],fb,F.Mul(),rank),F.Add(),rank),b(b(a[2],fa,F.Mul(),rank),b(bb[2],fb,F.Mul(),rank),F.Add(),rank)
    children,order=t_merge._tree(0);routes=[]
    for rank in reversed(order):
        for child in children[rank]:
            remote=tuple(t_merge.route(x,rank) for x in parts[child]);parts[rank]=merge(parts[rank],remote,rank)
            routes.append(dict(source=child,destination=rank,elements=h*(d+2)))
    total=parts[0]
    t_end = t.with_phase(group_id + 4)
    end_gid = group_id + 4
    def ue(x,f,rank):return t_end.own(UnaryMap(graph,x,f,False,1024,group_id=end_gid),rank)
    def be(x,y,f,rank):return t_end.own(BinaryMap(graph,x,y,f,False,1024,group_id=end_gid,st_from_input=0),rank)
    def merge_end(a,bb,rank):
        am=t_end.own(Broadcast(graph,a[0],2,group_id=end_gid),rank);bm=t_end.own(Broadcast(graph,bb[0],2,group_id=end_gid),rank)
        m=be((am,0),(bm,0),F.Max(),rank)
        fa=ue(be((am,1),m,F.Sub(),rank),F.Exp(),rank);fb=ue(be((bm,1),m,F.Sub(),rank),F.Exp(),rank)
        return m,be(be(a[1],fa,F.Mul(),rank),be(bb[1],fb,F.Mul(),rank),F.Add(),rank),be(be(a[2],fa,F.Mul(),rank),be(bb[2],fb,F.Mul(),rank),F.Add(),rank)
    for current_entry in ([] if current is None else current if isinstance(current,list) else [current]):
        cur=t_end.route(current_entry,0);q0=queries
        score=ue(be(q0,cur,F.Matmul(True),0),F.MulImmediate(d**-.5),0)
        one=t_end.load(torch.ones(h,1),'current.ones',0)
        cur_val=t_end.own(Streamify(graph,t_end.own(Bufferize(graph,cur,1,group_id=end_gid,passthrough=True),0),[],1,group_id=end_gid),0)
        value=be(one,cur_val,F.Mul(),0)
        total=merge_end(total,(score,one,value),0)
    if sinks is not None:
        sk=t_end.load(torch.as_tensor(sinks).reshape(h,1),'attention.sinks',0)
        one=t_end.load(torch.ones(h,1),'sink.ones',0);zero=t_end.load(torch.zeros(h,d),'sink.zeros',0)
        total=merge_end(total,(sk,one,zero),0)
    if not return_partial:
        t_end.own(ConsumerContext(graph,total[0],group_id=end_gid),0)
    output=total if return_partial else be(total[2],total[1],F.Div(),0)
    graph.graph['latent_spatial']=dict(grid_shape=grid_shape,sequence_parallel_degree=t.count,head_parallel_degree=1,local_chunks=local_chunks,block_tokens=block_tokens if selected_state is None else 1,traffic=traffic,routes=routes,output_chiplet=0,temporary_bound_depends_on_context=False)
    graph.graph.setdefault("latent_spatial_calls",[]).append(graph.graph["latent_spatial"])
    return output

def merge_latent_states(graph,a,b,transport,rank=0):
    """Stable merge for independently scanned window/compressed or shard states."""
    gid=transport.group_id
    def binary(x,y,f):return transport.own(BinaryMap(graph,x,y,f,False,1024,group_id=gid),rank)
    def unary(x,f):return transport.own(UnaryMap(graph,x,f,False,1024,group_id=gid),rank)
    am=transport.own(Broadcast(graph,a[0],2,group_id=gid),rank);bm=transport.own(Broadcast(graph,b[0],2,group_id=gid),rank)
    maximum=binary((am,0),(bm,0),F.Max())
    fa=unary(binary((am,1),maximum,F.Sub()),F.Exp());fb=unary(binary((bm,1),maximum,F.Sub()),F.Exp())
    return maximum,*[binary(binary(a[i],fa,F.Mul()),binary(b[i],fb,F.Mul()),F.Add()) for i in [1,2]]


def _head_sequence_attention(graph,queries,cache,*,grid_shape,hp,sp,local_chunks,
        block_tokens,current,sinks,domain,group_id,selected_state,latest_value,return_partial,capture=False,q_rows=None,return_row_blocks=False):
    """HP×SP ownership, one shared latent read at HP=0 per sequence partition.

    Cache blocks and masks forward along HP receivers. Every chiplet computes
    only its contiguous query-head partition. Stable merges stay within its HP
    group; root merely concatenates head rows (never reduces across heads).
    """
    from spatial_common import SpatialTransport, slice_tile_one
    from step_py.ops import StaticReassemble
    from deepseek_v4_pro.owner_reader import OwnerRandomOffChipLoad
    t=SpatialTransport(graph,grid_shape,domain=domain,group_id=group_id)
    if q_rows is not None:
        h=sum(get_stream(qr).stream_dtype.shape[0] for qr in q_rows)
        d=get_stream(q_rows[0]).stream_dtype.shape[1]
    else:
        h,d=get_stream(queries).stream_dtype.shape
    if h%hp:raise ValueError('query head count must divide HP')
    nh=h//hp
    def u(x,f,r):return t.own(UnaryMap(graph,x,f,False,1024,group_id=group_id),r)
    def b(x,y,f,r):return t.own(BinaryMap(graph,x,y,f,False,1024,group_id=group_id,st_from_input=0),r)
    # Chain-forward queries across each HP row (use pre-partitioned q_rows directly when available).
    qs = {}
    if q_rows is not None:
        for p in range(0 if capture else hp):
            row_root = p * sp
            prev = q_rows[p] if t.rank(q_rows[p]) == row_root else t.route(q_rows[p], row_root)
            for seq in range(sp):
                rank = p * sp + seq
                if seq:
                    prev = t.route(prev, rank)
                qs[rank] = prev
    else:
        col_q = queries
        for p in range(0 if capture else hp):
            row_root = p * sp
            if p:
                col_q = t.route(col_q, row_root)
            q = slice_tile_one(graph, t, col_q, split_row=True, chunk=nh, index=p, rank=row_root, group_id=group_id)
            prev = q
            for seq in range(sp):
                rank = p * sp + seq
                if seq:
                    prev = t.route(prev, rank)
                qs[rank] = prev
    id_rows=None
    if selected_state is not None:
        k=get_stream(selected_state).stream_dtype.shape[1]
        steps=ceil(k/local_chunks)*local_chunks
        ids=u(t.route(selected_state,0),F.TopKIdsToU64(steps),0)
        while len(get_stream(ids).shape)<3:ids=t.own(PromoteOuter(graph,ids,group_id=group_id),0)
        id_rows={};prev=ids
        for seq in range(sp):prev=t.route(prev,seq);id_rows[seq]=prev
    parts={};traffic=[];forwarding=[]
    latest_rows = {}
    if latest_value is not None:
        prev_lv = latest_value
        for seq in range(sp):
            if seq:
                prev_lv = t.route(prev_lv, seq)
            latest_rows[seq] = prev_lv
    scan_gid = group_id if capture else group_id + 1
    t_scan = t.with_phase(scan_gid)
    for seq in range(sp):
        owner=dict(domain=domain,shard=seq,grid_shape=grid_shape)
        v_blocks = None
        if selected_state is None:
            if latest_value is not None:raise ValueError('dense fresh entry must be merged separately')
            local=cache[seq::sp]
            if block_tokens > 1 and not capture:
                blocks,v_blocks,steps,info=dense_local_blocks(graph,local,block_tokens=block_tokens,local_chunks=local_chunks,group_id=scan_gid,owner=owner,with_transposed_v=True)
            else:
                blocks,steps,info=dense_local_blocks(graph,local,block_tokens=block_tokens,local_chunks=local_chunks,group_id=scan_gid,owner=owner)
            bias=linear_block_mask(graph,valid=len(local),steps=steps,block_tokens=block_tokens,group_id=group_id,owner=owner)
            info['logical_addresses']=list(range(seq,len(cache),sp))
        else:
            ids=t_scan.own(RetileStreamify(graph,id_rows[seq],split_row=False,group_id=scan_gid),seq)
            valid=t_scan.own(UnaryMap(graph,ids,F.OwnerMask(sp,seq,len(cache)),False,1024,group_id=scan_gid),seq)
            cached=len(cache)-(latest_value is not None)
            reader=t_scan.own(OwnerRandomOffChipLoad(graph,cache[:cached][seq::sp],ids,owner_rank=seq,owner_shards=sp,global_tiles=cached,group_id=scan_gid),seq)
            blocks=reader
            if latest_value is not None:
                newmask=t_scan.own(BinaryMap(graph,valid,t_scan.own(UnaryMap(graph,ids,F.OwnerMask(sp,seq,cached),False,1024,group_id=scan_gid),seq),F.Sub(),False,1024,group_id=scan_gid,st_from_input=0),seq)
                live=t_scan.own(RepeatStatic(graph,latest_rows[seq],steps,group_id=scan_gid),seq)
                blocks=t_scan.own(BinaryMap(graph,blocks,t_scan.own(BinaryMap(graph,live,newmask,F.Mul(),False,1024,group_id=scan_gid,st_from_input=0),seq),F.Add(),False,1024,group_id=scan_gid,st_from_input=0),seq)
            bias=t_scan.own(UnaryMap(graph,valid,F.Log(),False,1024,group_id=scan_gid),seq)
            info=dict(reader_node=reader.instance_id,selected_slots=k,masked_padding_slots=steps-k,actual_traffic_audit=f'RandomOffChipLoad_{reader.instance_id}.json',global_cached_rows=cached,global_logical_rows=len(cache),logical_addresses=None)
        info.update(rank=seq,read_passes=1);traffic.append(info)
        for p in range(hp):
            rank=p*sp+seq
            if p:
                t_fwd = t.with_phase(group_id + 1)
                blocks=t_fwd.route(blocks,rank);bias=t_fwd.route(bias,rank)
                if v_blocks is not None:
                    v_blocks=t_fwd.route(v_blocks,rank)
                forwarding.append(dict(source=(p-1)*sp+seq,destination=rank,kind='shared_latent_block_and_mask'))
            parts[rank]=(blocks,bias,steps) if capture else build_shared_latent_scan(graph,qs[rank],blocks,bias,heads=nh,width=d,steps=steps,local_chunks=local_chunks,group_id=scan_gid,owner=dict(domain=domain,shard=rank,grid_shape=grid_shape),reduce_group_id=scan_gid+1,v_blocks=v_blocks)
    if capture:return parts,traffic,forwarding
    return _finish_head_sequence(graph,t.with_phase(group_id+3),parts,qs,h,d,hp,sp,current,sinks,return_partial,traffic,forwarding,local_chunks,block_tokens if selected_state is None else 1,return_row_blocks=return_row_blocks)


def _finish_head_sequence(graph,t,parts,qs,h,d,hp,sp,current,sinks,return_partial,traffic,forwarding,local_chunks,block_tokens,return_row_blocks=False):
    from step_py.ops import StaticReassemble
    group_id=t.group_id;grid_shape=t.grid_shape;nh=h//hp
    def u(x,f,r):return t.own(UnaryMap(graph,x,f,False,1024,group_id=group_id),r)
    def b(x,y,f,r):return t.own(BinaryMap(graph,x,y,f,False,1024,group_id=group_id,st_from_input=0),r)
    t_cs = t.with_phase(group_id + 1)
    cs_gid = t_cs.group_id
    def u_cs(x,f,r):return t_cs.own(UnaryMap(graph,x,f,False,1024,group_id=cs_gid),r)
    def b_cs(x,y,f,r):return t_cs.own(BinaryMap(graph,x,y,f,False,1024,group_id=cs_gid,st_from_input=0),r)
    totals=[];routes=[]
    # Chain-forward each current entry down column 0 once (1 edge/S link) instead of hp-1 routes from 0.
    cur_list = [] if current is None else current if isinstance(current, list) else [current]
    cur_chains = []
    for now in cur_list:
        chain = {}
        cur_p = now
        for p in range(hp):
            root = p * sp
            if p:
                cur_p = t_cs.route(cur_p, root)
            chain[p] = cur_p
        cur_chains.append(chain)
    for p in range(hp):
        root=p*sp
        # Binary tree reduction across sp shards (log2(sp) stages instead of sp-1 serial hops).
        active = {seq: parts[root + seq] for seq in range(sp)}
        while len(active) > 1:
            next_active = {}
            seqs = sorted(active.keys())
            i = 0
            while i < len(seqs):
                s0 = seqs[i]
                if i + 1 < len(seqs):
                    s1 = seqs[i + 1]
                    dst = root + s0
                    src = root + s1
                    remote = tuple(t.route(x, dst) for x in active[s1])
                    next_active[s0] = merge_latent_states(graph, active[s0], remote, t, dst)
                    routes.append(dict(source=src, destination=dst, elements=nh * (d + 2), head_partition=p))
                    i += 2
                else:
                    next_active[s0] = active[s0]
                    i += 1
            active = next_active
        total = active[0]
        for chain in cur_chains:
            cur=chain[p]
            score=u_cs(b_cs(qs[root],cur,F.Matmul(True),root),F.MulImmediate(d**-.5),root)
            one=t_cs.load(torch.ones(nh,1),'current.ones',root)
            cur_val=t_cs.own(Streamify(graph,t_cs.own(Bufferize(graph,cur,1,group_id=cs_gid,passthrough=True),root),[],1,group_id=cs_gid),root)
            total=merge_latent_states(graph,total,(score,one,b_cs(one,cur_val,F.Mul(),root)),t_cs,root)
        if sinks is not None:
            sk=t_cs.load(torch.as_tensor(sinks).reshape(h,1)[p*nh:(p+1)*nh],'attention.sinks',root)
            total=merge_latent_states(graph,total,(sk,t_cs.load(torch.ones(nh,1),'sink.ones',root),t_cs.load(torch.zeros(nh,d),'sink.zeros',root)),t_cs,root)
        totals.append(total)
    t_g = t.with_phase(group_id + 2)
    g_gid = t_g.group_id
    def gather(rows,width):
        # Chain-gather up column 0 (1 edge/hop per N link) instead of routing all rows directly to root 0.
        tail = rows[-1]
        for p in range(hp - 2, -1, -1):
            rank = p * sp
            tail = t_g.own(StaticReassemble(graph, [rows[p], t_g.route(tail, rank)], 1, switch_cycles=[1, hp - p - 1], group_id=g_gid), rank)
        tail=t_g.own(PromoteOuter(graph,tail,group_id=g_gid),0)
        tail=t_g.own(Flatten(graph,tail,0,1,group_id=g_gid),0)
        tail=t_g.own(PromoteOuter(graph,tail,group_id=g_gid),0)
        return t_g.own(Accum(graph,tail,Tile(Float32(),(h,width)),accum_fn.RetileRow(),init_fn.Empty((0,width),Float32()),1,False,1024,group_id=g_gid),0)
    if not return_partial:
        for p,partial in enumerate(totals):
            t_cs.own(ConsumerContext(graph,partial[0],group_id=cs_gid),p*sp)
    if return_row_blocks and not return_partial:
        # Keep per-HP-row (nh, d) outputs directly on each row_root = p*sp (no gather to chiplet 0).
        output = [t_g.own(BinaryMap(graph, totals[p][2], totals[p][1], F.Div(), False, 1024, group_id=g_gid, st_from_input=0), p * sp) for p in range(hp)]
        graph.graph['latent_spatial']=dict(grid_shape=grid_shape,sequence_parallel_degree=sp,head_parallel_degree=hp,local_chunks=local_chunks,block_tokens=block_tokens,traffic=traffic,routes=routes,latent_forwarding=forwarding,output_chiplet=0,temporary_bound_depends_on_context=False)
        graph.graph.setdefault('latent_spatial_calls',[]).append(graph.graph['latent_spatial'])
        return output
    total=tuple(gather([x[i] for x in totals],1 if i<2 else d) if (return_partial or i>0) else None for i in range(3))
    output=total if return_partial else t_g.own(BinaryMap(graph,total[2],total[1],F.Div(),False,1024,group_id=g_gid,st_from_input=0),0)
    graph.graph['latent_spatial']=dict(grid_shape=grid_shape,sequence_parallel_degree=sp,head_parallel_degree=hp,local_chunks=local_chunks,block_tokens=block_tokens,traffic=traffic,routes=routes,latent_forwarding=forwarding,output_chiplet=0,temporary_bound_depends_on_context=False)
    graph.graph.setdefault('latent_spatial_calls',[]).append(graph.graph['latent_spatial'])
    return output


def _multi_region_attention(graph,queries,cache,*,grid_shape,hp,sp,local_chunks,current,sinks,domain,group_id,selected_state,latest_value,return_partial,additional_segments,q_rows=None,return_row_blocks=False):
    """Concatenate bounded B=1 region streams before ONE online recurrence.

    StaticReassemble sequences regions; Flatten removes region boundaries while
    retaining final stream termination. No region is buffered in its entirety.
    """
    from spatial_common import SpatialTransport, slice_tile_one
    from step_py.ops import StaticReassemble
    t=SpatialTransport(graph,grid_shape,domain=domain,group_id=group_id)
    if q_rows is not None:
        h=sum(get_stream(qr).stream_dtype.shape[0] for qr in q_rows)
        d=get_stream(q_rows[0]).stream_dtype.shape[1]
    else:
        h,d=get_stream(queries).stream_dtype.shape
    if h%hp:raise ValueError('head count must divide HP')
    qs = {}
    if q_rows is not None:
        for p in range(hp):
            row_root = p * sp
            q = q_rows[p] if t.rank(q_rows[p]) == row_root else t.route(q_rows[p], row_root)
            for seq in range(sp):
                rank = p * sp + seq
                if seq:
                    q = t.route(q, rank)
                qs[rank] = q
    else:
        col_q = t.route(queries, 0)
        for p in range(hp):
            row_root = p * sp
            if p:
                col_q = t.route(col_q, row_root)
            q = slice_tile_one(graph, t, col_q, split_row=True, chunk=h // hp, index=p, rank=row_root, group_id=group_id)
            for seq in range(sp):
                rank = p * sp + seq
                if seq:
                    q = t.route(q, rank)
                qs[rank] = q
    segments=[dict(cache=cache,selected_state=selected_state,latest_value=latest_value)]+additional_segments
    allparts=[];traffic=[];forwarding=[];currents=[] if current is None else current if isinstance(current,list) else [current]
    base_reg = 80
    for region,seg in enumerate(segments):
        if seg.get('current') is not None:currents.append(seg['current'])
        parts,tr,fw=_head_sequence_attention(graph,queries,seg['cache'],grid_shape=grid_shape,hp=hp,sp=sp,local_chunks=local_chunks,block_tokens=1,current=None,sinks=None,domain=domain,group_id=base_reg+2*region,selected_state=seg.get('selected_state'),latest_value=seg.get('latest_value'),return_partial=True,capture=True,q_rows=q_rows)
        for item in tr:item['region']=region
        allparts.append(parts);traffic+=tr;forwarding+=fw
    scan_gid = base_reg + 2 * len(segments)
    t_scan = t.with_phase(scan_gid)
    def concat(streams,rank):
        from step_py.ops import Reshape
        streams=[t_scan.own(Flatten(graph,x,0,2,group_id=scan_gid),rank) for x in streams]
        # Counter-generated masks have dynamic metadata but exact scheduled extent.
        for x,part in zip(streams,allparts):x._stream.shape=(part[rank][2],)
        streams=[t_scan.own(Reshape(graph,x,part[rank][2],0,False,group_id=scan_gid),rank) for x,part in zip(streams,allparts)]
        x=t_scan.own(StaticReassemble(graph,streams,1,switch_cycles=[1]*len(streams),group_id=scan_gid),rank)
        x=t_scan.own(Flatten(graph,x,0,1,group_id=scan_gid),rank)
        x._stream.shape=(sum(part[rank][2] for part in allparts),)
        x=t_scan.own(Reshape(graph,x,sum(part[rank][2] for part in allparts),0,False,add_outer_dim=True,group_id=scan_gid),rank)
        return x
    parts={}
    for rank in range(t.count):
        blocks=concat([part[rank][0] for part in allparts],rank)
        bias=concat([part[rank][1] for part in allparts],rank)
        steps=sum(part[rank][2] for part in allparts)
        parts[rank]=build_shared_latent_scan(graph,qs[rank],blocks,bias,heads=h//hp,width=d,steps=steps,local_chunks=local_chunks,group_id=scan_gid,owner=dict(domain=domain,shard=rank,grid_shape=grid_shape),reduce_group_id=scan_gid+1)
    out=_finish_head_sequence(graph,t.with_phase(scan_gid+2),parts,qs,h,d,hp,sp,currents,sinks,return_partial,traffic,forwarding,local_chunks,1,return_row_blocks=return_row_blocks)
    graph.graph['latent_spatial']['regions_per_engine']=len(segments)
    return out


def dim_sharded_latent_attention(graph,queries,cache,*,grid_shape=(8,8),local_chunks=8,
        block_tokens=16,current=None,sinks=None,domain=1,group_id=0,
        head_parallel_degree=4,sequence_parallel_degree=16,additional_segments=None,
        q_rows=None,q_shards_override=None,return_row_blocks=True):
    """Dimension-sharded MLA (HP x DP where DP shards head_dim d=512 -> d/DP=32 per chiplet).

    Every chiplet in an HP row loads ALL window + sparse tokens for its d/DP slice (2 tiles/token):
    - Zero load imbalance for ANY sparse TopK index distribution (no OwnerMask / OwnerRandomOffChipLoad).
    - Window runs at block_tokens=16 (128 steps) and Sparse runs at block_tokens=1 (512 steps) separately,
      then merges (m, l, O) once — 4x fewer steps than concatenating at block_tokens=1.
    - Returns hp row blocks (nh, d) on row_root = p * dp (drop-in for return_row_blocks=True).
    """
    from spatial_common import SpatialTransport, slice_tile_one, split_tile_all
    from step_py.ops import StaticReassemble, RandomOffChipLoad
    hp = head_parallel_degree
    dp = sequence_parallel_degree
    t = SpatialTransport(graph, grid_shape, domain=domain, group_id=group_id)
    if hp * dp != t.count:
        raise ValueError('HP * DP must equal grid chiplet count')
    if q_shards_override is not None:
        nh, d_part = get_stream(q_shards_override[0]).stream_dtype.shape
        h, d = nh * hp, d_part * dp
    elif q_rows is not None:
        h = sum(get_stream(qr).stream_dtype.shape[0] for qr in q_rows)
        d = get_stream(q_rows[0]).stream_dtype.shape[1]
    else:
        h, d = get_stream(queries).stream_dtype.shape
    if h % hp or d % dp:
        raise ValueError('heads must divide HP and head_dim must divide DP')
    nh = h // hp
    d_part = d // dp

    # 1. Shard Q (nh, d) -> q_shards[rk] of shape (nh, d_part) across each HP row.
    if q_shards_override is not None:
        q_shards = dict(q_shards_override)
    else:
        q_shards = {}
        for p in range(hp):
            row_root = p * dp
            if q_rows is not None:
                cur_q = q_rows[p] if t.rank(q_rows[p]) == row_root else t.route(q_rows[p], row_root)
            else:
                q_src = t.route(queries, row_root) if row_root else queries
                cur_q = slice_tile_one(graph, t, q_src, split_row=True, chunk=nh, index=p, rank=row_root, group_id=group_id)
            for s in range(dp):
                rk = row_root + s
                if s:
                    cur_q = t.route(cur_q, rk)
                q_shards[rk] = slice_tile_one(graph, t, cur_q, split_row=False, chunk=d_part, index=s, rank=rk, group_id=group_id)

    def _run_dim_scan(k_src, v_src, bias_hp0, steps, bt, scan_gid, src_row=0):
        """Run one dimension-sharded scan segment (window or sparse) across all hp x dp chiplets."""
        rgid = scan_gid + 1
        t_s = t.with_phase(scan_gid)
        t_r = t.with_phase(rgid)
        def us(x, f, r): return t_s.own(UnaryMap(graph, x, f, False, 1024, group_id=scan_gid), r)
        def bs(x, y, f, r, st0=0): return t_s.own(BinaryMap(graph, x, y, f, False, 1024, group_id=scan_gid, st_from_input=st0), r)
        def ur(x, f, r): return t_r.own(UnaryMap(graph, x, f, False, 1024, group_id=rgid), r)
        def br(x, y, f, r): return t_r.own(BinaryMap(graph, x, y, f, False, 1024, group_id=rgid, st_from_input=0), r)
        def hold_r(x, r): return t_r.own(Streamify(graph, t_r.own(Bufferize(graph, x, 1, group_id=rgid), r), [], 1, group_id=rgid), r)

        # Forward k_src[s] (and v_src[s] if bt > 1) along column s from src_row UP and DOWN across all hp rows.
        k_grid = {}
        v_grid = {}
        for s in range(dp):
            base_rk = src_row * dp + s
            k_grid[base_rk] = k_src[s]
            if v_src is not None:
                v_grid[base_rk] = v_src[s]
            ck, cv = k_src[s], (v_src[s] if v_src is not None else None)
            for p in range(src_row + 1, hp):
                rk = p * dp + s
                ck = t_s.route(ck, rk)
                k_grid[rk] = ck
                if cv is not None:
                    cv = t_s.route(cv, rk)
                    v_grid[rk] = cv
            ck, cv = k_src[s], (v_src[s] if v_src is not None else None)
            for p in range(src_row - 1, -1, -1):
                rk = p * dp + s
                ck = t_s.route(ck, rk)
                k_grid[rk] = ck
                if cv is not None:
                    cv = t_s.route(cv, rk)
                    v_grid[rk] = cv

        # Forward bias down col 0 to each row_root = p * dp (if provided).
        bias_roots = {}
        if bias_hp0 is not None:
            cb = bias_hp0
            for p in range(hp):
                rr = p * dp
                if p:
                    cb = t_s.route(cb, rr)
                bias_roots[p] = cb

        row_m, row_l, shard_o = {}, {}, {}
        row_t = Tile(Float32(), (nh, 1))
        out_t = Tile(Float32(), (nh, d_part))
        for p in range(hp):
            rr = p * dp
            # Partial QK^T on each chiplet rk = rr + s -> (nh, bt)
            partials = {}
            for s in range(dp):
                rk = rr + s
                q_rep = t_s.own(RepeatStatic(graph, q_shards[rk], steps, group_id=scan_gid), rk)
                partials[s] = bs(q_rep, k_grid[rk], F.Matmul(True), rk)
            # Binary-tree sum of partials along row p back to row_root rr
            active = dict(partials)
            while len(active) > 1:
                nxt = {}
                keys = sorted(active.keys())
                i = 0
                while i < len(keys):
                    s0 = keys[i]
                    if i + 1 < len(keys):
                        s1 = keys[i + 1]
                        dst = rr + s0
                        nxt[s0] = bs(active[s0], t_s.route(active[s1], dst), F.Add(), dst)
                        i += 2
                    else:
                        nxt[s0] = active[s0]
                        i += 1
                active = nxt
            score = us(active[0], F.MulImmediate(d ** -0.5), rr)
            if p in bias_roots:
                score = bs(bias_roots[p], score, F.Add(), rr, st0=1)

            # Softmax scan (m, l, alpha, p_w) ONCE on row_root rr
            ctr_rr = t_s.own(MetadataGen(torch.tensor(steps // local_chunks, dtype=torch.uint64), group_id=scan_gid), rr)
            graph.add_node(ctr_rr)
            ctr_rr = t_s.own(RepeatStatic(graph, ctr_rr, 1, group_id=scan_gid), rr)
            sm = t_s.own(Scan(graph, us(score, F.RowWiseMax(), rr), ctr_rr, row_t, F.Max(), init_fn.Constant((nh, 1), Float32(), SEED), True, False, 1024, chunk_factor=local_chunks, group_id=scan_gid, feedback_buffer=True), rr)
            smnext = t_s.own(Broadcast(graph, (sm, 0), 3, group_id=scan_gid), rr)
            alpha_rr = us(bs((sm, 1), (smnext, 0), F.Sub(), rr), F.Exp(), rr)
            pw_rr = us(bs(score, (smnext, 1), F.Sub(), rr), F.Exp(), rr)
            sl = t_s.own(Scan(graph, alpha_rr, ctr_rr, row_t, F.Mul(), init_fn.Zero((nh, 1), Float32()), True, False, 1024, in2=us(pw_rr, F.RowWiseSum(), rr), fn2=F.Add(), chunk_factor=local_chunks, group_id=scan_gid, feedback_buffer=True), rr)
            fin_m = t_s.own(TakeLast(graph, (smnext, 2), keep_last=local_chunks, group_id=scan_gid), rr)
            fin_l = t_s.own(TakeLast(graph, (sl, 0), keep_last=local_chunks, group_id=scan_gid), rr)

            # Reduce local_chunks on row_root rr in rgid
            m_red = t_r.own(Accum(graph, fin_m, row_t, accum_fn.Max(), init_fn.Constant((nh, 1), Float32(), SEED), 1, False, 1024, group_id=rgid), rr)
            factor_rr = ur(br(hold_r(fin_m, rr), t_r.own(RepeatStatic(graph, m_red, local_chunks, group_id=rgid), rr), F.Sub(), rr), F.Exp(), rr)
            l_red = t_r.own(Accum(graph, br(hold_r(fin_l, rr), factor_rr, F.Mul(), rr), row_t, accum_fn.Add(), init_fn.Zero((nh, 1), Float32()), 1, False, 1024, group_id=rgid), rr)
            row_m[p] = hold_r(m_red, rr)
            row_l[p] = hold_r(l_red, rr)

            # Chain-broadcast alpha_rr, pw_rr (in scan_gid) and factor_rr (in rgid) along s=0..dp-1
            cur_a, cur_p, cur_f = alpha_rr, pw_rr, factor_rr
            for s in range(dp):
                rk = rr + s
                if s:
                    cur_a = t_s.route(cur_a, rk)
                    cur_p = t_s.route(cur_p, rk)
                    cur_f = t_r.route(cur_f, rk)
                if bt == 1:
                    pv_v = t_s.own(Streamify(graph, t_s.own(Bufferize(graph, k_grid[rk], 1, group_id=scan_gid, passthrough=True), rk), [], 1, group_id=scan_gid), rk)
                    pv = bs(cur_p, pv_v, F.Mul(), rk)
                else:
                    pv = bs(cur_p, v_grid[rk], F.Matmul(True), rk)
                ctr_rk = t_s.own(MetadataGen(torch.tensor(steps // local_chunks, dtype=torch.uint64), group_id=scan_gid), rk)
                graph.add_node(ctr_rk)
                ctr_rk = t_s.own(RepeatStatic(graph, ctr_rk, 1, group_id=scan_gid), rk)
                so = t_s.own(Scan(graph, cur_a, ctr_rk, out_t, F.Mul(), init_fn.Zero((nh, d_part), Float32()), True, False, 1024, in2=pv, fn2=F.Add(), chunk_factor=local_chunks, group_id=scan_gid, feedback_buffer=True), rk)
                fin_o = t_s.own(TakeLast(graph, (so, 0), keep_last=local_chunks, group_id=scan_gid), rk)
                o_red = t_r.own(Accum(graph, br(hold_r(fin_o, rk), cur_f, F.Mul(), rk), out_t, accum_fn.Add(), init_fn.Zero((nh, d_part), Float32()), 1, False, 1024, group_id=rgid), rk)
                shard_o[rk] = hold_r(o_red, rk)
        return row_m, row_l, shard_o

    def _merge_dim_states(st_a, st_b, merge_gid):
        """Merge two dimension-sharded (row_m, row_l, shard_o) states."""
        tm = t.with_phase(merge_gid)
        def um(x, f, r): return tm.own(UnaryMap(graph, x, f, False, 1024, group_id=merge_gid), r)
        def bm(x, y, f, r): return tm.own(BinaryMap(graph, x, y, f, False, 1024, group_id=merge_gid, st_from_input=0), r)
        ma, la, oa = st_a
        mb, lb, ob = st_b
        nm, nl, no = {}, {}, {}
        for p in range(hp):
            rr = p * dp
            am = tm.own(Broadcast(graph, ma[p], 2, group_id=merge_gid), rr)
            bmb = tm.own(Broadcast(graph, mb[p], 2, group_id=merge_gid), rr)
            m = bm((am, 0), (bmb, 0), F.Max(), rr)
            fa = um(bm((am, 1), m, F.Sub(), rr), F.Exp(), rr)
            fb = um(bm((bmb, 1), m, F.Sub(), rr), F.Exp(), rr)
            nm[p] = m
            nl[p] = bm(bm(la[p], fa, F.Mul(), rr), bm(lb[p], fb, F.Mul(), rr), F.Add(), rr)
            cfa, cfb = fa, fb
            for s in range(dp):
                rk = rr + s
                if s:
                    cfa = tm.route(cfa, rk)
                    cfb = tm.route(cfb, rk)
                no[rk] = bm(bm(oa[rk], cfa, F.Mul(), rk), bm(ob[rk], cfb, F.Mul(), rk), F.Add(), rk)
        return nm, nl, no

    # 2. Segment 0: Dense Window Cache at block_tokens=16 (128 steps!)
    win_gid = group_id + 1
    win_k, win_v = {}, {}
    win_steps = None
    for s in range(dp):
        owner = dict(domain=domain, shard=s, grid_shape=grid_shape)
        c_slice = cache[:, s * d_part:(s + 1) * d_part].contiguous()
        if block_tokens > 1:
            kn, vn, win_steps, _ = dense_local_blocks(graph, c_slice, block_tokens=block_tokens, local_chunks=local_chunks, group_id=win_gid, owner=owner, with_transposed_v=True)
            win_k[s], win_v[s] = kn, vn
        else:
            kn, win_steps, _ = dense_local_blocks(graph, c_slice, block_tokens=1, local_chunks=local_chunks, group_id=win_gid, owner=owner)
            win_k[s] = kn
    win_bias = linear_block_mask(graph, valid=len(cache), steps=win_steps, block_tokens=block_tokens, group_id=win_gid, owner=dict(domain=domain, shard=0, grid_shape=grid_shape))
    state = _run_dim_scan(win_k, win_v if block_tokens > 1 else None, win_bias, win_steps, block_tokens, win_gid)
    next_gid = win_gid + 2

    # 3. Additional Sparse Segments (block_tokens=1, plain RandomOffChipLoad — ZERO OwnerMask, ZERO skew!)
    currents = [] if current is None else current if isinstance(current, list) else [current]
    for seg in (additional_segments or []):
        if seg.get('current') is not None:
            currents.append(seg['current'])
        if seg.get('latest_value') is not None:
            currents.append(seg['latest_value'])
        sp_gid = next_gid
        sp_read_gid = min(sp_gid, 10)
        t_spr = t.with_phase(sp_read_gid)
        sel_state = seg['selected_state']
        k_sel = get_stream(sel_state).stream_dtype.shape[1]
        sp_steps = ceil(k_sel / local_chunks) * local_chunks
        ids_root = t_spr.own(UnaryMap(graph, t_spr.route(sel_state, 0), F.TopKIdsToU64(sp_steps), False, 1024, group_id=sp_read_gid), 0)
        while len(get_stream(ids_root).shape) < 3:
            ids_root = t_spr.own(PromoteOuter(graph, ids_root, group_id=sp_read_gid), 0)
        sp_cache = seg['cache']
        if hp > 1 and sp_steps % (hp * local_chunks) == 0 and (sp_steps // hp) % 16 == 0:
            # 4-way parallel Sparse KV across ALL 64 chiplets (100% MBU, 4x shorter scan!):
            # Row q reads tokens [q*q_steps .. (q+1)*q_steps) and runs a q_steps scan in parallel.
            q_steps = sp_steps // hp
            ids_chunks = split_tile_all(graph, t_spr, ids_root, split_row=False, chunk=q_steps, rank=0, group_id=sp_read_gid)
            q_states = []
            for q_idx in range(hp):
                ic = ids_chunks[q_idx]
                while len(get_stream(ic).shape) < 3:
                    ic = t_spr.own(PromoteOuter(graph, ic, group_id=sp_read_gid), 0)
                sp_k_q = {}
                cur_ids = t_spr.route(ic, q_idx * dp) if q_idx else ic
                for s in range(dp):
                    rk = q_idx * dp + s
                    if s:
                        cur_ids = t_spr.route(cur_ids, rk)
                    ids_s = t_spr.own(RetileStreamify(graph, cur_ids, split_row=False, group_id=sp_read_gid), rk)
                    c_shard = sp_cache[:, s * d_part:(s + 1) * d_part].contiguous()
                    sp_k_q[s] = t_spr.own(RandomOffChipLoad(graph, c_shard, ids_s, 1, d_part, 0, 1, group_id=sp_read_gid), rk)
                q_states.append(_run_dim_scan(sp_k_q, None, None, q_steps, 1, sp_gid, src_row=q_idx))
            next_gid = sp_gid + 2
            cur_st = q_states
            while len(cur_st) > 1:
                nxt_st = []
                for idx_m in range(0, len(cur_st), 2):
                    if idx_m + 1 < len(cur_st):
                        nxt_st.append(_merge_dim_states(cur_st[idx_m], cur_st[idx_m + 1], next_gid))
                    else:
                        nxt_st.append(cur_st[idx_m])
                cur_st = nxt_st
                next_gid += 1
            sp_state = cur_st[0]
            state = _merge_dim_states(state, sp_state, next_gid)
            next_gid += 1
        else:
            sp_src_row = hp - 1
            sp_k = {}
            cur_ids = t_spr.route(ids_root, sp_src_row * dp) if sp_src_row else ids_root
            for s in range(dp):
                rk = sp_src_row * dp + s
                if s:
                    cur_ids = t_spr.route(cur_ids, rk)
                ids_s = t_spr.own(RetileStreamify(graph, cur_ids, split_row=False, group_id=sp_read_gid), rk)
                c_shard = sp_cache[:, s * d_part:(s + 1) * d_part].contiguous()
                sp_k[s] = t_spr.own(RandomOffChipLoad(graph, c_shard, ids_s, 1, d_part, 0, 1, group_id=sp_read_gid), rk)
            sp_state = _run_dim_scan(sp_k, None, None, sp_steps, 1, sp_gid, src_row=sp_src_row)
            next_gid = sp_gid + 2
            state = _merge_dim_states(state, sp_state, next_gid)
            next_gid += 1

    # 4. Merge current / latest_value entries + sinks
    cs_gid = next_gid
    t_cs = t.with_phase(cs_gid)
    def ucs(x, f, r): return t_cs.own(UnaryMap(graph, x, f, False, 1024, group_id=cs_gid), r)
    def bcs(x, y, f, r): return t_cs.own(BinaryMap(graph, x, y, f, False, 1024, group_id=cs_gid, st_from_input=0), r)
    for now in currents:
        cur_m, cur_l, cur_o = {}, {}, {}
        cur_p = now
        for p in range(hp):
            rr = p * dp
            if p:
                cur_p = t_cs.route(cur_p, rr)
            cs_s = cur_p
            partials = {}
            val_shards = {}
            for s in range(dp):
                rk = rr + s
                if s:
                    cs_s = t_cs.route(cs_s, rk)
                c_sh = slice_tile_one(graph, t_cs, cs_s, split_row=False, chunk=d_part, index=s, rank=rk, group_id=cs_gid)
                partials[s] = bcs(q_shards[rk], c_sh, F.Matmul(True), rk)
                val_shards[rk] = c_sh
            # Reduce partials to rr
            active = dict(partials)
            while len(active) > 1:
                nxt = {}; keys = sorted(active.keys()); i = 0
                while i < len(keys):
                    s0 = keys[i]
                    if i + 1 < len(keys):
                        s1 = keys[i + 1]; dst = rr + s0
                        nxt[s0] = bcs(active[s0], t_cs.route(active[s1], dst), F.Add(), dst); i += 2
                    else:
                        nxt[s0] = active[s0]; i += 1
                active = nxt
            cur_m[p] = ucs(active[0], F.MulImmediate(d ** -0.5), rr)
            cur_l[p] = t_cs.load(torch.ones(nh, 1), 'current.ones', rr)
            for s in range(dp):
                rk = rr + s
                one_s = t_cs.load(torch.ones(nh, 1), f'current.ones.{p}.{s}', rk)
                cv = t_cs.own(Streamify(graph, t_cs.own(Bufferize(graph, val_shards[rk], 1, group_id=cs_gid, passthrough=True), rk), [], 1, group_id=cs_gid), rk)
                cur_o[rk] = bcs(one_s, cv, F.Mul(), rk)
        state = _merge_dim_states(state, (cur_m, cur_l, cur_o), cs_gid)

    if sinks is not None:
        sk_t = torch.as_tensor(sinks).reshape(h, 1)
        sk_m, sk_l, sk_o = {}, {}, {}
        for p in range(hp):
            rr = p * dp
            sk_m[p] = t_cs.load(sk_t[p * nh:(p + 1) * nh].contiguous(), 'attention.sinks', rr)
            sk_l[p] = t_cs.load(torch.ones(nh, 1), 'sink.ones', rr)
            for s in range(dp):
                rk = rr + s
                sk_o[rk] = t_cs.load(torch.zeros(nh, d_part), f'sink.zeros.{p}.{s}', rk)
        state = _merge_dim_states(state, (sk_m, sk_l, sk_o), cs_gid)

    # 5. Final Div on each chiplet + RetileCol (16 x (nh, d_part) -> (nh, d)) on each row_root
    fin_gid = cs_gid + 1
    t_f = t.with_phase(fin_gid)
    row_outputs = []
    fm, fl, fo = state
    for p in range(hp):
        rr = p * dp
        t_f.own(ConsumerContext(graph, fm[p], group_id=fin_gid), rr)
        cl = fl[p]
        div_parts = []
        for s in range(dp):
            rk = rr + s
            if s:
                cl = t_f.route(cl, rk)
            div_parts.append(t_f.own(BinaryMap(graph, fo[rk], cl, F.Div(), False, 1024, group_id=fin_gid, st_from_input=0), rk))
        # Chain-gather dp column chunks back to rr and RetileCol into (nh, d)
        tail = div_parts[-1]
        for s in range(dp - 2, -1, -1):
            rk = rr + s
            tail = t_f.own(StaticReassemble(graph, [div_parts[s], t_f.route(tail, rk)], 1, switch_cycles=[1, dp - 1 - s], group_id=fin_gid), rk)
        tail = t_f.own(PromoteOuter(graph, tail, group_id=fin_gid), rr)
        tail = t_f.own(Flatten(graph, tail, 0, 1, group_id=fin_gid), rr)
        tail = t_f.own(PromoteOuter(graph, tail, group_id=fin_gid), rr)
        row_outputs.append(t_f.own(Accum(graph, tail, Tile(Float32(), (nh, d)), accum_fn.RetileCol(), init_fn.Empty((nh, 0), Float32()), 1, False, 1024, group_id=fin_gid), rr))

    graph.graph['latent_spatial'] = dict(grid_shape=grid_shape, sequence_parallel_degree=1, dim_parallel_degree=dp, head_parallel_degree=hp, local_chunks=local_chunks, block_tokens=block_tokens, output_chiplet=0, temporary_bound_depends_on_context=False)
    graph.graph.setdefault('latent_spatial_calls', []).append(graph.graph['latent_spatial'])
    return row_outputs
