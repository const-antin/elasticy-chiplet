"""Real TP-only expert and shared FFN on one intermediate shard per chiplet."""
import torch
from spatial_common import SpatialTransport, slice_tile_one
from graphs import build_live_router
from step_py.ops import PromoteOuter,RepeatStatic,Accum,OffChipStore,UnaryMap,BinaryMap,StaticReassemble,Flatten,get_stream
from step_py.datatype import Tile,Float32
from step_py.functions import map_fn as F,accum_fn,init_fn

def _pack_z_shards(g, tp, z_shards):
    rows_g, cols_g = tp.grid_shape
    row_tails = []
    for rr in range(rows_g):
        cur = z_shards[rr * cols_g + cols_g - 1]
        for cc in range(cols_g - 2, -1, -1):
            rk = rr * cols_g + cc
            cur = tp.own(StaticReassemble(g, [z_shards[rk], tp.route(cur, rk)], 1, switch_cycles=[1, cols_g - 1 - cc], group_id=tp.group_id), rk)
        row_tails.append(cur)
    tail = row_tails[-1]
    for rr in range(rows_g - 2, -1, -1):
        rk = rr * cols_g
        tail = tp.own(StaticReassemble(g, [row_tails[rr], tp.route(tail, rk)], 1, switch_cycles=[cols_g, (rows_g - 1 - rr) * cols_g], group_id=tp.group_id), rk)
    w_tot = sum(get_stream(z_shards[r]).stream_dtype.shape[1] for r in range(tp.count))
    h_tot = get_stream(z_shards[0]).stream_dtype.shape[0]
    tail = tp.own(PromoteOuter(g, tail, group_id=tp.group_id), 0)
    tail = tp.own(Flatten(g, tail, 0, 1, group_id=tp.group_id), 0)
    tail = tp.own(PromoteOuter(g, tail, group_id=tp.group_id), 0)
    return tp.own(Accum(g, tail, Tile(Float32(), (h_tot, w_tot)), accum_fn.RetileCol(), init_fn.Empty((h_tot, 0), Float32()), 1, False, 1024, group_id=tp.group_id), 0)

