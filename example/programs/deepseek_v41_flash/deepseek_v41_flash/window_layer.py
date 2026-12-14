"""Sequential STeP implementation of all eight DeepSeekV4.1 backbone variants.

Legacy quantization remains selectable; the BF16 evaluation bypasses it. The block
carries four residual streams and the incoming/outgoing single-pass pre-mix.
"""
from dataclasses import dataclass
import math
import torch
from precision import LEGACY, BF16, model_inputs, contract
from graphs import Builder,build_hc_mixes,build_live_router,build_engram,build_index_selection,build_compressor,candidate_block_mask
from step_py.ops import LinearOffChipLoad,RepeatStatic,RandomOffChipLoad,PromoteOuter,Accum,OffChipStore,Flatten
from step_py.datatype import Tile,Float32
from step_py.functions import map_fn as F,accum_fn,init_fn

@dataclass(frozen=True)
class Config:
    d:int=8
    heads:int=4
    hd:int=4
    qr:int=4
    groups:int=2
    o_rank:int=4
    inter:int=8
    experts:int=8
    topk:int=2
    hc:int=4
    window:int=4
    rope_dim:int=2
    eps:float=1e-20
    hc_eps:float=1e-6
    limit:float=10.
    route_scale:float=1.5
    theta:float=10000.
    original_seq:int=0
    rope_factor:float=16.
    beta_fast:float=32.
    beta_slow:float=1.


