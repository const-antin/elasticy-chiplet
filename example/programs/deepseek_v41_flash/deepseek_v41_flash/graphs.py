"""Actual STeP primitive subgraphs, not complete decoder layers.

FP32 architecture validation only. Quantized checkpoint fidelity and whole-layer
lowering remain unimplemented; see status.json. No opaque/custom model operators.
"""
import torch
from networkx import MultiDiGraph
from step_py.ops import LinearOffChipLoad, UnaryMap, BinaryMap, StepOps
from step_py.functions import map_fn as F

class Builder:
    def __init__(self):
        self.graph = MultiDiGraph()
        self.group_id = 0
    def load(self, value):
        if isinstance(value,StepOps):
            return value
        value = torch.as_tensor(value, dtype=torch.float32).reshape(1, -1).contiguous()
        n = LinearOffChipLoad(value, (0,), (1,), *value.shape, 1, group_id=self.group_id)
        self.graph.add_node(n)
        return n
    def hold(self, x):
        # One logical activation row, independent of sequence length. It drains
        # the producer while scalar reductions or later mHC coefficients run.
        from step_py.ops import Bufferize, Streamify
        return Streamify(self.graph, Bufferize(self.graph, x, 1, group_id=self.group_id), [], 1, group_id=self.group_id)
    def u(self, x, fn): return UnaryMap(self.graph, x, fn, False, 1024, group_id=self.group_id)
    def b(self, x, y, fn): return BinaryMap(self.graph, x, y, fn, False, 1024, group_id=self.group_id)
    def add(self,x,y): return self.b(x,y,F.Add())
    def mul(self,x,y): return self.b(x,y,F.Mul())
    def div(self,x,y): return self.b(x,y,F.Div())
    def scale(self,x,c): return self.u(x,F.MulImmediate(float(c)))
    def plus(self,x,c): return self.u(x,F.AddImmediate(float(c)))
    def total(self,xs):
        out=xs[0]
        for x in xs[1:]: out=self.add(out,x)
        return out
    def sigmoid(self,x): return self.div(self.load([1]),self.plus(self.u(self.scale(x,-1),F.Exp()),1))
    def dot(self,x,w): return self.b(x,self.load(w),F.Matmul(True))

def build_hc_mixes(x, weight, scale, base, *, hc=4, iterations=20, eps=1e-6, norm_eps=1e-20, builder=None):
    """Full single-pass mHC coefficient calculation including exact Sinkhorn schedule.

    Scalar matrix entries avoid requiring a new transpose/column-reduction op.
    Outputs are lists pre[hc], post[hc], comb[row][column], each [1,1].
    """
    if iterations < 1: raise ValueError('iterations must be positive')
    b=builder or Builder(); src=b.load(x)
    rstd=b.u(b.plus(b.scale(b.u(b.mul(src,src),F.RowWiseSum()),1/weight.shape[1]),norm_eps),F.Rsqrt())
    v=[b.mul(b.dot(src,row),rstd) for row in weight]
    pre=[b.plus(b.sigmoid(b.plus(b.scale(v[j],scale[0]),base[j])),eps) for j in range(hc)]
    post=[b.scale(b.sigmoid(b.plus(b.scale(v[hc+j],scale[1]),base[hc+j])),2) for j in range(hc)]
    c=[[b.plus(b.scale(v[2*hc+i*hc+j],scale[2]),base[2*hc+i*hc+j]) for j in range(hc)] for i in range(hc)]
    for i,row in enumerate(c):
        mx=row[0]
        for a in row[1:]: mx=b.b(mx,a,F.Max())
        ex=[b.u(b.b(a,mx,F.Sub()),F.Exp()) for a in row]; den=b.total(ex)
        c[i]=[b.plus(b.div(a,den),eps) for a in ex]
    def columns(c):
        den=[b.plus(b.total([c[i][j] for i in range(hc)]),eps) for j in range(hc)]
        return [[b.div(c[i][j],den[j]) for j in range(hc)] for i in range(hc)]
    c=columns(c)
    for _ in range(iterations-1):
        c=[[b.div(a,b.plus(b.total(row),eps)) for a in row] for row in c]
        c=columns(c)
    return b.graph,dict(pre=pre,post=post,comb=c)

def build_router_scores(x, weight, correction_bias):
    """All expert scores and corrected selection scores, with no host top-k.

    Selection and dispatch are intentionally not claimed by this subgraph.
    """
    b=Builder();src=b.load(x);raw=[];corrected=[]
    for row,bias in zip(weight,correction_bias):
        sp=b.u(b.dot(src,row),F.Softplus())
        # exp(log(s)/2) also gives zero when softplus underflows to zero.
        score=b.u(b.scale(b.u(sp,F.Log()),0.5),F.Exp())
        raw.append(score);corrected.append(b.plus(score,bias))
    return b.graph,dict(scores=raw,selection_scores=corrected)

