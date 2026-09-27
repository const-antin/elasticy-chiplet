"""Mamba-specific spatial maps without duplicating surrounding projections."""
from math import prod, sqrt
from step_py.ops import RetileStreamify, Flatten as StepFlatten, Parallelize, Reshape, StaticReassemble, Accum, get_stream
from step_py.datatype import Tile, Float32
from step_py.functions import accum_fn, init_fn

def Flatten(graph, value, start, end, **kwargs):
    # A flat token stream already has its single loop axis.
    if end - start <= 1:
        return value
    return StepFlatten(graph, value, start, end, **kwargs)

def row_map(s, fn, x, degree):
    if degree == 8:
        return row_map_eight(s, fn, x)
    if degree == 1:
        return s.u(fn, x)
    original = get_stream(x)
    rows, cols = original.stream_dtype.shape
    if degree < 1 or rows % (16*degree):
        raise ValueError('Map lanes need an integral number of sixteen-row tiles')
    chunks = RetileStreamify(s.g, x, split_row=True, chunk=rows//degree, group_id=s.phase)
    flat = Flatten(s.g, chunks, 0, chunks.stream.rank, group_id=s.phase)
    route = Parallelize(s.g, flat, parallelize_rank=0, num_consumers=degree, group_id=s.phase)
    outputs=[]
    for i in range(degree):
        lane=(route,i)
        for axis in range(0 if getattr(s, "compact_loop_frames", False) else original.rank):
            lane=Reshape(s.g,lane,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
        outputs.append(s.u(fn,lane))
    flat_outputs=[(y if getattr(s, "compact_loop_frames", False) else Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase)) for y in outputs]
    merged=StaticReassemble(s.g,flat_outputs,merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=degree,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    result=Accum(s.g,grouped,Tile(shape=(rows,cols),tile_dtype=Float32()),accum_fn.RetileRow(),
                 init_fn.Empty(shape=(0,cols),dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(0 if getattr(s, "compact_loop_frames", False) and original.rank == 1 else original.rank):
        result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result

def delta_projection(s, weights, low_dt, bias, degree):
    """Shard output channels before the narrow delta GEMM and activation."""
    rows, k = weights.shape
    original = get_stream(low_dt)
    cols = original.stream_dtype.shape[0]
    if getattr(s, "compact_loop_frames", False):
        low_dt = Flatten(s.g, low_dt, 0, original.rank, group_id=s.phase)
        low_dt = clip_global_closure(s, low_dt)
    if degree < 1 or rows % (16*degree):
        raise ValueError('Delta lanes require whole sixteen-row tiles')
    def split(value):
        original=get_stream(value)
        chunks=RetileStreamify(s.g,value,split_row=True,chunk=rows//degree,group_id=s.phase)
        flat=Flatten(s.g,chunks,0,chunks.stream.rank,group_id=s.phase)
        route=Parallelize(s.g,flat,parallelize_rank=0,num_consumers=degree,group_id=s.phase)
        lanes=[]
        for i in range(degree):
            lane=(route,i)
            for axis in range(0 if getattr(s, "compact_loop_frames", False) else original.rank):
                lane=Reshape(s.g,lane,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
            lanes.append(lane)
        return lanes
    from probe import mf
    ws,bs=split(s.load(weights)),split(s.load(bias[:,None]))
    ys=[s.u(mf.Softplus(),s.add(s.b(mf.Matmul(True),w,low_dt),b)) for w,b in zip(ws,bs)]
    merged=StaticReassemble(s.g,[Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase) for y in ys],merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=degree,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    result=Accum(s.g,grouped,Tile(shape=(rows,cols),tile_dtype=Float32()),accum_fn.RetileRow(),init_fn.Empty(shape=(0,cols),dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(original.rank):
        result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result

def gate(s, raw, skip, z, degree):
    """Fuse the two gate maps inside channel lanes before one reassembly."""
    from probe import mf
    original=get_stream(raw);rows,cols=original.stream_dtype.shape
    if degree < 1 or rows % (16*degree):raise ValueError('Gate lanes need whole sixteen-row tiles')
    def split(value):
        chunks=RetileStreamify(s.g,value,split_row=True,chunk=rows//degree,group_id=s.phase)
        flat=Flatten(s.g,chunks,0,chunks.stream.rank,group_id=s.phase)
        route=Parallelize(s.g,flat,parallelize_rank=0,num_consumers=degree,group_id=s.phase)
        lanes=[]
        for i in range(degree):
            lane=(route,i)
            for axis in range(0 if getattr(s, "compact_loop_frames", False) else original.rank):
                lane=Reshape(s.g,lane,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
            lanes.append(lane)
        return lanes
    ys=[s.mul(s.add(a,b),c) for a,b,c in zip(split(raw),split(skip),split(z))]
    merged=StaticReassemble(s.g,[Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase) for y in ys],merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=degree,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    result=Accum(s.g,grouped,Tile(shape=(rows,cols),tile_dtype=Float32()),accum_fn.RetileRow(),init_fn.Empty(shape=(0,cols),dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(original.rank):
        result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result

def source_sharded_mm(s, activation, weight, degree, weight_first=False):
    """Load independent K shards directly, rather than buffering a whole weight."""
    from probe import mf
    original=get_stream(activation)
    rows,k=original.stream_dtype.shape
    if degree < 1 or k % (16*degree):raise ValueError('Weight shards need tile-aligned K')
    chunks=RetileStreamify(s.g,activation,split_row=False,chunk=k//degree,group_id=s.phase)
    flat=Flatten(s.g,chunks,0,chunks.stream.rank,group_id=s.phase)
    route=Parallelize(s.g,flat,parallelize_rank=0,num_consumers=degree,group_id=s.phase)
    ys=[]; ids=[]
    for i in range(degree):
        x=(route,i)
        for axis in range(original.rank):
            x=Reshape(s.g,x,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
        w=s.load(weight[:,i*(k//degree):(i+1)*(k//degree)])
        y=s.b(mf.Matmul(True),w,x) if weight_first else s.b(mf.Matmul(True),x,w)
        ids.append(y.instance_id);ys.append(y)
    s.g.graph['tensor_parallel_gemms'].append(dict(phase=s.phase,m=weight.shape[0] if weight_first else rows,n=rows if weight_first else weight.shape[0],k=k,degree=degree,requested=degree,shard_k=k//degree,compute_node_ids=ids,source_sharded=True))
    while len(ys)>1:
        ys=[s.add(ys[i],ys[i+1]) if i+1<len(ys) else ys[i] for i in range(0,len(ys),2)]
    return ys[0]

def source_row_mm(s, activation, weight, degree, weight_first=False, post_fn=None):
    """Independent output-channel projections: concatenate, without all-reduce."""
    from probe import mf
    original=get_stream(activation)
    rows,k=original.stream_dtype.shape
    out=weight.shape[0]
    if degree < 1 or out % (16*degree):raise ValueError('Output shards need tile-aligned rows')
    ys=[];ids=[]
    for i in range(degree):
        w=s.load(weight[i*(out//degree):(i+1)*(out//degree)])
        y=s.b(mf.Matmul(True),w,activation) if weight_first else s.b(mf.Matmul(True),activation,w)
        ids.append(y.instance_id)
        ys.append(s.u(post_fn,y) if post_fn is not None else y)
    s.g.graph['tensor_parallel_gemms'].append(dict(phase=s.phase,m=out if weight_first else rows,n=rows if weight_first else out,k=k,degree=degree,requested=degree,shard_m=out//degree,compute_node_ids=ids,source_output_sharded=True))
    lanes=[Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase) for y in ys]
    if degree == 8:
        lanes=[StaticReassemble(s.g,[lanes[i],lanes[i+4]],merge_rank=0,group_id=s.phase) for i in range(4)]
    merged=StaticReassemble(s.g,lanes,merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=degree,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    shape=(out,rows) if weight_first else (rows,out)
    dtype=Tile(shape=shape,tile_dtype=Float32())
    fn=accum_fn.RetileRow() if weight_first else accum_fn.RetileCol()
    empty=(0,rows) if weight_first else (rows,0)
    result=Accum(s.g,grouped,dtype,fn,init_fn.Empty(shape=empty,dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(original.rank):
        result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result

def rms_norm(s, x, norm, degree, epsilon=1e-5, reload_input=None):
    """Shard normalization's channel reduction and maps, preserving its all-reduce."""
    from probe import mf
    original=get_stream(x);rows,cols=original.stream_dtype.shape
    if degree < 1 or cols % (16*degree):raise ValueError('Normalization lanes need tile-aligned channels')
    def split(value):
        chunks=RetileStreamify(s.g,value,split_row=False,chunk=cols//degree,group_id=s.phase)
        flat=Flatten(s.g,chunks,0,chunks.stream.rank,group_id=s.phase)
        route=Parallelize(s.g,flat,parallelize_rank=0,num_consumers=degree,group_id=s.phase)
        ys=[]
        for i in range(degree):
            y=(route,i)
            for axis in range(original.rank):
                y=Reshape(s.g,y,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
            ys.append(y)
        return ys
    xs=split(x);ws=split(s.load(norm*sqrt(cols)))
    sums=[s.u(mf.RowWiseSum(),s.mul(a,a)) for a in xs]
    while len(sums)>1:sums=[s.add(sums[i],sums[i+1]) if i+1<len(sums) else sums[i] for i in range(0,len(sums),2)]
    factor=s.u(mf.Rsqrt(),s.offset(sums[0],epsilon*cols))
    normalization_xs=split(s.load(reload_input)) if reload_input is not None else xs
    weighted=[s.mul(a,w) for a,w in zip(normalization_xs,ws)]
    ys=[s.mul(a if reload_input is not None else s.materialize(a),factor) for a in weighted]
    merged=StaticReassemble(s.g,[Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase) for y in ys],merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=degree,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    result=Accum(s.g,grouped,Tile(shape=(rows,cols),tile_dtype=Float32()),accum_fn.RetileCol(),init_fn.Empty(shape=(rows,0),dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(original.rank):result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result

def clip_global_closure(s, value):
    """Explicitly strip only the implicit outer End closure on this operand.

    Flatten's public shape range excludes this control-only rank. Construct
    an identity shape transform, then serialize the additional implicit rank;
    the stream shape, payloads, inner stop tags and tile stop tags are retained.
    This is authored by the model, never inferred for Parallelize consumers.
    """
    rank = get_stream(value).rank
    clipped = StepFlatten(s.g, value, rank, rank, group_id=s.phase)
    clipped.max_rank = rank + 1
    return clipped

def causal_conv(s, u, weights, bias, length, degree, activation_degree):
    """Parallelize the depthwise convolution's independent channel maps."""
    import torch
    from probe import mf
    original=get_stream(u);rows,cols=original.stream_dtype.shape
    if rows % (16*degree):raise ValueError('Convolution shards need tile-aligned channels')
    def split(value):
        chunks=RetileStreamify(s.g,value,split_row=True,chunk=rows//degree,group_id=s.phase)
        flat=Flatten(s.g,chunks,0,chunks.stream.rank,group_id=s.phase)
        route=Parallelize(s.g,flat,parallelize_rank=0,num_consumers=degree,group_id=s.phase)
        lanes=[]
        for i in range(degree):
            lane=(route,i)
            for axis in range(0 if getattr(s, "compact_loop_frames", False) else original.rank):lane=Reshape(s.g,lane,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
            lanes.append(lane)
        return lanes
    xs=split(u);ws=[split(s.load(weights[:,0,3-lag,None])) for lag in range(4)];bs=split(s.load(bias[:,None]))
    shifts=[]
    for lag in range(4):
        shift=torch.zeros(length,length)
        for t in range(lag,length):shift[t,t-lag]=1
        loaded = None if lag == 0 else s.load(shift)
        if loaded is not None and getattr(s, "compact_loop_frames", False):
            loaded = Flatten(s.g, loaded, 0, get_stream(loaded).rank, group_id=s.phase)
            loaded = clip_global_closure(s, loaded)
        shifts.append(loaded)
    ys=[]
    for i,x in enumerate(xs):
        terms=[s.mul(x if shift is None else s.b(mf.Matmul(True),x,shift),ws[lag][i]) for lag,shift in enumerate(shifts)]
        conv=s.add(s.add(terms[0],terms[1]),s.add(terms[2],terms[3]))
        raw=s.add(conv,bs[i])
        ys.append(raw if activation_degree == 0 else row_map(s,mf.Silu(),raw,activation_degree))
    merged=StaticReassemble(s.g,[(y if getattr(s, "compact_loop_frames", False) else Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase)) for y in ys],merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=degree,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    result=Accum(s.g,grouped,Tile(shape=(rows,cols),tile_dtype=Float32()),accum_fn.RetileRow(),init_fn.Empty(shape=(0,cols),dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(original.rank):result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result

def row_map_eight(s, fn, x):
    """Eight lanes with at most four ports per fanout/fanin operator."""
    original=get_stream(x);rows,cols=original.stream_dtype.shape
    if rows % 128:raise ValueError('Eight map lanes require eight whole row tiles')
    chunks=RetileStreamify(s.g,x,split_row=True,chunk=rows//8,group_id=s.phase)
    flat=Flatten(s.g,chunks,0,chunks.stream.rank,group_id=s.phase)
    root=Parallelize(s.g,flat,parallelize_rank=0,num_consumers=2,group_id=s.phase)
    lanes=[None]*8
    for branch in range(2):
        route=Parallelize(s.g,(root,branch),parallelize_rank=0,num_consumers=4,group_id=s.phase)
        for j in range(4):
            value=(route,j)
            for axis in range(0 if getattr(s, "compact_loop_frames", False) else original.rank):value=Reshape(s.g,value,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
            lanes[2*j+branch]=s.u(fn,value)
    flattened=[(y if getattr(s, "compact_loop_frames", False) else Flatten(s.g,y,0,get_stream(y).rank,group_id=s.phase)) for y in lanes]
    # Interleave stride-four pairs, then round-robin the four pair streams.
    # This restores 0..7 ordering without unsupported weighted merges.
    blocks=[StaticReassemble(s.g,[flattened[i],flattened[i+4]],merge_rank=0,group_id=s.phase) for i in range(4)]
    merged=StaticReassemble(s.g,blocks,merge_rank=0,group_id=s.phase)
    grouped=Reshape(s.g,merged,chunk_size=8,reshape_rank=0,write_back_mu=False,group_id=s.phase)
    result=Accum(s.g,grouped,Tile(shape=(rows,cols),tile_dtype=Float32()),accum_fn.RetileRow(),init_fn.Empty(shape=(0,cols),dtype=Float32()),accum_rank=1,write_back_mu=False,compute_bw=256,group_id=s.phase)
    for axis in range(original.rank):result=Reshape(s.g,result,chunk_size=prod(original.shape[axis+1:]),reshape_rank=0,write_back_mu=False,group_id=s.phase)
    return result