def weights(c,seed=415,device="cpu"):
    g=torch.Generator().manual_seed(seed)
    def rnd(*shape):return torch.empty(*shape,device="meta") if device=="meta" else torch.randn(*shape,generator=g)*.15
    w={}
    for sub in ['attn','ffn']:
        w[sub+'_hc_w']=rnd((2+c.hc)*c.hc,c.hc*c.d);w[sub+'_hc_scale']=torch.tensor([.2,.3,.4]);w[sub+'_hc_base']=torch.zeros((2+c.hc)*c.hc) if device=='meta' else rnd((2+c.hc)*c.hc);w[sub+'_norm']=torch.ones(c.d)
    w.update(qa=rnd(c.qr,c.d),qn=torch.ones(c.qr),qb=rnd(c.heads*c.hd,c.qr),kv=rnd(c.hd,c.d),kvn=torch.ones(c.hd),sink=rnd(c.heads),oa=rnd(c.groups,c.o_rank,c.heads//c.groups*c.hd),ob=rnd(c.d,c.groups*c.o_rank),router=rnd(c.experts,c.d),bias=rnd(c.experts),gate=rnd(c.experts,c.inter,c.d),up=rnd(c.experts,c.inter,c.d),down=rnd(c.experts,c.d,c.inter),shared_gate=rnd(c.inter,c.d),shared_up=rnd(c.inter,c.d),shared_down=rnd(c.d,c.inter))
    return w

def rotation(c,position,dim=None):
    # Match the pinned reference's FP32 frequency/phase evaluation, including
    # long-position rounding. Computing phases in Python FP64 drifts at64K+.
    dim=c.hd if dim is None else dim
    rot=torch.eye(dim)
    freqs=1./(c.theta**(torch.arange(0,c.rope_dim,2,dtype=torch.float32)/c.rope_dim))
    if c.original_seq>0:
        low=max(math.floor(c.rope_dim*math.log(c.original_seq/(c.beta_fast*2*math.pi))/(2*math.log(c.theta))),0)
        high=min(math.ceil(c.rope_dim*math.log(c.original_seq/(c.beta_slow*2*math.pi))/(2*math.log(c.theta))),c.rope_dim-1)
        ramp=((torch.arange(c.rope_dim//2,dtype=torch.float32)-low)/max(high-low,1e-3)).clamp(0,1)
        smooth=1-ramp;freqs=freqs/c.rope_factor*(1-smooth)+freqs*smooth
    phase=torch.tensor(float(position),dtype=torch.float32)*freqs
    cis=torch.polar(torch.ones_like(phase),phase)
    for i,z in enumerate(cis):
        a=dim-c.rope_dim+2*i
        rot[a:a+2,a:a+2]=torch.stack([torch.stack([z.real,-z.imag]),torch.stack([z.imag,z.real])])
    return rot


def build(x,cache,pre_mix,w,c=Config(),*,position=None,engram=None,compressed=None,builder=None,attention_override=None,ffn_override=None,row_pack_override=None,hc_mix_override=None,engram_override=None,input_rows_override=None,norm_override=None,precision_variant=LEGACY):
    def quant(a,block,value_format,scale_format):
        return a if precision_variant==BF16 else b.u(a,F.BlockQuantize(block,value_format,scale_format))
    x,cache,pre_mix,w,compressed,engram=model_inputs(precision_variant,x,cache,pre_mix,w,compressed,engram)
    position=len(cache) if position is None else position
    if compressed is not None and 'source' in compressed:
        compressed=dict(compressed);cp=compressed['source']['compressor']
        if cp['slot'] != position%cp['ratio']: raise ValueError('compressor slot must match global position')
        if cp['slot']==cp['ratio']-1:
            compressed['cache']=compressed['cache'].clone();compressed['cache'][-1]=0
            compressed['index_keys']=compressed['index_keys'].clone();compressed['index_keys'][-1]=0
    b=builder or Builder()
    def matrix(t):
        t=t.contiguous();n=LinearOffChipLoad(t,(0,),(1,),*t.shape,1,group_id=0);b.graph.add_node(n);return n
    def linear(a,w):return b.b(a,matrix(w),F.Matmul(True))
    def norm(a,w):
        inv=b.u(b.plus(b.scale(b.u(b.mul(a,a),F.RowWiseSum()),1/len(w)),c.eps),F.Rsqrt())
        return b.mul(b.mul(b.hold(a),inv),b.load(w))
    def pack(rows):
        if row_pack_override is not None:return row_pack_override(rows)
        n=len(rows);d=rows[0].stream.stream_dtype.shape[-1];out=[]
        for i,row in enumerate(rows):
            m=torch.zeros(n*d,d,device=w['qa'].device);m[i*d:(i+1)*d]=torch.eye(d,device=w['qa'].device);out.append(linear(row,m))
        return b.total(out)
    def hc(rows,sub,incoming,body):
        old_gid = getattr(b, 'group_id', 0)
        pre_gid = 152 if sub == 'attn' else 252
        post_base = 153 if sub == 'attn' else 253
        b.group_id = 1 if sub == 'attn' else 20 + c.groups
        packed_rows = pack(rows)
        b.group_id = old_gid
        if hc_mix_override is not None:
            mix=hc_mix_override(b,packed_rows,w[sub+'_hc_w'],w[sub+'_hc_scale'],w[sub+'_hc_base'],sub)
        else:
            _,mix=build_hc_mixes(packed_rows,w[sub+'_hc_w'],w[sub+'_hc_scale'],w[sub+'_hc_base'],hc=c.hc,eps=c.hc_eps,norm_eps=c.eps,builder=b)
        b.group_id = pre_gid - 1
        weighted = b.total([b.mul(b.hold(row),p) for row,p in zip(rows,incoming)])
        residuals=[b.hold(row) for row in rows]
        b.group_id = pre_gid
        z=norm_override(b,weighted,w[sub+'_norm'],sub,pre_gid) if norm_override is not None else norm(weighted,w[sub+'_norm'])
        b.group_id = old_gid
        out=body(z)
        # Official comb source index is axis0, destination is axis1.
        # Stream out & residuals directly to all 4 hc outputs without serial b.hold()
        # barriers so j=0..3 overlap tile-by-tile (~325 cyc instead of ~990 cyc).
        result=[]
        for j in range(c.hc):
            b.group_id = post_base + j
            result.append(b.add(b.mul(out,mix['post'][j]),b.total([b.mul(residuals[i],mix['comb'][i][j]) for i in range(c.hc)])))
        b.group_id = old_gid
        return result,mix['pre']
    def attention(z):
        qr=norm(linear(z,w['qa']),w['qn']);rot=rotation(c,position)
        current=quant(linear(norm(linear(z,w['kv']),w['kvn']),rot),32,'fp8','e8m0')
        OffChipStore(b.graph,current,1,store_file_name='window_kv_write',group_id=0)
        keys=[b.load(v) for v in cache[-(c.window-1):]]+[current]
        selected=None;new_latent=None;new_index_key=None
        if compressed is not None and 'source' in compressed:
            source=compressed['source']
            _,comp=build_compressor(z,**source['compressor'],norm_eps=c.eps,builder=b)
            for kind in ['kv_write','score_write']:
                for j,value in enumerate(comp[kind]):OffChipStore(b.graph,value,1,store_file_name=f'{kind}_{j}',group_id=0)
            if comp['latent'] is not None:
                unrotated=pack(comp['latent']);group_pos=position+1-source['compressor']['ratio']
                new_latent=quant(linear(unrotated,rotation(c,group_pos)),16,'fp4','e4m3')
                iw=compressed['index_weights'];idd=iw['q'].shape[1]
                new_index_key=quant(linear(norm(linear(unrotated,source['index_k']),source['index_norm']),rotation(c,group_pos,idd)),32,'fp4','e8m0')
                OffChipStore(b.graph,new_latent,1,store_file_name='compressed_write',group_id=0)
                OffChipStore(b.graph,new_index_key,1,store_file_name='index_key_write',group_id=0)
        if compressed is not None and len(compressed['indices']):
            from step_py.utility_ops import MetadataGen
            if 'index_weights' in compressed:
                iw=compressed['index_weights'];ih,idd=iw['q'].shape[:2]
                iq=[quant(linear(linear(qr,iw['q'][h]),rotation(c,position,idd)),32,'fp4','e8m0') for h in range(ih)]
                hw=[linear(z,iw['weights'][h:h+1]) for h in range(ih)]
                _,index=build_index_selection(iq,compressed['index_keys'],hw,topk=len(compressed['indices']),candidate_mask=compressed.get('candidate_mask'),builder=b,new_index_key=new_index_key)
                ids=index['indices']
                if compressed.get('candidate_source'):
                    pool,drain=candidate_block_mask(b,index['scores'],len(compressed['cache']),block_size=compressed.get('block_size',8),topk_blocks=compressed.get('topk_blocks',2048))
                    OffChipStore(b.graph,pool,1,store_file_name='candidates',group_id=0)
                    OffChipStore(b.graph,drain,1,store_file_name='candidate_drain',group_id=0)
                OffChipStore(b.graph,index['drain'],1,store_file_name='index_drain',group_id=0)
                OffChipStore(b.graph,index['indices_float'],1,store_file_name='index_ids',group_id=0)
            else:
                ids=MetadataGen(torch.tensor(compressed['indices'],dtype=torch.uint64),group_id=0);b.graph.add_node(ids)
            read=RandomOffChipLoad(b.graph,compressed['cache'],ids,1,c.hd,0,1,group_id=0)
            count=len(compressed['indices'])
            if new_latent is not None:
                latest=torch.zeros(len(compressed['cache']),1);latest[-1]=1
                last=RandomOffChipLoad(b.graph,latest,ids,1,1,0,1,group_id=0)
                current_repeat=Flatten(b.graph,RepeatStatic(b.graph,new_latent,count,group_id=0),0,1,group_id=0)
                read=b.add(read,b.mul(current_repeat,last))
            selected=Accum(b.graph,read,Tile(Float32(),(count,c.hd)),accum_fn.RetileRow(),init_fn.Empty((0,c.hd),Float32()),1,False,1024,group_id=0)
            selected=PromoteOuter(b.graph,selected,group_id=0)
        heads=[]
        for h in range(c.heads):
            q=linear(linear(qr,w['qb'][h*c.hd:(h+1)*c.hd]),rot)
            scores=[b.scale(b.b(q,k,F.Matmul(True)),c.hd**-.5) for k in keys]
            sink=b.load(w['sink'][h:h+1]);mx=sink
            for s in scores:mx=b.b(mx,s,F.Max())
            if selected is not None:
                cs=b.scale(b.b(q,selected,F.Matmul(True)),c.hd**-.5);mx=b.b(mx,b.u(cs,F.RowWiseMax()),F.Max())
            p=[b.u(b.b(s,mx,F.Sub()),F.Exp()) for s in scores]
            den=b.add(b.total(p),b.u(b.b(sink,mx,F.Sub()),F.Exp()))
            num=b.total([b.mul(k,a) for k,a in zip(keys,p)])
            if selected is not None:
                cp=b.u(b.b(cs,mx,F.Sub()),F.Exp());den=b.add(den,b.u(cp,F.RowWiseSum()));num=b.add(num,b.b(cp,selected,F.Matmul(False)))
            out=b.div(num,den)
            heads.append(linear(out,rot.T))
        per=c.heads//c.groups
        groups=[linear(quant(pack(heads[i*per:(i+1)*per]),32,'fp8','e8m0'),w['oa'][i]) for i in range(c.groups)]
        return linear(pack(groups),w['ob'])
    def ffn(z):
        _,router=build_live_router(z,w['router'],w['bias'],topk=c.topk,route_scale=c.route_scale,builder=b)
        ids=PromoteOuter(b.graph,router['indices'],group_id=0);rep=RepeatStatic(b.graph,z,c.topk,group_id=0)
        def dyn(name):
            v=w[name];return RandomOffChipLoad(b.graph,v,ids,v.shape[-2],v.shape[-1],0,1,group_id=0)
        def activate(gate,up,constant):
            gate=b.scale(b.b(b.scale(gate,-1),constant(-c.limit),F.Max()),-1)
            up=b.scale(b.b(b.scale(b.b(up,constant(-c.limit),F.Max()),-1),constant(-c.limit),F.Max()),-1)
            return b.mul(b.div(gate,b.plus(b.u(b.scale(gate,-1),F.Exp()),1)),up)
        def wc(value):
            t=torch.full((c.topk,1,1),value);n=LinearOffChipLoad(t,(0,1),(1,c.topk),1,1,1,group_id=0);b.graph.add_node(n);return n
        gate=b.b(rep,dyn('gate'),F.Matmul(True));up=b.b(rep,dyn('up'),F.Matmul(True))
        act=activate(gate,up,wc)
        selectors=torch.eye(c.topk).reshape(c.topk,1,c.topk);sel=LinearOffChipLoad(selectors,(0,1),(1,c.topk),1,c.topk,1,group_id=0);b.graph.add_node(sel)
        prob=b.b(RepeatStatic(b.graph,router['weights'],c.topk,group_id=0),sel,F.Matmul(True))
        out=b.b(b.mul(act,prob),dyn('down'),F.Matmul(True))
        out=Accum(b.graph,out,Tile(Float32(),(1,c.d)),accum_fn.Add(),init_fn.Zero((1,c.d),Float32()),1,False,1024,group_id=0)
        shared=linear(activate(linear(z,w['shared_gate']),linear(z,w['shared_up']),lambda v:b.load([v])),w['shared_down'])
        # Drain diagnostic ID reader so every output path is consumed.
        OffChipStore(b.graph,router['indices_float'],1,store_file_name='expert_ids',group_id=0)
        return b.add(out,shared)
    if engram is not None:
        if engram_override is not None:
            rows=engram_override(b,x,engram)
        else:
            _,eout=build_engram(x,**engram,norm_eps=c.eps,builder=b);rows=eout['outputs']
    elif input_rows_override is not None:
        rows=input_rows_override(b,x)
    else: rows=[b.load(row) for row in x]
    old_in_gid = getattr(b, 'group_id', 0)
    b.group_id = 151
    incoming=[b.load(p.reshape(1)) for p in pre_mix]
    b.group_id = old_in_gid
    rows,attnpre=hc(rows,'attn',incoming,attention if attention_override is None else lambda z:attention_override(b,z))
    rows,nextpre=hc(rows,'ffn',attnpre,ffn if ffn_override is None else lambda z:ffn_override(b,z))
    for i,row in enumerate(rows):OffChipStore(b.graph,row,1,store_file_name=f'output_{i}',group_id=260)
    for i,p in enumerate(nextpre):OffChipStore(b.graph,p,1,store_file_name=f'pre_{i}',group_id=261)
    return b.graph

def reference(x,cache,pre_mix,w,c=Config(),*,position=None,engram=None,compressed=None,precision_variant=LEGACY,diagnostics=None):
    from official_oracle import block_quantize_reference as legacy_qdq
    x,cache,pre_mix,w,compressed,engram=model_inputs(precision_variant,x,cache,pre_mix,w,compressed,engram)
    def qdq(a,*args):return a if precision_variant==BF16 else legacy_qdq(a,*args)
    position=len(cache) if position is None else position
    def norm(a,w):return a*torch.rsqrt(a.square().mean(-1,keepdim=True)+c.eps)*w
    def mixes(rows,sub):
        v=(w[sub+'_hc_w']@rows.flatten())*torch.rsqrt(rows.square().mean()+c.eps)
        scale=w[sub+'_hc_scale'];base=w[sub+'_hc_base'];h=c.hc
        pre=(v[:h]*scale[0]+base[:h]).sigmoid()+c.hc_eps
        post=2*(v[h:2*h]*scale[1]+base[h:2*h]).sigmoid()
        comb=(v[2*h:]*scale[2]+base[2*h:]).reshape(h,h).softmax(-1)+c.hc_eps
        comb=comb/(comb.sum(0,keepdim=True)+c.hc_eps)
        for _ in range(19):
            comb=comb/(comb.sum(1,keepdim=True)+c.hc_eps);comb=comb/(comb.sum(0,keepdim=True)+c.hc_eps)
        return pre,post,comb
    if engram is not None:
        e=engram;kv=e['projection']@e['table'][e['hash_ids']].flatten();key=kv[:c.hc*c.d].reshape(c.hc,c.d);value=kv[c.hc*c.d:]
        dot=(x*e['q_weight']*e['k_weight']*key).sum(-1)*torch.rsqrt(x.square().mean(-1)+c.eps)*torch.rsqrt(key.square().mean(-1)+c.eps)/(c.d**.5)
        gate=torch.sigmoid(torch.copysign(dot.abs().clamp_min(1e-6).sqrt(),dot))
        x=x+gate[:,None]*value if e.get('token_enabled',True) else x
    apre,apost,acomb=mixes(x,'attn');z=norm((x*pre_mix[:,None]).sum(0),w['attn_norm'])
    qr=norm(z@w['qa'].T,w['qn']);rot=rotation(c,position)
    q=(qr@w['qb'].T).reshape(c.heads,c.hd)@rot.T
    now=qdq(norm(z@w['kv'].T,w['kvn'])@rot.T,32,'fp8','e8m0')
    kv=torch.cat([cache[-(c.window-1):],now[None]],0)
    if compressed is not None and len(compressed['indices']):
        compressed=dict(compressed)
        if 'source' in compressed:
            source=compressed['source'];cp=source['compressor'];ratio=cp['ratio']
            if cp['slot']==ratio-1:
                fresh=z@cp['kv_weight'].T
                if ratio>1:
                    gates=torch.cat([cp['previous_scores'],(z@cp['gate_weight'].T)[None]],0)
                    vals=torch.cat([cp['previous_kv'],fresh[None]],0);fresh=(vals*gates.softmax(0)).sum(0)
                latent=norm(fresh,cp['norm_weight']);group_pos=position+1-ratio
                compressed['cache']=compressed['cache'].clone();compressed['cache'][-1]=qdq(latent@rotation(c,group_pos).T,16,'fp4','e4m3')
                compressed['index_keys']=compressed['index_keys'].clone();idd=compressed['index_weights']['q'].shape[1]
                compressed['index_keys'][-1]=qdq(norm(latent@source['index_k'].T,source['index_norm'])@rotation(c,group_pos,idd).T,32,'fp4','e8m0')
        cids=compressed['indices']
        if 'index_weights' in compressed:
            from official_oracle import official_index_select
            ratio=compressed['source']['compressor']['ratio'] if 'source' in compressed else 1
            cids=official_index_select(z,qr,compressed['index_keys'],compressed['index_weights'],c,position,ratio,len(cids),compressed.get('candidate_mask'),precision_variant=precision_variant)
        if diagnostics is not None:diagnostics['attention_selected_ids']=sorted(int(i) for i in cids)
        kv=torch.cat([kv,compressed['cache'][cids]],0)
    scores=q@kv.T/(c.hd**.5);p=torch.cat([scores,w['sink'][:,None]],-1).softmax(-1)[:,:len(kv)]
    heads=(p@kv)@rot
    grouped=qdq(heads.reshape(c.groups,-1),32,'fp8','e8m0')
    out=torch.einsum('gd,grd->gr',grouped,w['oa']).flatten()@w['ob'].T
    x=apost[:,None]*out+acomb.T@x
    fpre,fpost,fcomb=mixes(x,'ffn');z=norm((x*apre[:,None]).sum(0),w['ffn_norm'])
    scores=torch.nn.functional.softplus(z@w['router'].T).sqrt();ids=(scores+w['bias']).topk(c.topk).indices.sort().values
    prob=scores[ids];prob=c.route_scale*prob/(prob.sum()+1e-20)
    def expert(gate,up,down,weight=1.):
        a=(z@gate.T).clamp(max=c.limit);u=(z@up.T).clamp(-c.limit,c.limit)
        return (weight*torch.nn.functional.silu(a)*u)@down.T
    out=sum(expert(w['gate'][i],w['up'][i],w['down'][i],prob[j]) for j,i in enumerate(ids))
    out=out+expert(w['shared_gate'],w['shared_up'],w['shared_down'])
    return fpost[:,None]*out+fcomb.T@x,fpre,ids


def released_config():
    """Production shape, separate from the small correctness fixture."""
    import json
    from pathlib import Path
    t=json.loads((Path(__file__).parent/'sources/config.json').read_text())['text_config']
    return Config(d=t['hidden_size'],heads=t['num_attention_heads'],hd=t['head_dim'],qr=t['q_lora_rank'],groups=t['o_groups'],o_rank=t['o_lora_rank'],inter=t['moe_intermediate_size'],experts=t['n_routed_experts'],topk=t['num_experts_per_tok'],hc=t['hc_mult'],window=t['sliding_window'],rope_dim=t['qk_rope_head_dim'],eps=t['rms_norm_eps'],hc_eps=t['hc_eps'],limit=t['swiglu_limit'],route_scale=t['routed_scaling_factor'])

def variant(layer_id):
    import json
    from pathlib import Path
    t=json.loads((Path(__file__).parent/'sources/config.json').read_text())['text_config']
    if not 0<=layer_id<t['num_hidden_layers']:raise ValueError('backbone layer ID outside0..39')
    ratio=t['compress_ratios'][layer_id]
    return dict(layer_id=layer_id,ratio=ratio,kv_source=layer_id in t['kv_source_layer_ids'],index_source=layer_id in t['index_source_layer_ids'],candidate_source=layer_id==t['candidate_source_layer_id'],engram=layer_id in t['engram_layer_ids'])

def build_variant(layer_id,x,cache,pre_mix,w,c,*,compressed=None,engram=None,position=None,precision_variant=LEGACY):
    """Select the exact published backbone layer's computation/state contract."""
    from dataclasses import replace
    v=variant(layer_id)
    if bool(engram is not None)!=v['engram']:raise ValueError('Engram configuration does not match layer')
    if bool(compressed is not None)!=bool(v['ratio']):raise ValueError('compressed state does not match layer')
    if compressed is not None:
        if ('source' in compressed)!=v['kv_source']:raise ValueError('KV source does not match layer')
        if ('index_weights' in compressed)!=v['index_source']:raise ValueError('index source does not match layer')
        if bool(compressed.get('candidate_source'))!=v['candidate_source']:raise ValueError('candidate source does not match layer')
        if v['kv_source'] and compressed['source']['compressor']['ratio']!=v['ratio']:raise ValueError('compression ratio does not match layer')
        c=replace(c,theta=160000.,original_seq=65536,rope_factor=16.,beta_fast=32.,beta_slow=1.)
    else:c=replace(c,theta=10000.,original_seq=0)
    graph=build(x,cache,pre_mix,w,c,position=position,compressed=compressed,engram=engram,precision_variant=precision_variant)
    graph.graph['deepseek_v41_variant']=v
    graph.graph['precision']=contract(precision_variant)
    return graph
