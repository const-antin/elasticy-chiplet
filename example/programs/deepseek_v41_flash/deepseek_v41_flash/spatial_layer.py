"""Spatial Flash backbone assembly using the unchanged sequential mHC/Engram body.

The attention grid independently partitions query heads and sequence shards.
Latent blocks are read once per sequence owner and forwarded across head partitions.
Native numerical verification is separate from physical capacity/timing gates.
"""
from dataclasses import replace
from pathlib import Path
import importlib.util,sys
import torch
from precision import LEGACY, BF16, model_inputs, contract
from window_layer import build,variant,rotation
from graphs import Builder,build_compressor
sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
from spatial_common import SpatialTransport, split_tile_all, slice_tile_one
from step_py.ops import UnaryMap,BinaryMap,OffChipStore,RetileStreamify,Accum,PromoteOuter,StaticReassemble,Flatten,Bufferize,Streamify,get_stream
from step_py.utility_ops import ConsumerContext
from step_py.functions import map_fn as F,accum_fn,init_fn
from step_py.datatype import Tile,Float32

def module(name,path):
    spec=importlib.util.spec_from_file_location(name,path);m=importlib.util.module_from_spec(spec);spec.loader.exec_module(m);return m
_index=module('flash_spatial_index',Path(__file__).with_name('spatial_index.py'))
_ffn=module('flash_spatial_ffn',Path(__file__).with_name('spatial_ffn.py'))
# The shared latent engine is jointly maintained with DeepSeek V4 Pro.
sys.path.insert(0,str(Path(__file__).resolve().parent.parent/'deepseek_v4_pro'))
_latent=module('flash_shared_latent',Path(__file__).resolve().parent.parent/'deepseek_v4_pro/shared_latent.py')


def pack_streams(graph,t,rows,vertical=False,root=0):
    # Exact stream concatenation, no identity matrices or arithmetic on infinities.
    if len(rows)==1:return t.route(rows[0],root) if t.rank(rows[0])!=root else rows[0]
    grid_rows, grid_cols = t.grid_shape
    ranks = [t.rank(r) for r in rows]
    if len(rows) == t.count and root == 0 and ranks == list(range(t.count)):
        # Gather each row right-to-left, then column 0 bottom-to-top (<=1 edge/NSEW).
        row_tails = []
        for y in range(grid_rows):
            tail = rows[y * grid_cols + grid_cols - 1]
            for x in range(grid_cols - 2, -1, -1):
                rk = y * grid_cols + x
                tail = t.own(StaticReassemble(graph, [rows[rk], t.route(tail, rk)], 1, switch_cycles=[1, grid_cols - 1 - x], group_id=t.group_id), rk)
            row_tails.append(tail)
        stream = row_tails[-1]
        for y in range(grid_rows - 2, -1, -1):
            rk = y * grid_cols
            stream = t.own(StaticReassemble(graph, [row_tails[y], t.route(stream, rk)], 1, switch_cycles=[1, (grid_rows - 1 - y) * grid_cols], group_id=t.group_id), rk)
    elif root % grid_cols == 0 and len(rows) % grid_cols == 0 and ranks == list(range(root, root + len(rows))):
        # Contiguous block of full physical rows starting at (y0, 0): gather right-to-left then up col 0 (<=1 edge/NSEW).
        n_rows = len(rows) // grid_cols
        y0 = root // grid_cols
        row_tails = []
        for dy in range(n_rows):
            base = dy * grid_cols
            tail = rows[base + grid_cols - 1]
            for x in range(grid_cols - 2, -1, -1):
                rk = (y0 + dy) * grid_cols + x
                tail = t.own(StaticReassemble(graph, [rows[base + x], t.route(tail, rk)], 1, switch_cycles=[1, grid_cols - 1 - x], group_id=t.group_id), rk)
            row_tails.append(tail)
        stream = row_tails[-1]
        for dy in range(n_rows - 2, -1, -1):
            rk = (y0 + dy) * grid_cols
            stream = t.own(StaticReassemble(graph, [row_tails[dy], t.route(stream, rk)], 1, switch_cycles=[1, (n_rows - 1 - dy) * grid_cols], group_id=t.group_id), rk)
    elif len(rows)>255:
        # Materialize bounded groups before concatenating their tiles, so
        # no StaticReassemble switch count exceeds the physical u8 bound.
        return pack_streams(graph,t,[pack_streams(graph,t,rows[i:i+128],vertical,root=root) for i in range(0,len(rows),128)],vertical,root=root)
    else:
        stream=t.route(rows[-1],root)
        for i in range(len(rows)-2,-1,-1):
            stream=t.own(StaticReassemble(graph,[t.route(rows[i],root),stream],1,switch_cycles=[1,len(rows)-1-i],group_id=t.group_id),root)
    stream=t.own(PromoteOuter(graph,stream,group_id=t.group_id),root)
    stream=t.own(Flatten(graph,stream,0,1,group_id=t.group_id),root)
    stream=t.own(PromoteOuter(graph,stream,group_id=t.group_id),root)
    shape=(sum(get_stream(row).stream_dtype.shape[0] for row in rows),get_stream(rows[0]).stream_dtype.shape[1]) if vertical else (get_stream(rows[0]).stream_dtype.shape[0],sum(get_stream(row).stream_dtype.shape[1] for row in rows))
    fn=accum_fn.RetileRow() if vertical else accum_fn.RetileCol()
    seed=(0,shape[1]) if vertical else (1,0)
    packed=t.own(Accum(graph,stream,Tile(Float32(),shape),fn,init_fn.Empty(seed,Float32()),1,False,1024,group_id=t.group_id),root)
    return packed