def build_latent_attention(queries, latent_kv, sinks, *, valid=None):
    """CSA attention core over its selected latent entries, sharing K and V.

    This is the sequential materialized stage-1 core, NOT the sparse indexer or
    a complete layer. `valid` describes selected-slot validity, not host top-k.
    Sinks enter the denominator once per head and contribute zero value.
    """
    b=Builder(); h,d=queries.shape
    if latent_kv.ndim!=2 or latent_kv.shape[1]!=d: raise ValueError('KV dimension mismatch')
    n=latent_kv.shape[0]
    if valid is None: valid=torch.ones(n,dtype=torch.bool)
    if tuple(valid.shape)!=(n,): raise ValueError('valid shape mismatch')
    outs=[]
    # Independent scalar accumulation also defines the empty-cache behavior.
    for j in range(h):
        q=b.load(queries[j]); sink=b.load(sinks[j:j+1]); scores=[]
        for k in range(n):
            if bool(valid[k]): scores.append((k,b.scale(b.dot(q,latent_kv[k]),d**-.5)))
        mx=sink
        for _,score in scores: mx=b.b(mx,score,F.Max())
        den=b.u(b.b(sink,mx,F.Sub()),F.Exp()); terms=[]
        for k,score in scores:
            p=b.u(b.b(score,mx,F.Sub()),F.Exp());den=b.add(den,p)
            terms.append(b.mul(b.load(latent_kv[k]),p))
        numerator=b.total(terms) if terms else b.load(torch.zeros(d))
        outs.append(b.div(numerator,den))
    return b.graph,dict(outputs=outs)

def build_compressor(current, kv_weight, gate_weight, norm_weight, *, previous_kv=None,
                     previous_scores=None, ratio=2, slot=1, norm_eps=1e-20,builder=None):
    """One incremental CSA compressor update; exposes state writes explicitly.

    Previous slots are inputs from persistent state. No context-sized temporary.
    A group emits a normalized latent only when `slot == ratio-1`.
    """
    if ratio not in (1,2) or not 0<=slot<ratio: raise ValueError('unsupported ratio/slot')
    b=builder or Builder();x=b.load(current);d=kv_weight.shape[0]
    new_kv=[b.dot(x,row) for row in kv_weight]
    new_scores=[b.dot(x,row) for row in gate_weight] if ratio>1 else []
    out=dict(kv_write=new_kv,score_write=new_scores,latent=None,slot=slot)
    if slot!=ratio-1: return b.graph,out
    if ratio==1: pooled=new_kv
    else:
        if previous_kv is None or previous_scores is None: raise ValueError('completed ratio2 group needs prior state')
        pooled=[]
        for j in range(d):
            a=b.load(previous_scores[0,j:j+1]);z=new_scores[j];mx=b.b(a,z,F.Max())
            pa=b.u(b.b(a,mx,F.Sub()),F.Exp());pz=b.u(b.b(z,mx,F.Sub()),F.Exp())
            numerator=b.add(b.mul(b.load(previous_kv[0,j:j+1]),pa),b.mul(new_kv[j],pz))
            pooled.append(b.div(numerator,b.add(pa,pz)))
    mean=b.scale(b.total([b.mul(v,v) for v in pooled]),1/d)
    inv=b.u(b.plus(mean,norm_eps),F.Rsqrt())
    out['latent']=[b.mul(b.mul(v,inv),b.load(norm_weight[j:j+1])) for j,v in enumerate(pooled)]
    return b.graph,out

