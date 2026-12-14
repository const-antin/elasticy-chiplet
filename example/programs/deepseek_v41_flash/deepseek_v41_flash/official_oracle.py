"""Execute pinned official CPU-compatible AST definitions without GPU imports.

Only selected *unmodified* function/class ASTs execute. No graph helper is used.
FP4 CPU helper below is explicitly a kernel-equation port, not GPU execution.
"""
import ast
import math
from functools import lru_cache
from pathlib import Path
from types import SimpleNamespace
import torch
from precision import LEGACY, BF16, check_variant


def official_namespace():
    path=Path(__file__).parent/'sources/inference__model.py'
    wanted={'precompute_freqs_cis','apply_rotary_emb','linear','Linear','RMSNorm','Compressor','Gate','get_window_topk_idxs','select_candidate_blocks','ColumnParallelLinear','Indexer'}
    tree=ast.parse(path.read_text())
    nodes=[n for n in tree.body if isinstance(n,(ast.FunctionDef,ast.ClassDef)) and n.name in wanted]
    block=next(n for n in tree.body if isinstance(n,ast.ClassDef) and n.name=='Block')
    nodes.extend(n for n in block.body if isinstance(n,ast.FunctionDef) and n.name in {'hc_pre','hc_post'})
    # Postpone annotation evaluation only; function bodies remain untouched.
    module=ast.Module(body=[ast.ImportFrom(module='__future__',names=[ast.alias(name='annotations')],level=0)]+nodes,type_ignores=[])
    ns=dict(torch=torch,math=math,lru_cache=lru_cache,nn=torch.nn,F=torch.nn.functional,default_dtype=torch.float32,fp8_block_size=32,fp4_block_size=32,scale_fmt='ue8m0',scale_dtype=torch.float8_e8m0fnu,world_size=1,rank=0,shared_attn=SimpleNamespace())
    exec(compile(ast.fix_missing_locations(module),str(path),'exec'),ns)
    return ns


def fp4_index_qdq(x,block_size=32):
    """Pinned kernel equations: E2M1 values, E8M0 scale, nearest-even ties.

    Quantization is applied to activations before sparse selection. This helper
    demonstrates the omitted semantics until a native STeP quantizer exists.
    """
    if x.shape[-1]%block_size:raise ValueError('last dimension must divide block size')
    y=x.float().reshape(*x.shape[:-1],-1,block_size)
    amax=y.abs().amax(-1,keepdim=True).clamp_min(6*2.**-126)
    scale=2.**torch.ceil(torch.log2(amax*(1/6)))
    z=(y/scale).clamp(-6,6);mag=z.abs()
    levels=torch.tensor([0.,.5,1.,1.5,2.,3.,4.,6.],device=x.device)
    distance=(mag[...,None]-levels).abs();best=distance.amin(-1,keepdim=True)
    tied=distance==best
    # Prefer an even E2M1 significand encoding on exact halfway points.
    priority=torch.tensor([0,9,2,11,4,13,6,15],device=x.device)
    code=torch.where(tied,priority,torch.full_like(priority,99)).argmin(-1)
    result=torch.copysign(levels[code],z)*scale
    return result.reshape_as(x)


def block_quantize_reference(x,block_size=32,value_format='fp4',scale_format='e8m0'):
    """CPU port of pinned TileLang quant/dequant equations, FP32 output policy.

    Ties are nearest-even. Short trailing blocks support scaled test dimensions;
    official released shapes are divisible by the block size.
    """
    outputs=[]
    for block in x.float().split(block_size,dim=-1):
        maximum=block.abs().amax(-1,keepdim=True)
        if value_format=='fp4':
            if scale_format=='e4m3':
                scale=(maximum.clamp_min(6*2.**-9)/6).to(torch.float8_e4m3fn).float()
            else:scale=2.**torch.ceil(torch.log2(maximum.clamp_min(6*2.**-126)*(1/6)))
            z=(block/scale).clamp(-6,6);levels=torch.tensor([0.,.5,1.,1.5,2.,3.,4.,6.],device=x.device)
            dist=(z.abs()[...,None]-levels).abs();best=dist.amin(-1,keepdim=True)
            priority=torch.tensor([0,9,2,11,4,13,6,15],device=x.device)
            code=torch.where(dist==best,priority,torch.full_like(priority,99)).argmin(-1)
            value=torch.copysign(levels[code],z)
        else:
            scale=maximum.clamp_min(1e-4)*(1/448)
            if scale_format=='e8m0':scale=2.**torch.ceil(torch.log2(scale))
            value=(block/scale).clamp(-448,448).to(torch.float8_e4m3fn).float()
        outputs.append(value*scale)
    return torch.cat(outputs,dim=-1)


def official_index_select(x,qr,index_keys,weights,c,position,ratio,topk,candidate_mask=None,precision_variant=LEGACY):
    """Pinned Indexer.forward with CPU implementation of its GPU QDQ call.

    Parameter storage is widened; the explicit selection-sensitive FP4 QDQ is
    retained. Inputs are the source layer's stored/dequantized index keys.
    """
    check_variant(precision_variant)
    ns=official_namespace()
    def fp4(x,block_size=32,inplace=False,**kwargs):
        result=x if precision_variant==BF16 else block_quantize_reference(x,block_size,'fp4','e8m0')
        if inplace:x.copy_(result);return x
        return result
    ns['fp4_act_quant']=fp4
    heads,dim=weights['q'].shape[:2]
    args=SimpleNamespace(kv_source_layers=(),compress_ratios=(ratio,ratio),candidate_source_layer=0 if candidate_mask is not None else -1,candidate_topk_blocks=2048,candidate_block_size=8,dim=c.d,index_n_heads=heads,index_head_dim=dim,rope_head_dim=c.rope_dim,index_topk=topk,q_lora_rank=c.qr,norm_eps=c.eps)
    layer=ns['Indexer'](args,1).float()
    with torch.no_grad():
        layer.wq_b.weight.copy_(weights['q'].reshape(heads*dim,c.qr));layer.weights_proj.weight.copy_(weights['weights'])
    layer.freqs_cis=ns['precompute_freqs_cis'](c.rope_dim,position+1,c.original_seq,c.theta,c.rope_factor,c.beta_fast,c.beta_slow)
    ns['shared_attn'].index_k=index_keys.unsqueeze(0)
    if candidate_mask is not None:ns['shared_attn'].candidates=candidate_mask.reshape(1,1,-1)
    return layer(x.reshape(1,1,-1),qr.reshape(1,1,-1),None,position,0).flatten().long()