def build_spatial_layer(layer_id,x,cache,pre_mix,w,c,*,position=None,compressed=None,
                        engram=None,grid_shape=(2,2),local_chunks=8,block_tokens=16,
                        index_block=32,candidate_state=None,head_parallel_degree=1,sequence_parallel_degree=None,direct_row_pack=False,precision_variant=LEGACY,dim_shard=False):
    x,cache,pre_mix,w,compressed,engram=model_inputs(precision_variant,x,cache,pre_mix,w,compressed,engram)
    v=variant(layer_id);position=len(cache) if position is None else position
    if bool(engram is not None)!=v['engram'] or bool(compressed is not None)!=bool(v['ratio']):raise ValueError('incorrect variant state')
    c=replace(c,theta=160000. if v['ratio'] else 10000.,original_seq=65536 if v['ratio'] else 0)
    b=Builder();t=SpatialTransport(b.graph,grid_shape)
    if c.d%t.count or c.inter%t.count:raise ValueError('hidden and FFN widths must divide TP')
    def ownnew(before):
        for n in set(b.graph)-before:
            if n.chiplet_placement is None:t.own(n,0)
    def u(a,f,r=0):return t.own(UnaryMap(b.graph,a,f,False,1024,group_id=b.group_id),r)
    def quant(a,block,value_format,scale_format):
        return a if precision_variant==BF16 else u(a,F.BlockQuantize(block,value_format,scale_format))
    def bb(a,z,f,r=0):return t.own(BinaryMap(b.graph,a,z,f,False,1024,group_id=b.group_id),r)
    def load(a,name='constant',r=0):return t.with_phase(b.group_id).load(a.reshape(1,-1) if a.ndim==1 else a,name,r)
    def mat(a,w,r=0):return bb(a,load(w,'matrix',r),F.Matmul(True),r)
    def norm(a,w):
        inv=u(u(u(u(bb(a,a,F.Mul()),F.RowWiseSum()),F.MulImmediate(1./len(w))),F.AddImmediate(c.eps)),F.Rsqrt())
        return bb(bb(t.own(b.hold(a),0),inv,F.Mul()),load(w,'norm'),F.Mul())
    def tp_project(a,weight,phase_id):
        tp=t.with_phase(phase_id)
        if isinstance(a, dict):
            res=tp.row_parallel(a,weight,'projection')
            t.manifest.extend(tp.manifest)
            return res
        width=get_stream(a).stream_dtype.shape[1]
        if tp.count>1 and width%tp.count==0 and (width//tp.count)%16==0:
            copies=tp.broadcast(a);part=width//tp.count
            shards={r:slice_tile_one(b.graph,tp,copies[r],split_row=False,chunk=part,index=r,rank=r,group_id=phase_id) for r in range(tp.count)}
            res=tp.row_parallel(shards,weight,'projection')
            t.manifest.extend(tp.manifest)
            return res
        if tp.count>1 and weight.shape[0]>=32 and weight.shape[0]%16==0:
            n_shards=min(tp.count,weight.shape[0]//16)
            while n_shards>1 and weight.shape[0]%(n_shards*16)!=0:
                n_shards//=2
            if n_shards>1:
                copies=tp.broadcast(a)
                out_part=weight.shape[0]//n_shards
                parts=[tp.own(BinaryMap(b.graph,copies[r],tp.load(weight[r*out_part:(r+1)*out_part].contiguous(),'projection',r),F.Matmul(True),False,1024,group_id=phase_id),r) for r in range(n_shards)]
                for r in range(n_shards,tp.count):
                    tp.own(ConsumerContext(b.graph,copies[r],group_id=phase_id),r)
                t.manifest.extend(tp.manifest)
                return pack(parts,phase_id=phase_id)
        if width%tp.count:raise ValueError('projection input width must divide TP')
        copies=tp.broadcast(a);part=width//tp.count
        shards={r:slice_tile_one(b.graph,tp,copies[r],split_row=False,chunk=part,index=r,rank=r,group_id=phase_id) for r in range(tp.count)}
        res=tp.row_parallel(shards,weight,'projection')
        t.manifest.extend(tp.manifest)
        return res
    def pack(rows,vertical=False,phase_id=0):return pack_streams(b.graph,t.with_phase(phase_id),rows,vertical)
    def attention(builder,z):
        if not isinstance(z, dict): t.own(z,0)
        before=set(b.graph)
        b.group_id = 2
        qr=norm(tp_project(z,w['qa'],2),w['qn']);rot=rotation(c,position)
        b.group_id = 0
        t_qb=t.with_phase(11)
        copies=t_qb.broadcast(qr);heads=[]
        for h in range(c.heads):
            r=h%t_qb.count
            w_qb=t_qb.load(w['qb'][h*c.hd:(h+1)*c.hd],'matrix',r)
            m1=t_qb.own(BinaryMap(b.graph,copies[r],w_qb,F.Matmul(True),False,1024,group_id=11),r)
            w_rot=t_qb.load(rot,'matrix',r)
            h_out=t_qb.own(BinaryMap(b.graph,m1,w_rot,F.Matmul(True),False,1024,group_id=11),r)
            # Bufferize 32-tile head output so StaticReassemble in pack_streams never backpressures m1@rot.
            h_buf=t_qb.own(Streamify(b.graph,t_qb.own(Bufferize(b.graph,h_out,1,group_id=11),r),[],1,group_id=11),r)
            heads.append(h_buf)
        t.manifest.extend(t_qb.manifest)
        sp_attn = sequence_parallel_degree if sequence_parallel_degree else (t.count // head_parallel_degree)
        per = c.heads // c.groups
        use_row_blocks = (
            head_parallel_degree > 1
            and t.count > 1
            and c.heads % head_parallel_degree == 0
            and c.hd % sp_attn == 0
            and (c.heads // head_parallel_degree) % per == 0
        )
        q_shards_direct = None
        if dim_shard and use_row_blocks and sp_attn % 2 == 0 and c.hd % (sp_attn // 2) == 0:
            # 8-sub-root parallel scatter per HP row: 64-tile pack (~64 cyc) instead of 512-tile pack (~567 cyc)!
            nh_attn = c.heads // head_parallel_degree
            d_part_q = c.hd // sp_attn
            n_sub = sp_attn // 2
            sub_w = c.hd // n_sub
            q_shards_direct = {}
            for p in range(head_parallel_degree):
                base = p * sp_attn
                head_chunks = [
                    split_tile_all(b.graph, t_qb, heads[base + h_j], split_row=False, chunk=sub_w, rank=base + h_j, group_id=11)
                    for h_j in range(nh_attn)
                ]
                for k_sub in range(n_sub):
                    sr = base + 2 * k_sub
                    sub_blk = pack_streams(b.graph, t_qb, [head_chunks[h_j][k_sub] for h_j in range(nh_attn)], vertical=True, root=sr)
                    q_shards_direct[sr] = slice_tile_one(b.graph, t_qb, sub_blk, split_row=False, chunk=d_part_q, index=0, rank=sr, group_id=11)
                    q_shards_direct[sr + 1] = slice_tile_one(b.graph, t_qb, t_qb.route(sub_blk, sr + 1), split_row=False, chunk=d_part_q, index=1, rank=sr + 1, group_id=11)
            q_rows = None
            q = None
        elif use_row_blocks:
            nh_attn = c.heads // head_parallel_degree
            q_rows = [
                pack_streams(b.graph, t_qb, heads[p * nh_attn:(p + 1) * nh_attn], vertical=True, root=p * sp_attn)
                for p in range(head_parallel_degree)
            ]
            q = None
        else:
            q_rows = None
            q = pack(heads, True, phase_id=11)
        b.group_id = 4
        kv_proj=tp_project(z,w['kv'],4)
        b.group_id = 5
        current=quant(tp_project(norm(kv_proj,w['kvn']),rot,5),32,'fp8','e8m0')
        b.group_id = 0
        t.own(OffChipStore(b.graph,current,1,store_file_name='window_kv_write',group_id=5),0)
        latest=None;latest_index=None
        if compressed is not None and 'source' in compressed:
            source=compressed['source'];cp=source['compressor']
            new_kv = tp_project(z, cp['kv_weight'], 4)
            t.own(OffChipStore(b.graph, new_kv, 1, store_file_name='kv_write_0', group_id=4), 0)
            new_scores = None
            if cp['ratio'] > 1:
                new_scores = tp_project(z, cp['gate_weight'], 4)
                t.own(OffChipStore(b.graph, new_scores, 1, store_file_name='score_write_0', group_id=4), 0)
            if cp['slot'] == cp['ratio'] - 1:
                if cp['ratio'] == 1:
                    pooled = new_kv
                else:
                    b.group_id = 5
                    a_sc = load(cp['previous_scores'], 'comp.prev_s', 0)
                    pkv = load(cp['previous_kv'], 'comp.prev_kv', 0)
                    mx = bb(a_sc, new_scores, F.Max())
                    pa = u(bb(a_sc, mx, F.Sub()), F.Exp())
                    pz = u(bb(new_scores, mx, F.Sub()), F.Exp())
                    num = bb(bb(pkv, pa, F.Mul()), bb(new_kv, pz, F.Mul()), F.Add())
                    pooled = bb(num, bb(pa, pz, F.Add()), F.Div())
                b.group_id = 5
                latent = norm(pooled, cp['norm_weight'])
                pos = position + 1 - cp['ratio']
                latest = quant(tp_project(latent, rotation(c, pos), 5), 16, 'fp4', 'e4m3')
                b.group_id = 5
                iw = compressed['index_weights']; idd = iw['q'].shape[1]
                idx_k = norm(tp_project(latent, source['index_k'], 5), source['index_norm'])
                latest_index = quant(tp_project(idx_k, rotation(c, pos, idd), 5), 32, 'fp4', 'e8m0')
                for name, value in [('compressed_write', latest), ('index_key_write', latest_index)]:
                    t.own(OffChipStore(b.graph, value, 1, store_file_name=name, group_id=5), 0)
                b.group_id = 0
        segments=[]
        if compressed is not None and len(compressed['indices']):
            if 'index_weights' in compressed:
                iw=compressed['index_weights'];ih,idd=iw['q'].shape[:2]
                # One grouped projection keeps the 32 indexer heads from each
                # separately broadcasting z and reducing a full TP fabric.
                hw=tp_project(z,iw['weights'],3)
                t_iq = t.with_phase(6)
                iq_copies = t_iq.broadcast(qr)
                rot_idx = rotation(c, position, idd)
                iq_heads = []
                in_q = iw['q'].shape[2]
                if t_iq.count >= 2 * ih and in_q % 32 == 0:
                    half_in = in_q // 2
                    for h_i in range(ih):
                        r0, r1 = h_i, ih + h_i
                        dst = r0 if (h_i % 2 == 0) else r1
                        src = r1 if dst == r0 else r0
                        s0 = slice_tile_one(b.graph, t_iq, iq_copies[r0], split_row=False, chunk=half_in, index=0, rank=r0, group_id=6)
                        s1 = slice_tile_one(b.graph, t_iq, iq_copies[r1], split_row=False, chunk=half_in, index=1, rank=r1, group_id=6)
                        w0 = t_iq.load(iw['q'][h_i, :, :half_in].contiguous(), f'idx.q.{h_i}.0', r0)
                        w1 = t_iq.load(iw['q'][h_i, :, half_in:].contiguous(), f'idx.q.{h_i}.1', r1)
                        p0 = t_iq.own(BinaryMap(b.graph, s0, w0, F.Matmul(True), False, 1024, group_id=6), r0)
                        p1 = t_iq.own(BinaryMap(b.graph, s1, w1, F.Matmul(True), False, 1024, group_id=6), r1)
                        m_iq = t_iq.own(BinaryMap(b.graph, p0 if dst == r0 else p1, t_iq.route(p1 if dst == r0 else p0, dst), F.Add(), False, 1024, group_id=6), dst)
                        w_irot = t_iq.load(rot_idx.contiguous(), f'idx.rot.{h_i}', dst)
                        h_rot = t_iq.own(BinaryMap(b.graph, m_iq, w_irot, F.Matmul(True), False, 1024, group_id=6), dst)
                        if precision_variant != BF16:
                            h_rot = t_iq.own(UnaryMap(b.graph, h_rot, F.BlockQuantize(32, 'fp4', 'e8m0'), False, 1024, group_id=6), dst)
                        iq_heads.append(h_rot)
                else:
                    for h_i in range(ih):
                        r_i = (16 + h_i) if t_iq.count >= 16 + ih else (h_i % t_iq.count)
                        w_iq = t_iq.load(iw['q'][h_i].contiguous(), f'idx.q.{h_i}', r_i)
                        m_iq = t_iq.own(BinaryMap(b.graph, iq_copies[r_i], w_iq, F.Matmul(True), False, 1024, group_id=6), r_i)
                        w_irot = t_iq.load(rot_idx.contiguous(), f'idx.rot.{h_i}', r_i)
                        h_rot = t_iq.own(BinaryMap(b.graph, m_iq, w_irot, F.Matmul(True), False, 1024, group_id=6), r_i)
                        if precision_variant != BF16:
                            h_rot = t_iq.own(UnaryMap(b.graph, h_rot, F.BlockQuantize(32, 'fp4', 'e8m0'), False, 1024, group_id=6), r_i)
                        iq_heads.append(h_rot)
                t.manifest.extend(t_iq.manifest)
                q_idx_rot = pack(iq_heads, True, phase_id=6)
                state,info=_index.build_spatial_index(b.graph,q_idx_rot,hw,compressed['index_keys'],grid_shape=grid_shape,topk=len(compressed['indices']),block_size=index_block,new_index_key=latest_index,candidate_state=load(candidate_state,'prior_candidate_state') if isinstance(candidate_state,torch.Tensor) else candidate_state,candidate_topk=compressed.get('topk_blocks',2048) if v['candidate_source'] else None,candidate_block_size=compressed.get('block_size',8),group_id=7)
                b.graph.graph['index_spatial']=info
                if info['candidate_state'] is not None:t.own(OffChipStore(b.graph,info['candidate_state'],1,store_file_name='candidate_state',group_id=10),0)
            else:
                # Reused selection is a prior-layer runtime state input, not host top-k.
                state=load(torch.stack([torch.zeros(len(compressed['indices'])),torch.as_tensor(compressed['indices']).float()]),'prior_layer_selection_state')
            segments.append(dict(cache=compressed['cache'],selected_state=state,latest_value=latest))
        if dim_shard and use_row_blocks:
            total=_latent.dim_sharded_latent_attention(b.graph,q,cache[-(c.window-1):],grid_shape=grid_shape,local_chunks=local_chunks,block_tokens=block_tokens,current=current,sinks=w['sink'],head_parallel_degree=head_parallel_degree,sequence_parallel_degree=sp_attn,additional_segments=segments,group_id=12,q_rows=q_rows,q_shards_override=q_shards_direct,return_row_blocks=True)
        else:
            total=_latent.spatial_latent_attention(b.graph,q,cache[-(c.window-1):],grid_shape=grid_shape,local_chunks=local_chunks,block_tokens=1 if segments else block_tokens,current=current,sinks=w['sink'],return_partial=False,head_parallel_degree=head_parallel_degree,sequence_parallel_degree=sequence_parallel_degree,additional_segments=segments,group_id=8,q_rows=q_rows,return_row_blocks=use_row_blocks)
        # Shard output = total @ rot.T across all chiplets (hp row blocks x sp col blocks)
        # and keep per-HP-row (nh, d) blocks on each row_root without gathering to (64, 512) on chiplet 0.
        t_rot = t.with_phase(14)
        rot_t = rot.T.contiguous()
        if use_row_blocks:
            sp_rot = sp_attn
            nh_rot = c.heads // head_parallel_degree
            col_chunk = rot_t.shape[0] // sp_rot
            row_blocks = total
            out_groups = []
            for p_r in range(head_parallel_degree):
                row_root = p_r * sp_rot
                rb = row_blocks[p_r] if t_rot.rank(row_blocks[p_r]) == row_root else t_rot.route(row_blocks[p_r], row_root)
                col_parts = []
                cur_rb = rb
                for s_r in range(sp_rot):
                    rk = row_root + s_r
                    if s_r:
                        cur_rb = t_rot.route(cur_rb, rk)
                    w_rot_shard = t_rot.load(rot_t[s_r * col_chunk:(s_r + 1) * col_chunk].contiguous(), f'rot_t.{p_r}.{s_r}', rk)
                    col_parts.append(t_rot.own(BinaryMap(b.graph, cur_rb, w_rot_shard, F.Matmul(True), False, 1024, group_id=14), rk))
                # Chain-gather sp_rot column chunks along the row back to row_root
                tail_c = col_parts[-1]
                for s_r in range(sp_rot - 2, -1, -1):
                    rk = row_root + s_r
                    tail_c = t_rot.own(StaticReassemble(b.graph, [col_parts[s_r], t_rot.route(tail_c, rk)], 1, switch_cycles=[1, sp_rot - 1 - s_r], group_id=14), rk)
                tail_c = t_rot.own(PromoteOuter(b.graph, tail_c, group_id=14), row_root)
                tail_c = t_rot.own(Flatten(b.graph, tail_c, 0, 1, group_id=14), row_root)
                tail_c = t_rot.own(PromoteOuter(b.graph, tail_c, group_id=14), row_root)
                row_out = t_rot.own(Accum(b.graph, tail_c, Tile(Float32(), (nh_rot, rot_t.shape[0])), accum_fn.RetileCol(), init_fn.Empty((nh_rot, 0), Float32()), 1, False, 1024, group_id=14), row_root)
                # Split each (nh_rot, d) row block directly into O_a groups on row_root in parallel!
                out_groups.extend(split_tile_all(b.graph, t_rot, row_out, split_row=True, chunk=per, rank=row_root, group_id=14))
            t.manifest.extend(t_rot.manifest)
        elif t_rot.count > 1 and c.heads % head_parallel_degree == 0 and rot_t.shape[0] % (sequence_parallel_degree if sequence_parallel_degree else (t_rot.count // head_parallel_degree)) == 0:
            sp_rot = sequence_parallel_degree if sequence_parallel_degree else (t_rot.count // head_parallel_degree)
            nh_rot = c.heads // head_parallel_degree
            col_chunk = rot_t.shape[0] // sp_rot
            row_blocks = split_tile_all(b.graph, t_rot, total, split_row=True, chunk=nh_rot, rank=0, group_id=14)
            packed_rows = []
            for p_r in range(head_parallel_degree):
                row_root = p_r * sp_rot
                rb = t_rot.route(row_blocks[p_r], row_root) if row_root else row_blocks[p_r]
                col_parts = []
                cur_rb = rb
                for s_r in range(sp_rot):
                    rk = row_root + s_r
                    if s_r:
                        cur_rb = t_rot.route(cur_rb, rk)
                    w_rot_shard = t_rot.load(rot_t[s_r * col_chunk:(s_r + 1) * col_chunk].contiguous(), f'rot_t.{p_r}.{s_r}', rk)
                    col_parts.append(t_rot.own(BinaryMap(b.graph, cur_rb, w_rot_shard, F.Matmul(True), False, 1024, group_id=14), rk))
                tail_c = col_parts[-1]
                for s_r in range(sp_rot - 2, -1, -1):
                    rk = row_root + s_r
                    tail_c = t_rot.own(StaticReassemble(b.graph, [col_parts[s_r], t_rot.route(tail_c, rk)], 1, switch_cycles=[1, sp_rot - 1 - s_r], group_id=14), rk)
                tail_c = t_rot.own(PromoteOuter(b.graph, tail_c, group_id=14), row_root)
                tail_c = t_rot.own(Flatten(b.graph, tail_c, 0, 1, group_id=14), row_root)
                tail_c = t_rot.own(PromoteOuter(b.graph, tail_c, group_id=14), row_root)
                row_out = t_rot.own(Accum(b.graph, tail_c, Tile(Float32(), (nh_rot, rot_t.shape[0])), accum_fn.RetileCol(), init_fn.Empty((nh_rot, 0), Float32()), 1, False, 1024, group_id=14), row_root)
                packed_rows.append(row_out)
            tail_r = packed_rows[-1]
            for p_r in range(head_parallel_degree - 2, -1, -1):
                rk = p_r * sp_rot
                tail_r = t_rot.own(StaticReassemble(b.graph, [packed_rows[p_r], t_rot.route(tail_r, rk)], 1, switch_cycles=[1, head_parallel_degree - 1 - p_r], group_id=14), rk)
            tail_r = t_rot.own(PromoteOuter(b.graph, tail_r, group_id=14), 0)
            tail_r = t_rot.own(Flatten(b.graph, tail_r, 0, 1, group_id=14), 0)
            tail_r = t_rot.own(PromoteOuter(b.graph, tail_r, group_id=14), 0)
            output = t_rot.own(Accum(b.graph, tail_r, Tile(Float32(), (c.heads, rot_t.shape[0])), accum_fn.RetileRow(), init_fn.Empty((0, rot_t.shape[0]), Float32()), 1, False, 1024, group_id=14), 0)
            t.manifest.extend(t_rot.manifest)
            out_groups=split_tile_all(b.graph,t,output,split_row=True,chunk=per,rank=0,group_id=14)
        else:
            output=t.own(BinaryMap(b.graph,total,t_rot.load(rot_t,'matrix',0),F.Matmul(True),False,1024,group_id=14),0)
            out_groups=split_tile_all(b.graph,t,output,split_row=True,chunk=per,rank=0,group_id=14)
        groups=[]
        for group in range(c.groups):
            ph_oa = 15 + group
            t_oa = t.with_phase(ph_oa)
            og = out_groups[group]
            og_rank = t_oa.rank(og)
            if t_oa.count == per * grid_shape[1] and c.hd % grid_shape[1] == 0 and (c.hd // grid_shape[1]) % 16 == 0:
                # Direct row-to-row scatter: split (per, hd) into `per` rows on og_rank,
                # route row i (32 tiles) to chiplet row i, slice 4 tiles/chiplet — ZERO 256-tile pack/broadcast!
                cols_g = grid_shape[1]
                col_part = c.hd // cols_g
                grouphead = split_tile_all(b.graph, t_oa, og, split_row=True, chunk=1, rank=og_rank, group_id=ph_oa)
                shards = {}
                for row_i, gh in enumerate(grouphead):
                    cur = t_oa.route(gh, row_i * cols_g) if og_rank != row_i * cols_g else gh
                    for col_i in range(cols_g):
                        rk = row_i * cols_g + col_i
                        if col_i:
                            cur = t_oa.route(cur, rk)
                        sl = slice_tile_one(b.graph, t_oa, cur, split_row=False, chunk=col_part, index=col_i, rank=rk, group_id=ph_oa)
                        if precision_variant != BF16:
                            sl = t_oa.own(UnaryMap(b.graph, sl, F.BlockQuantize(32, 'fp8', 'e8m0'), False, 1024, group_id=ph_oa), rk)
                        shards[rk] = sl
                groups.append(t_oa.row_parallel(shards, w['oa'][group], 'projection'))
                t.manifest.extend(t_oa.manifest)
            else:
                og0 = t_oa.route(og, 0) if og_rank != 0 else og
                grouphead=split_tile_all(b.graph,t_oa,og0,split_row=True,chunk=1,rank=0,group_id=ph_oa)
                vector=quant(pack(grouphead,phase_id=ph_oa),32,'fp8','e8m0')
                groups.append(tp_project(vector,w['oa'][group],ph_oa))
        return tp_project(pack(groups,phase_id=15+c.groups),w['ob'],15+c.groups)
    def ffn(builder,z):return _ffn.build_spatial_ffn(builder,z,w,c,grid_shape=grid_shape,group_id=16+c.groups)
    def hc_mix(builder,packed_x,hc_w,hc_scale,hc_base,sub):
        ph = 1 if sub == 'attn' else 20 + c.groups
        sub_base = 100 if sub == 'attn' else 200
        tp_hc = t.with_phase(ph)
        t.own(packed_x, 0)
        rstd = tp_hc.own(UnaryMap(b.graph, tp_hc.own(UnaryMap(b.graph, tp_hc.own(UnaryMap(b.graph, tp_hc.own(UnaryMap(b.graph, tp_hc.own(BinaryMap(b.graph, packed_x, packed_x, F.Mul(), False, 1024, group_id=ph), 0), F.RowWiseSum(), False, 1024, group_id=ph), 0), F.MulImmediate(1.0 / hc_w.shape[1]), False, 1024, group_id=ph), 0), F.AddImmediate(c.eps), False, 1024, group_id=ph), 0), F.Rsqrt(), False, 1024, group_id=ph), 0)
        # TP-project all 24 hc_w rows in one sharded collective across all chiplets.
        copies = tp_hc.broadcast(packed_x)
        part = hc_w.shape[1] // tp_hc.count
        shards = {r: slice_tile_one(b.graph, tp_hc, copies[r], split_row=False, chunk=part, index=r, rank=r, group_id=ph) for r in range(tp_hc.count)}
        proj = tp_hc.row_parallel(shards, hc_w, f'hc.{sub}')
        proj_scaled = tp_hc.own(BinaryMap(b.graph, proj, rstd, F.Mul(), False, 1024, group_id=ph), 0)
        # Compute pre_vec (1,4) and post_vec (1,4) before Sinkhorn while carry-over MMUs are low,
        # and extract comb[i][j] / post[j] lazily in post_base / post_base+1 via hold chaining
        # so every tensor has only 1 consumer phase across attention/FFN.
        eye_hc = torch.eye(hc_w.shape[0])
        def u_ph(val, fn, pid): return t.own(UnaryMap(b.graph, val, fn, False, 1024, group_id=pid), 0)
        def b_ph(x1, x2, fn, pid): return t.own(BinaryMap(b.graph, x1, x2, fn, False, 1024, group_id=pid), 0)
        ph_pre = sub_base
        tp_pre = t.with_phase(ph_pre)
        one_c1 = tp_pre.load(torch.tensor([[1.0]]), 'hc.one.pre', 0)
        base_pre = tp_pre.load(torch.tensor([[float(hc_base[j]) for j in range(c.hc)]]), 'hc.base.pre', 0)
        pre_raw = b_ph(proj_scaled, tp_pre.load(eye_hc[0:c.hc], 'hc.pre', 0), F.Matmul(True), ph_pre)
        def sig_ph(val, one_c, pid):
            denom = u_ph(u_ph(u_ph(val, F.MulImmediate(-1.0), pid), F.Exp(), pid), F.AddImmediate(1.0), pid)
            return b_ph(one_c, denom, F.Div(), pid)
        pre_vec = u_ph(sig_ph(b_ph(u_ph(pre_raw, F.MulImmediate(float(hc_scale[0])), ph_pre), base_pre, F.Add(), ph_pre), one_c1, ph_pre), F.AddImmediate(float(c.hc_eps)), ph_pre)
        ph_post = sub_base + 1
        tp_post = t.with_phase(ph_post)
        one_c2 = tp_post.load(torch.tensor([[1.0]]), 'hc.one.post', 0)
        base_post = tp_post.load(torch.tensor([[float(hc_base[c.hc + j]) for j in range(c.hc)]]), 'hc.base.post', 0)
        post_raw = b_ph(proj_scaled, tp_post.load(eye_hc[c.hc:2*c.hc], 'hc.post', 0), F.Matmul(True), ph_post)
        post_vec = u_ph(sig_ph(b_ph(u_ph(post_raw, F.MulImmediate(float(hc_scale[1])), ph_post), base_post, F.Add(), ph_post), one_c2, ph_post), F.MulImmediate(2.0), ph_post)
        tp_row = t.with_phase(sub_base + 2)
        row_raw = [b_ph(proj_scaled, tp_row.load(eye_hc[2*c.hc+i*c.hc:2*c.hc+(i+1)*c.hc], f'hc.row.{i}', 0), F.Matmul(True), sub_base + 2) for i in range(c.hc)]
        # Softmax each (1, 4) comb row across 2 phases (2 rows each, <= 14 CUs).
        c_rows = []
        for i in range(c.hc):
            ph_sm = sub_base + 3 + (i // 2)
            tp_sm = t.with_phase(ph_sm)
            base_row = tp_sm.load(torch.tensor([[float(hc_base[2 * c.hc + i * c.hc + j]) for j in range(c.hc)]]), f'hc.base.{i}', 0)
            r_in = b_ph(u_ph(row_raw[i], F.MulImmediate(float(hc_scale[2])), ph_sm), base_row, F.Add(), ph_sm)
            rmx = u_ph(r_in, F.RowWiseMax(), ph_sm)
            rex = u_ph(b_ph(r_in, rmx, F.Sub(), ph_sm), F.Exp(), ph_sm)
            rden = u_ph(rex, F.RowWiseSum(), ph_sm)
            c_rows.append(u_ph(b_ph(rex, rden, F.Div(), ph_sm), F.AddImmediate(float(c.hc_eps)), ph_sm))
        # 20 Sinkhorn iterations on 4 row vectors of (1, 4): 1 phase per step.
        def col_norm(rows, pid):
            s01 = b_ph(rows[0], rows[1], F.Add(), pid)
            s23 = b_ph(rows[2], rows[3], F.Add(), pid)
            den = u_ph(b_ph(s01, s23, F.Add(), pid), F.AddImmediate(float(c.hc_eps)), pid)
            return [b_ph(r, den, F.Div(), pid) for r in rows]
        c_rows = col_norm(c_rows, sub_base + 5)
        for it in range(19):
            pid_r = sub_base + 6 + 2 * it
            pid_c = sub_base + 7 + 2 * it
            c_rows = [b_ph(r, u_ph(u_ph(r, F.RowWiseSum(), pid_r), F.AddImmediate(float(c.hc_eps)), pid_r), F.Div(), pid_r) for r in c_rows]
            c_rows = col_norm(c_rows, pid_c)
        post_base = 153 if sub == 'attn' else 253
        pre_consumer_gid = 251 if sub == 'attn' else 261
        eye4 = torch.eye(c.hc)
        tp_pre_c = t.with_phase(pre_consumer_gid)
        pre = [b_ph(pre_vec, tp_pre_c.load(eye4[j:j+1], f'hc.pre.ext.{j}', 0), F.Matmul(True), pre_consumer_gid) for j in range(c.hc)]
        post = []
        c_mat = [[None] * c.hc for _ in range(c.hc)]
        cur_post_vec, cur_c_rows = post_vec, c_rows
        old_b_gid = getattr(b, 'group_id', 0)
        for j in range(c.hc):
            pid = post_base + j
            tp_ex = t.with_phase(pid)
            post.append(b_ph(cur_post_vec, tp_ex.load(eye4[j:j+1], f'hc.post.ext.{j}', 0), F.Matmul(True), pid))
            for i in range(c.hc):
                c_mat[i][j] = b_ph(cur_c_rows[i], tp_ex.load(eye4[j:j+1], f'hc.ext.{i}.{j}', 0), F.Matmul(True), pid)
            if j + 1 < c.hc:
                b.group_id = pid
                cur_post_vec = tp_ex.own(b.hold(cur_post_vec), 0)
                cur_c_rows = [tp_ex.own(b.hold(r), 0) for r in cur_c_rows]
        b.group_id = old_b_gid
        return dict(pre=pre, post=post, comb=c_mat)
    def hc_pack(rows):
        # Sequential HC nodes belong to the root and receive ownership at the
        # final pass; expose that ownership before routing into this helper.
        tp_pk = t.with_phase(getattr(b, 'group_id', 0))
        for row in rows:
            node=row[0] if isinstance(row,tuple) else row
            if node.chiplet_placement is None:tp_pk.own(node,0)
        held=[tp_pk.own(b.hold(tp_pk.route(row,0)),0) for row in rows]
        return pack_streams(b.graph,tp_pk,held)
    def engram_fn(builder, x_in, e):
        from step_py.utility_ops import MetadataGen
        from step_py.ops import RandomOffChipLoad
        table, hash_ids, projection = e['table'], e['hash_ids'], e['projection']
        q_weight, k_weight = e['q_weight'], e['k_weight']
        token_enabled = e.get('token_enabled', True)
        hc_n, d_n = x_in.shape
        ed = table.shape[1]
        tp0 = t.with_phase(0)
        gy, gx = grid_shape
        # Fast 64-chiplet output-sharded path: no dense identity matrices, 100% balanced projection & gate!
        if t.count > 1 and d_n % (t.count * 16) == 0 and ed % 16 == 0:
            part = d_n // t.count
            embs = []
            for col, index in enumerate(hash_ids):
                rank = col % t.count
                addr = tp0.own(MetadataGen(torch.tensor([int(index)], dtype=torch.uint64), group_id=0), rank)
                b.graph.add_node(addr)
                emb = tp0.own(RandomOffChipLoad(b.graph, table, addr, 1, ed, 0, 1, group_id=0), rank)
                embs.append(emb)
            emb_all = pack_streams(b.graph, tp0, embs, vertical=False, root=0)
            emb_copies = tp0.broadcast(emb_all)
            keys_r = [{} for _ in range(hc_n)]
            vals_r = {}
            for r in range(t.count):
                proj_r = torch.cat(
                    [projection[h_i * d_n + r * part : h_i * d_n + (r + 1) * part] for h_i in range(hc_n + 1)],
                    dim=0,
                ).contiguous()
                kv_r = tp0.own(
                    BinaryMap(b.graph, emb_copies[r], tp0.load(proj_r, f'engram.proj.{r}', r), F.Matmul(True), False, 1024, group_id=0),
                    r,
                )
                kv_parts = split_tile_all(b.graph, tp0, kv_r, split_row=False, chunk=part, rank=r, group_id=0)
                for h_i in range(hc_n):
                    keys_r[h_i][r] = kv_parts[h_i]
                vals_r[r] = kv_parts[hc_n]
            t.manifest.extend(tp0.manifest)

            tp1 = t.with_phase(1)
            old_gid = getattr(b, 'group_id', 0)
            b.group_id = 1
            def u1(v, f, r): return tp1.own(UnaryMap(b.graph, v, f, False, 1024, group_id=1), r)
            def b1(x1, x2, f, r): return tp1.own(BinaryMap(b.graph, x1, x2, f, False, 1024, group_id=1), r)
            def hold1(v, r):
                buf = tp1.own(Bufferize(b.graph, v, 1, group_id=1), r)
                return tp1.own(Streamify(b.graph, buf, [], 1, group_id=1), r)
            def tree_add_p1(items):
                cur = list(items)
                while len(cur) > 1:
                    nxt = []
                    for idx_i in range(0, len(cur), 2):
                        if idx_i + 1 < len(cur):
                            r0, s0 = cur[idx_i]
                            _, s1 = cur[idx_i + 1]
                            nxt.append((r0, b1(s0, tp1.route(s1, r0), F.Add(), r0)))
                        else:
                            nxt.append(cur[idx_i])
                    cur = nxt
                return cur[0][1]
            def reduce_scalar_p1(shard_dict):
                row_sums = []
                for rr in range(gy):
                    row_sums.append((rr * gx, tree_add_p1([(rr * gx + cc, shard_dict[rr * gx + cc]) for cc in range(gx)])))
                return tree_add_p1(row_sums)

            vals_held = {r: hold1(vals_r[r], r) for r in range(t.count)}
            outs = []
            for head in range(hc_n):
                h_shards = {}
                sq_h_shards = {}
                sq_k_shards = {}
                dot_shards = {}
                for r in range(t.count):
                    h_r = tp1.load(x_in[head, r * part : (r + 1) * part].reshape(1, -1).contiguous(), f'engram.x.{head}.{r}', r)
                    qkw_r = tp1.load((q_weight[head] * k_weight[head])[r * part : (r + 1) * part].reshape(1, -1).contiguous(), f'engram.qk.{head}.{r}', r)
                    k_r = keys_r[head][r]
                    h_shards[r] = hold1(h_r, r)
                    sq_h_shards[r] = u1(b1(h_r, h_r, F.Mul(), r), F.RowWiseSum(), r)
                    sq_k_shards[r] = u1(b1(k_r, k_r, F.Mul(), r), F.RowWiseSum(), r)
                    dot_shards[r] = u1(b1(b1(h_r, k_r, F.Mul(), r), qkw_r, F.Mul(), r), F.RowWiseSum(), r)
                sq_h_tot = reduce_scalar_p1(sq_h_shards)
                sq_k_tot = reduce_scalar_p1(sq_k_shards)
                dot_tot = reduce_scalar_p1(dot_shards)
                hr = u1(u1(u1(sq_h_tot, F.MulImmediate(1.0 / d_n), 0), F.AddImmediate(c.eps), 0), F.Rsqrt(), 0)
                kr = u1(u1(u1(sq_k_tot, F.MulImmediate(1.0 / d_n), 0), F.AddImmediate(c.eps), 0), F.Rsqrt(), 0)
                dot = u1(b1(dot_tot, b1(hr, kr, F.Mul(), 0), F.Mul(), 0), F.MulImmediate(d_n ** -0.5), 0)
                neg = u1(dot, F.MulImmediate(-1.0), 0)
                ab = b1(dot, neg, F.Max(), 0)
                clamped = b1(ab, tp1.load(torch.tensor([[1e-6]]), f'engram.eps.{head}', 0), F.Max(), 0)
                root = u1(u1(u1(clamped, F.Log(), 0), F.MulImmediate(0.5), 0), F.Exp(), 0)
                nonneg = b1(tp1.load(torch.tensor([[0.0]]), f'engram.zero.{head}', 0), dot, F.Leq(), 0)
                sign = u1(u1(nonneg, F.MulImmediate(2.0), 0), F.AddImmediate(-1.0), 0)
                gate_in = b1(root, sign, F.Mul(), 0)
                gate = u1(u1(u1(u1(u1(u1(gate_in, F.MulImmediate(-1.0), 0), F.Exp(), 0), F.AddImmediate(1.0), 0), F.Log(), 0), F.MulImmediate(-1.0), 0), F.Exp(), 0)
                if not token_enabled:
                    gate = u1(gate, F.MulImmediate(0.0), 0)
                gate_copies = tp1.broadcast(gate)
                out_parts = [
                    b1(h_shards[r], b1(vals_held[r], gate_copies[r], F.Mul(), r), F.Add(), r)
                    for r in range(t.count)
                ]
                outs.append(pack_streams(b.graph, tp1, out_parts, vertical=False, root=0))
            b.group_id = old_gid
            t.manifest.extend(tp1.manifest)
            return outs
        # Fallback path for small unit-test shapes (ed < 16 or d_n not divisible by t.count * 16)
        by_rank = {}
        for col, index in enumerate(hash_ids):
            rank = col % t.count
            addr = tp0.own(MetadataGen(torch.tensor([int(index)], dtype=torch.uint64), group_id=0), rank)
            b.graph.add_node(addr)
            emb = tp0.own(RandomOffChipLoad(b.graph, table, addr, 1, ed, 0, 1, group_id=0), rank)
            proj = tp0.load(projection[:, col * ed:(col + 1) * ed].contiguous(), f'engram.proj.{col}', rank)
            p_node = tp0.own(BinaryMap(b.graph, emb, proj, F.Matmul(True), False, 1024, group_id=0), rank)
            if rank in by_rank:
                by_rank[rank] = tp0.own(BinaryMap(b.graph, by_rank[rank], p_node, F.Add(), False, 1024, group_id=0), rank)
            else:
                by_rank[rank] = p_node
        # Row-reduce right-to-left to col 0, then col-reduce bottom-to-top to chiplet 0
        row_roots = {}
        for r in range(gy):
            active_cols = [col_i for col_i in range(gx) if (r * gx + col_i) in by_rank]
            if not active_cols:
                continue
            acc = by_rank[r * gx + active_cols[-1]]
            for col_i in reversed(active_cols[:-1]):
                dst = r * gx + col_i
                acc = tp0.own(BinaryMap(b.graph, by_rank[dst], tp0.route(acc, dst), F.Add(), False, 1024, group_id=0), dst)
            if active_cols[0] != 0:
                acc = tp0.route(acc, r * gx)
            row_roots[r] = acc
        active_rows = sorted(row_roots.keys())
        kv = row_roots[active_rows[-1]]
        for r in reversed(active_rows[:-1]):
            dst = r * gx
            kv = tp0.own(BinaryMap(b.graph, row_roots[r], tp0.route(kv, dst), F.Add(), False, 1024, group_id=0), dst)
        if active_rows[0] != 0:
            kv = tp0.route(kv, 0)
        sel_val = torch.zeros(d_n, (hc_n + 1) * d_n, device=projection.device)
        sel_val[:, hc_n * d_n:(hc_n + 1) * d_n] = torch.eye(d_n, device=projection.device)
        val = tp0.own(BinaryMap(b.graph, kv, tp0.load(sel_val.contiguous(), 'engram.val', 0), F.Matmul(True), False, 1024, group_id=0), 0)
        t.manifest.extend(tp0.manifest)
        # Phase 1: 4 heads sharded on chiplets 1..4 (or 0 if grid < 5)
        tp1 = t.with_phase(1)
        old_gid = getattr(b, 'group_id', 0)
        b.group_id = 1
        outs = []
        kv_cur, val_cur = kv, val
        for head in range(hc_n):
            rank = (head + 1) if t.count > hc_n else (head % t.count)
            rank_b = (rank + gx) if (rank + gx) < t.count else rank
            kv_cur = tp1.route(kv_cur, rank)
            val_cur = tp1.route(val_cur, rank)
            h = tp1.load(x_in[head].reshape(1, -1), f'engram.x.{head}', rank)
            sel_k = torch.zeros(d_n, (hc_n + 1) * d_n, device=projection.device)
            sel_k[:, head * d_n:(head + 1) * d_n] = torch.eye(d_n, device=projection.device)
            key = tp1.own(BinaryMap(b.graph, kv_cur, tp1.load(sel_k.contiguous(), f'engram.k.{head}', rank), F.Matmul(True), False, 1024, group_id=1), rank)
            def u1(v, f, r=rank): return tp1.own(UnaryMap(b.graph, v, f, False, 1024, group_id=1), r)
            def b1(x1, x2, f, r=rank): return tp1.own(BinaryMap(b.graph, x1, x2, f, False, 1024, group_id=1), r)
            hr = u1(u1(u1(u1(b1(h, h, F.Mul()), F.RowWiseSum()), F.MulImmediate(1.0 / d_n)), F.AddImmediate(c.eps)), F.Rsqrt())
            kr = u1(u1(u1(u1(b1(key, key, F.Mul()), F.RowWiseSum()), F.MulImmediate(1.0 / d_n)), F.AddImmediate(c.eps)), F.Rsqrt())
            qkw = tp1.load((q_weight[head] * k_weight[head]).reshape(1, -1), f'engram.qk.{head}', rank)
            dot = u1(b1(u1(b1(b1(h, key, F.Mul()), qkw, F.Mul()), F.RowWiseSum()), b1(hr, kr, F.Mul()), F.Mul()), F.MulImmediate(d_n ** -0.5))
            dot_b = tp1.route(dot, rank_b)
            def hold1(v, r):
                from step_py.ops import Bufferize, Streamify
                buf = tp1.own(Bufferize(b.graph, v, 1, group_id=1), r)
                return tp1.own(Streamify(b.graph, buf, [], 1, group_id=1), r)
            h_b = tp1.route(hold1(h, rank), rank_b)
            val_b = tp1.route(hold1(val_cur, rank), rank_b)
            neg = u1(dot_b, F.MulImmediate(-1.0), rank_b)
            ab = b1(dot_b, neg, F.Max(), rank_b)
            clamped = b1(ab, tp1.load(torch.tensor([[1e-6]]), f'engram.eps.{head}', rank_b), F.Max(), rank_b)
            root = u1(u1(u1(clamped, F.Log(), rank_b), F.MulImmediate(0.5), rank_b), F.Exp(), rank_b)
            nonneg = b1(tp1.load(torch.tensor([[0.0]]), f'engram.zero.{head}', rank_b), dot_b, F.Leq(), rank_b)
            sign = u1(u1(nonneg, F.MulImmediate(2.0), rank_b), F.AddImmediate(-1.0), rank_b)
            gate_in = b1(root, sign, F.Mul(), rank_b)
            gate = u1(u1(u1(u1(u1(u1(gate_in, F.MulImmediate(-1.0), rank_b), F.Exp(), rank_b), F.AddImmediate(1.0), rank_b), F.Log(), rank_b), F.MulImmediate(-1.0), rank_b), F.Exp(), rank_b)
            if not token_enabled:
                gate = u1(gate, F.MulImmediate(0.0), rank_b)
            out_h = b1(h_b, b1(val_b, gate, F.Mul(), rank_b), F.Add(), rank_b)
            outs.append(tp1.route(tp1.route(out_h, rank), 0))
        b.group_id = old_gid
        t.manifest.extend(tp1.manifest)
        return outs
    def load_input_rows(builder, x_rows):
        tp_in = t.with_phase(0)
        out_rows = []
        n_rows = len(x_rows)
        per_row = tp_in.count // max(1, n_rows)
        for idx_r, row in enumerate(x_rows):
            row2 = row.reshape(1, -1) if row.ndim == 1 else row
            if per_row > 1 and row2.shape[1] % (per_row * 16) == 0:
                chunk_w = row2.shape[1] // per_row
                base_rk = idx_r * per_row
                parts = [tp_in.load(row2[:, j * chunk_w:(j + 1) * chunk_w].contiguous(), f'input_row.{idx_r}.{j}', base_rk + j) for j in range(per_row)]
                out_rows.append(pack_streams(b.graph, tp_in, parts, vertical=False, root=0))
            else:
                rk = idx_r % tp_in.count
                node = tp_in.load(row2, f'input_row.{idx_r}', rk)
                out_rows.append(tp_in.route(node, 0) if rk != 0 else node)
        t.manifest.extend(tp_in.manifest)
        return out_rows
    def sharded_norm(builder, weighted, weight, sub, pre_gid):
        tp_n = t.with_phase(pre_gid)
        width = get_stream(weighted).stream_dtype.shape[1]
        if tp_n.count <= 1 or width % (tp_n.count * 16) != 0:
            inv = u(u(u(u(bb(weighted, weighted, F.Mul()), F.RowWiseSum()), F.MulImmediate(1.0 / len(weight))), F.AddImmediate(c.eps)), F.Rsqrt())
            return bb(bb(t.own(b.hold(weighted), 0), inv, F.Mul()), load(weight, 'norm'), F.Mul())
        part = width // tp_n.count
        tp_n.own(weighted, 0)
        copies = tp_n.broadcast(weighted)
        x_shards = {}
        sq_shards = {}
        for r in range(tp_n.count):
            xr = slice_tile_one(b.graph, tp_n, copies[r], split_row=False, chunk=part, index=r, rank=r, group_id=pre_gid)
            x_shards[r] = xr
            sq = tp_n.own(BinaryMap(b.graph, xr, xr, F.Mul(), False, 1024, group_id=pre_gid), r)
            sq_shards[r] = tp_n.own(UnaryMap(b.graph, sq, F.RowWiseSum(), False, 1024, group_id=pre_gid), r)
        # Binary-tree sum of scalar sq_shards to chiplet 0
        rows_g, cols_g = grid_shape
        def tree_add(items):
            cur = list(items)
            while len(cur) > 1:
                nxt = []
                for idx_i in range(0, len(cur), 2):
                    if idx_i + 1 < len(cur):
                        r0, s0 = cur[idx_i]
                        _, s1 = cur[idx_i + 1]
                        nxt.append((r0, tp_n.own(BinaryMap(b.graph, s0, tp_n.route(s1, r0), F.Add(), False, 1024, group_id=pre_gid), r0)))
                    else:
                        nxt.append(cur[idx_i])
                cur = nxt
            return cur[0][1]
        row_sums = [(rr * cols_g, tree_add([(rr * cols_g + cc, sq_shards[rr * cols_g + cc]) for cc in range(cols_g)])) for rr in range(rows_g)]
        sq_total = tree_add(row_sums)
        inv = tp_n.own(UnaryMap(b.graph, tp_n.own(UnaryMap(b.graph, tp_n.own(UnaryMap(b.graph, sq_total, F.MulImmediate(1.0 / len(weight)), False, 1024, group_id=pre_gid), 0), F.AddImmediate(c.eps), False, 1024, group_id=pre_gid), 0), F.Rsqrt(), False, 1024, group_id=pre_gid), 0)
        inv_b = tp_n.broadcast(inv)
        z_shards = {}
        for r in range(tp_n.count):
            xh = tp_n.own(Streamify(b.graph, tp_n.own(Bufferize(b.graph, x_shards[r], 1, group_id=pre_gid), r), [], 1, group_id=pre_gid), r)
            wr = tp_n.load(weight[r * part:(r + 1) * part].reshape(1, -1).contiguous(), f'norm.{sub}.{r}', r)
            scaled = tp_n.own(BinaryMap(b.graph, xh, inv_b[r], F.Mul(), False, 1024, group_id=pre_gid), r)
            z_shards[r] = tp_n.own(BinaryMap(b.graph, scaled, wr, F.Mul(), False, 1024, group_id=pre_gid), r)
        t.manifest.extend(tp_n.manifest)
        return z_shards
    graph=build(x,cache,pre_mix,w,c,position=position,compressed=compressed,engram=engram,builder=b,attention_override=attention,ffn_override=ffn,row_pack_override=hc_pack if direct_row_pack else None,hc_mix_override=hc_mix,engram_override=engram_fn if engram is not None else None,input_rows_override=load_input_rows if t.count >= 4 else None,norm_override=sharded_norm if t.count > 1 else None,precision_variant=precision_variant)
    for node in graph:
        if node.chiplet_placement is None:t.own(node,0)
    t.finalize_fanout()
    # Renumber group_id strictly in topological DAG order (0, 1, 2, ...) so
    # lowest-phase-first read arbitration and phase scheduling never invert
    # priorities (e.g. pre-attn HC 100..156 blocking behind Q/K/V/O 2..40).
    import heapq
    from collections import defaultdict
    old_gids = {getattr(n, 'group_id', 0) for n in graph}
    adj = defaultdict(set)
    indeg = {g: 0 for g in old_gids}
    for u, v in graph.edges():
        gu = getattr(u, 'group_id', 0)
        gv = getattr(v, 'group_id', 0)
        if gu != gv and gv not in adj[gu]:
            adj[gu].add(gv)
            indeg[gv] += 1
    ready = [g for g, d in indeg.items() if d == 0]
    heapq.heapify(ready)
    topo_order = []
    remaining = set(old_gids)
    while remaining:
        if not ready:
            # Break any residual cross-phase cycle deterministically by lowest indeg, then old_gid.
            pick = min(remaining, key=lambda g: (indeg[g], g))
            heapq.heappush(ready, pick)
        g = heapq.heappop(ready)
        if g not in remaining:
            continue
        remaining.remove(g)
        topo_order.append(g)
        for nxt in adj[g]:
            if nxt in remaining:
                indeg[nxt] -= 1
                if indeg[nxt] == 0:
                    heapq.heappush(ready, nxt)
    gid_map = {old: new for new, old in enumerate(topo_order)}
    for n in graph:
        n.group_id = gid_map[getattr(n, 'group_id', 0)]
    graph.graph['phase_renumber_map'] = gid_map
    graph.graph['precision']=contract(precision_variant)
    graph.graph['spatial_flash']=dict(variant=v,grid_shape=grid_shape,tp=t.count,sp=t.count//head_parallel_degree,hp=head_parallel_degree,ep=1,local_chunks=local_chunks,direct_row_pack=direct_row_pack,audit=t.audit())
    return graph