def build_live_router(x,weight,correction_bias,*,topk=6,route_scale=1.5,builder=None,logits=None):
    """Live wide top-k selects corrected scores, weights use unbiased scores.

    Returns selected IDs and normalized weights ordered by ascending expert ID.
    Depends on the evaluation's wide numeric TopK patch; hardware gate pending.
    """
    import sys
    from pathlib import Path
    sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
    from wide_topk import WideTopKMultihot
    from step_py.ops import Shuffle,Flatten,RandomOffChipLoad,Accum,PromoteOuter,Bufferize,Streamify
    from step_py.datatype import Tile,Float32
    from step_py.functions import accum_fn,init_fn
    b=builder or Builder();weight=weight.contiguous();n=weight.shape[0]
    if logits is None:
        src=b.load(x)
        wn=LinearOffChipLoad(weight,(0,),(1,),*weight.shape,1,group_id=0);b.graph.add_node(wn)
        logits=b.b(src,wn,F.Matmul(True))
    sp=b.u(logits,F.Softplus())
    scores=b.u(b.scale(b.u(sp,F.Log()),.5),F.Exp())
    choices=b.add(scores,b.load(correction_bias))
    saved=Bufferize(b.graph,scores,1,group_id=0);replay=Streamify(b.graph,saved,[],1,group_id=0)
    mask=b.u(choices,WideTopKMultihot(topk,n));buckets=Shuffle(b.graph,replay,mask,1,dyn_dims=[topk,1],group_id=0)
    ids=b.u((buckets,1),F.SelectToScalar())
    selector=RandomOffChipLoad(b.graph,torch.eye(n),ids,1,n,0,1,group_id=0)
    ordered=Flatten(b.graph,(buckets,0),0,1,group_id=0)
    chosen=b.b(ordered,selector,F.Matmul(True))
    tiled=Accum(b.graph,chosen,Tile(Float32(),(1,topk)),accum_fn.RetileCol(),init_fn.Empty((1,0),Float32()),1,False,1024,group_id=0)
    tiled=PromoteOuter(b.graph,tiled,group_id=0)
    weights=b.scale(b.div(tiled,b.plus(b.u(tiled,F.RowWiseSum()),1e-20)),route_scale)
    ids_float=RandomOffChipLoad(b.graph,torch.arange(n,dtype=torch.float32).reshape(n,1),ids,1,1,0,1,group_id=0)
    return b.graph,dict(indices=ids,indices_float=ids_float,weights=weights,scores=scores)

def build_engram(x, table, hash_ids, projection, q_weight, k_weight, *, token_enabled=True, norm_eps=1e-20, builder=None):
    """Engram layer arithmetic with runtime hash-ID inputs and table row reads.

    Hashing belongs to the token-input preprocessing boundary in the reference;
    this graph consumes those IDs as runtime metadata, never pre-gathered rows.
    """
    from step_py.utility_ops import MetadataGen
    from step_py.ops import RandomOffChipLoad
    b=builder or Builder();hc,d=x.shape;cols=len(hash_ids);ed=table.shape[1]
    def matrix(value):
        value=value.contiguous();n=LinearOffChipLoad(value,(0,),(1,),*value.shape,1,group_id=0);b.graph.add_node(n);return n
    partial=[]
    for col,index in enumerate(hash_ids):
        addr=MetadataGen(torch.tensor([int(index)],dtype=torch.uint64),group_id=0);b.graph.add_node(addr)
        embedding=RandomOffChipLoad(b.graph,table,addr,1,ed,0,1,group_id=0)
        partial.append(b.b(embedding,matrix(projection[:,col*ed:(col+1)*ed]),F.Matmul(True)))
    kv=b.total(partial)
    def select(start):
        selector=torch.zeros(d,(hc+1)*d,device=projection.device);selector[:,start:start+d]=torch.eye(d,device=projection.device)
        return b.b(kv,matrix(selector),F.Matmul(True))
    val=select(hc*d);outs=[]
    for head in range(hc):
        h=b.load(x[head]);key=select(head*d)
        hr=b.u(b.plus(b.scale(b.u(b.mul(h,h),F.RowWiseSum()),1/d),norm_eps),F.Rsqrt())
        kr=b.u(b.plus(b.scale(b.u(b.mul(key,key),F.RowWiseSum()),1/d),norm_eps),F.Rsqrt())
        dot=b.scale(b.mul(b.u(b.mul(b.mul(h,key),b.load(q_weight[head]*k_weight[head])),F.RowWiseSum()),b.mul(hr,kr)),d**-.5)
        neg=b.scale(dot,-1);ab=b.b(dot,neg,F.Max());clamped=b.b(ab,b.load([1e-6]),F.Max())
        root=b.u(b.scale(b.u(clamped,F.Log()),.5),F.Exp())
        # <= yields1 for negative and zero; zero uses positive sign like copysign.
        nonnegative=b.b(b.load([0.]),dot,F.Leq());sign=b.plus(b.scale(nonnegative,2),-1)
        gate=b.sigmoid(b.mul(root,sign))
        if not token_enabled: gate=b.scale(gate,0)
        outs.append(b.add(b.hold(h),b.mul(b.hold(val),gate)))
    return b.graph,dict(outputs=outs)