def build_spatial_ffn(builder,z,w,c,*,grid_shape,domain=1,group_id=0):
    g=builder.graph
    t_up=SpatialTransport(g,grid_shape,domain,group_id)
    t_down=t_up.with_phase(group_id+1)
    t_shared=t_up.with_phase(group_id+2)
    z_is_sharded = isinstance(z, dict)
    if not z_is_sharded:
        t_up.own(z,0)
    before=set(g)
    old_gid = getattr(builder, 'group_id', 0)
    router_gid = 249
    builder.group_id = router_gid
    router_logits = None
    if z_is_sharded:
        tp_router = t_up.with_phase(router_gid)
        router_logits = tp_router.row_parallel(z, w['router'], 'router')
        z = _pack_z_shards(g, tp_router, z)
        t_up.manifest.extend(tp_router.manifest)
    elif t_up.count > 1 and w['router'].shape[1] % t_up.count == 0 and (w['router'].shape[1] // t_up.count) % 16 == 0:
        tp_router = t_up.with_phase(router_gid)
        r_copies = tp_router.broadcast(z)
        r_part = w['router'].shape[1] // tp_router.count
        r_shards = {r: slice_tile_one(g, tp_router, r_copies[r], split_row=False, chunk=r_part, index=r, rank=r, group_id=router_gid) for r in range(tp_router.count)}
        router_logits = tp_router.row_parallel(r_shards, w['router'], 'router')
        t_up.manifest.extend(tp_router.manifest)
    _,router=build_live_router(z,w['router'],w['bias'],topk=c.topk,route_scale=c.route_scale,builder=builder,logits=router_logits)
    builder.group_id = old_gid
    for n in set(g)-before:
        n.group_id = router_gid
        if n.chiplet_placement is None:
            t_up.own(n,0)
    ids=t_up.own(PromoteOuter(g,router['indices'],group_id=group_id),0)
    # Broadcast activation z ONCE (6x less NoC traffic) and replay locally per chiplet
    # across serial experts (ready for batch>1 expert-batched token grouping).
    z_local=t_up.broadcast(z)
    ids_local=t_up.broadcast(ids)
    gate={};up={}
    g_part=w['gate'].shape[1]//t_up.count
    u_part=w['up'].shape[1]//t_up.count
    for r in range(t_up.count):
        rep_r=t_up.own(RepeatStatic(g,z_local[r],c.topk,group_id=group_id),r)
        wg=t_up._dynamic_weight(w['gate'][:,r*g_part:(r+1)*g_part],ids_local[r],f'expert.gate.{r}',r)
        wu=t_up._dynamic_weight(w['up'][:,r*u_part:(r+1)*u_part],ids_local[r],f'expert.up.{r}',r)
        gate[r]=t_up.own(BinaryMap(g,rep_r,wg,F.Matmul(True),False,1024,group_id=group_id),r)
        up[r]=t_up.own(BinaryMap(g,rep_r,wu,F.Matmul(True),False,1024,group_id=group_id),r)
    def u(t_ctx,x,f,r):return t_ctx.own(UnaryMap(g,x,f,False,1024,group_id=t_ctx.group_id),r)
    def b(t_ctx,x,y,f,r):return t_ctx.own(BinaryMap(g,x,y,f,False,1024,group_id=t_ctx.group_id),r)
    from step_py.ops import LinearOffChipLoad
    selectors=torch.eye(c.topk).reshape(c.topk,1,c.topk)
    sel=t_up.own(LinearOffChipLoad(selectors,(0,1),(1,c.topk),1,c.topk,1,group_id=group_id),0);g.add_node(sel)
    prob=b(t_up,t_up.own(RepeatStatic(g,router['weights'],c.topk,group_id=group_id),0),sel,F.Matmul(True),0)
    probs=t_up.broadcast(prob)
    def activate(t_ctx,ga,uu,r,waves):
        constant=t_ctx.load(torch.tensor([[-c.limit]]),'clamp',r)
        if waves:constant=t_ctx.own(RepeatStatic(g,constant,c.topk,group_id=t_ctx.group_id),r)
        ga=u(t_ctx,b(t_ctx,u(t_ctx,ga,F.MulImmediate(-1.),r),constant,F.Max(),r),F.MulImmediate(-1.),r)
        uu=u(t_ctx,b(t_ctx,u(t_ctx,b(t_ctx,uu,constant,F.Max(),r),F.MulImmediate(-1.),r),constant,F.Max(),r),F.MulImmediate(-1.),r)
        return b(t_ctx,u(t_ctx,ga,F.Silu(),r),uu,F.Mul(),r)
    activated={r:b(t_up,activate(t_up,gate[r],up[r],r,True),probs[r],F.Mul(),r) for r in range(t_up.count)}
    down=t_down.dynamic_row_parallel(activated,ids,w['down'],'expert.down')
    out=t_down.own(Accum(g,down,Tile(Float32(),(1,c.d)),accum_fn.Add(),init_fn.Zero((1,c.d),Float32()),1,False,1024,group_id=t_down.group_id),0)
    # Shared FFN in its own phase; share one broadcast of z across shared_gate & shared_up.
    z_local=t_shared.broadcast(z)
    sg={};su={}
    sg_part=w['shared_gate'].shape[0]//t_shared.count
    su_part=w['shared_up'].shape[0]//t_shared.count
    for r in range(t_shared.count):
        wsg=t_shared.load(w['shared_gate'][r*sg_part:(r+1)*sg_part],f'shared.gate.{r}',r)
        wsu=t_shared.load(w['shared_up'][r*su_part:(r+1)*su_part],f'shared.up.{r}',r)
        sg[r]=t_shared.own(BinaryMap(g,z_local[r],wsg,F.Matmul(True),False,1024,group_id=t_shared.group_id),r)
        su[r]=t_shared.own(BinaryMap(g,z_local[r],wsu,F.Matmul(True),False,1024,group_id=t_shared.group_id),r)
    sa={r:activate(t_shared,sg[r],su[r],r,False) for r in range(t_shared.count)}
    shared=t_shared.row_parallel(sa,w['shared_down'],'shared.down')
    t_shared.own(OffChipStore(g,router['indices_float'],1,store_file_name='expert_ids',group_id=t_shared.group_id),0)
    output=b(t_shared,out,shared,F.Add(),0)
    t_up.manifest.extend(t_down.manifest);t_up.manifest.extend(t_shared.manifest)
    g.graph['spatial_ffn']=dict(grid_shape=grid_shape,tp=t_up.count,ep=1,experts=c.experts,topk=c.topk,dynamic_weights=True,weights=t_up.manifest)
    return output