def build_index_selection(q, index_keys, head_weights, *, topk=512, candidate_mask=None,builder=None,new_index_key=None):
    """CSA index scoring/TopK after query/key projection and rotation.

    Produces ascending selected indices at runtime; supports >256 cache entries.
    Candidate mask is the previous source layer's state, not host-selected IDs.
    """
    import sys
    from pathlib import Path
    sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
    from wide_topk import WideTopKMultihot
    from step_py.ops import Shuffle,RandomOffChipLoad,Bufferize,Streamify,Flatten
    b=builder or Builder();n,d=index_keys.shape
    if n<1: raise ValueError('empty index cache must bypass selection')
    kn=LinearOffChipLoad(index_keys.contiguous(),(0,),(1,),*index_keys.shape,1,group_id=0);b.graph.add_node(kn)
    heads=[]
    nheads=len(q)
    for head in range(nheads):
        scores=b.b(b.load(q[head]),kn,F.Matmul(True))
        if new_index_key is not None:
            live=b.b(b.load(q[head]),new_index_key,F.Matmul(True));last=torch.zeros(n);last[-1]=1
            scores=b.add(scores,b.mul(live,b.load(last)))
        scores=b.b(scores,b.load(torch.zeros(n)),F.Max())
        heads.append(b.scale(b.mul(scores,b.load(head_weights[head])),(d*nheads)**-.5))
    scores=b.total(heads)
    if candidate_mask is not None:
        mask=torch.where(candidate_mask,torch.zeros(n),torch.full((n,),-torch.inf))
        scores=b.add(scores,b.load(mask))
    k=min(topk,n);saved=Bufferize(b.graph,scores,1,group_id=0);replay=Streamify(b.graph,saved,[],1,group_id=0)
    mask=b.u(scores,WideTopKMultihot(k,n));buckets=Shuffle(b.graph,replay,mask,1,dyn_dims=[k,1],group_id=0)
    ids=b.u((buckets,1),F.SelectToScalar())
    idx_float=RandomOffChipLoad(b.graph,torch.arange(n,dtype=torch.float32).reshape(n,1),ids,1,1,0,1,group_id=0)
    drain=b.u(Flatten(b.graph,(buckets,0),0,1,group_id=0),F.RowWiseSum())
    return b.graph,dict(indices=ids,indices_float=idx_float,scores=scores,drain=drain)

def candidate_block_mask(builder,scores,width,*,block_size=8,topk_blocks=2048):
    """Source indexer's candidate pool: max block score, newest block pinned.

    Returns a numeric position mask and a required diagnostic drain consumer.
    """
    import sys,math
    from pathlib import Path
    sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
    from wide_topk import WideTopKMultihot
    from step_py.ops import Shuffle,Flatten,RandomOffChipLoad,Accum,PromoteOuter,Bufferize,Streamify
    from step_py.datatype import Tile,Float32
    from step_py.functions import accum_fn,init_fn
    b=builder;nb=math.ceil(width/block_size)
    def matrix(t):
        t=t.contiguous();n=LinearOffChipLoad(t,(0,),(1,),*t.shape,1,group_id=0);b.graph.add_node(n);return n
    terms=[]
    for i in range(nb):
        size=min(block_size,width-i*block_size);sel=torch.zeros(size,width);sel[:,i*block_size:i*block_size+size]=torch.eye(size)
        val=b.u(b.b(scores,matrix(sel),F.Matmul(True)),F.RowWiseMax())
        # Multiplying infinity by zero would poison other blocks. Pack unpinned
        # maxima first and add the final infinity mask once below instead.
        unit=torch.zeros(nb);unit[i]=1;terms.append(b.mul(val,b.load(unit)))
    row=b.total(terms);pin=torch.zeros(nb);pin[-1]=torch.inf;row=b.add(row,b.load(pin))
    k=min(nb,topk_blocks);saved=Bufferize(b.graph,row,1,group_id=0);replay=Streamify(b.graph,saved,[],1,group_id=0)
    mask=b.u(row,WideTopKMultihot(k,nb));sh=Shuffle(b.graph,replay,mask,1,dyn_dims=[k,1],group_id=0)
    ids=b.u((sh,1),F.SelectToScalar());rows=RandomOffChipLoad(b.graph,torch.eye(nb),ids,1,nb,0,1,group_id=0)
    pool=Accum(b.graph,rows,Tile(Float32(),(1,nb)),accum_fn.Add(),init_fn.Zero((1,nb),Float32()),1,False,1024,group_id=0)
    pool=PromoteOuter(b.graph,pool,group_id=0)
    expansion=torch.zeros(width,nb)
    for pos in range(width):expansion[pos,pos//block_size]=1
    out=b.b(pool,matrix(expansion),F.Matmul(True))
    drain=b.u(Flatten(b.graph,(sh,0),0,1,group_id=0),F.RowWiseSum())
    return out,drain
