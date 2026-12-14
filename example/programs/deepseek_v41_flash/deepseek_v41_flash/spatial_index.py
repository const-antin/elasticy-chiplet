"""Bounded live sparse-index selection; numerical STeP, physical lowering pending.

Only a [2,K] reservoir and [2,B] candidate block survive a scan iteration.
The global ID row is exact Float32 below 2**24, converted to Uint64 before
address generation. Scores are never supplied by host top-k selection.
"""
from math import ceil
import torch
from step_py.ops import (LinearOffChipLoad, RandomOffChipLoad, UnaryMap, BinaryMap, Scan, TakeLast,
                         RepeatStatic, Flatten, RetileStreamify, Accum, Parallelize,
                         Bufferize, Streamify, PromoteOuter, get_stream)
from step_py.utility_ops import MetadataGen,ConsumerContext
from step_py.datatype import Tile,Float32
from step_py.functions import map_fn as F,accum_fn,init_fn


def fold_candidates(graph,candidates,steps,topk,*,group_id=0,own=lambda n:n):
    """Consume [steps] score/ID blocks and return one fixed [2,topk] state.

    Every shard may return invalid slots. Merge shard states with MergeTopK
    before extracting IDs; extraction requires at least topk distinct entries.
    """
    if min(steps,topk)<1:raise ValueError('positive steps/topk required')
    ctr=own(MetadataGen(torch.tensor(steps,dtype=torch.uint64),group_id=group_id));graph.add_node(ctr)
    scan=own(Scan(graph,candidates,ctr,Tile(Float32(),(2,topk)),F.MergeTopK(topk),
                  init_fn.Constant((2,topk),Float32(),-float('inf')),True,False,1024,
                  group_id=group_id,feedback_buffer=True))
    final=own(TakeLast(graph,(scan,0),group_id=group_id))
    return final,dict(scan=scan,temporary_elements=2*topk+2*get_stream(candidates).stream_dtype.shape[1],
                      topk=topk,steps=steps,physical_lowering_verified=False)


def extract_ids(graph,state,*,group_id=0,own=lambda n:n):
    """Fixed K valid runtime address scalars; padding is deliberately rejected."""
    ids=own(UnaryMap(graph,state,F.TopKIdsToU64(),False,1024,group_id=group_id))
    return own(RetileStreamify(graph,ids,split_row=False,group_id=group_id))


def build_streaming_index(graph,queries,head_weights,index_keys,*,topk=512,block_size=32,
                          id_start=0,id_stride=1,group_id=0,fold_group_id=None,own=lambda n:n,
                          candidate_state=None,candidate_block_size=8,new_index_key=None,new_index_id=None,
                          candidate_topk=None,global_key_count=None):
    """One read of each local index-key row, grouped scoring, bounded top-k.

    `queries` and `head_weights` are live streams shaped [H,D] and [H,1].
    Keys are already stored/dequantized FP4 at this boundary; queries must be
    QDQ'd by their producer. Ownership is explicit via `own` supplied by caller.
    No context-wide score row, identity matrix, mask, or ID array is allocated.
    A short final physical block is zero padded, masked using incremental IDs.
    Candidate-reuse filtering is not yet exposed by this component.
    """
    n,d=index_keys.shape
    if block_size<1 or topk<1 or id_start<0 or id_stride<1:raise ValueError('invalid index schedule')
    if id_start+max(n-1,0)*id_stride>=2**24:raise ValueError('global IDs must be <2**24')
    steps=max(1,ceil(n/block_size));h=get_stream(queries).stream_dtype.shape[0]
    def load(x):
        x=x.contiguous();node=own(LinearOffChipLoad(x,(0,),(1,),*x.shape,1,group_id=group_id));graph.add_node(node);return node
    def u(a,f):return own(UnaryMap(graph,a,f,False,1024,group_id=group_id))
    def b(a,c,f):return own(BinaryMap(graph,a,c,f,False,1024,group_id=group_id))
    def repeat(a):return own(Flatten(graph,own(RepeatStatic(graph,a,steps,group_id=group_id)),0,1,group_id=group_id))
    # Materialize a local tap: infer_broadcast intentionally does not split an
    # already-explicit Broadcast output reused by two downstream consumers.
    queries=u(queries,F.MulImmediate(1.0))
    packed=torch.zeros(steps,block_size,d,dtype=index_keys.dtype,device=index_keys.device)
    packed.reshape(-1,d)[:n]=index_keys
    keys=own(LinearOffChipLoad(packed,(1,),(steps,),block_size,d,1,group_id=group_id));graph.add_node(keys)
    # A scalar prefix counter generates offsets; no external ID vector.
    delta=repeat(load(torch.tensor([[float(block_size*id_stride)]])))
    ctr=own(MetadataGen(torch.tensor(steps,dtype=torch.uint64),group_id=group_id));graph.add_node(ctr)
    offsets=own(Scan(graph,delta,ctr,Tile(Float32(),(1,1)),F.Add(),init_fn.Zero((1,1),Float32()),True,False,1024,group_id=group_id,feedback_buffer=True))
    own(ConsumerContext(graph,(offsets,0),group_id=group_id))
    ids=b(repeat(load((torch.arange(block_size)*id_stride+id_start).float()[None,:])),(offsets,1),F.Add())
    # Compute [block_size, H] = keys @ queries.T so head-weight reduction
    # [1, H] @ [block_size, H].T = [1, block_size] also uses Matmul(True) (no transpose).
    scores=b(keys,repeat(queries),F.Matmul(True))
    if new_index_key is not None:
        if new_index_id is None or not 0<=new_index_id<2**24:raise ValueError('live index key needs an exact global ID')
        ids_col=b(repeat(load((torch.arange(block_size)*id_stride+id_start).float()[:,None])),(offsets,1),F.Add())
        target=repeat(load(torch.tensor([[float(new_index_id)]])))
        matches=b(b(ids_col,target,F.Leq()),b(u(ids_col,F.MulImmediate(-1.0)),u(target,F.MulImmediate(-1.0)),F.Leq()),F.Mul())
        live_once=b(new_index_key,queries,F.Matmul(True))
        live=repeat(live_once)
        scores=b(scores,b(live,matches,F.Mul()),F.Add())
    scores=b(scores,repeat(load(torch.zeros(block_size,h))),F.Max())
    scores=b(repeat(head_weights),scores,F.Matmul(True))
    scores=u(scores,F.MulImmediate((h*d)**-.5))
    if candidate_state is not None:
        # Fixed bounded candidate pool, never a context-width membership mask.
        cap=get_stream(candidate_state).stream_dtype.shape[1]
        rt_cs=own(RetileStreamify(graph,candidate_state,split_row=True,filter_mask=False,chunk=1,group_id=group_id))
        rt_cs_shape=get_stream(rt_cs).shape
        fl_cs=own(Flatten(graph,rt_cs,0,len(rt_cs_shape)-1,group_id=group_id)) if len(rt_cs_shape)>1 else rt_cs
        par_cs=own(Parallelize(graph,fl_cs,get_stream(fl_cs).rank,2,group_id=group_id))
        own(ConsumerContext(graph,(par_cs,0),group_id=group_id))
        row1=own(PromoteOuter(graph,(par_cs,1),group_id=group_id))
        cand_scalars=own(RetileStreamify(graph,row1,split_row=False,filter_mask=False,chunk=1,group_id=group_id))
        lower_raw=u(cand_scalars,F.MulImmediate(float(candidate_block_size)))
        lower_rep=own(Streamify(graph,own(Bufferize(graph,lower_raw,1,group_id=group_id)),[],steps,group_id=group_id))
        ids_rep=own(RepeatStatic(graph,ids,cap,group_id=group_id))
        while len(get_stream(lower_rep).shape)<len(get_stream(ids_rep).shape):
            lower_rep=own(PromoteOuter(graph,lower_rep,group_id=group_id))
        upper_rep=u(lower_rep,F.AddImmediate(float(candidate_block_size-1)))
        ge_lower=b(u(ids_rep,F.MulImmediate(-1.0)),u(lower_rep,F.MulImmediate(-1.0)),F.Leq())
        le_upper=b(ids_rep,upper_rep,F.Leq())
        inside=b(ge_lower,le_upper,F.Mul())
        valid_candidates=own(Accum(graph,inside,Tile(Float32(),(1,block_size)),accum_fn.Add(),init_fn.Zero((1,block_size),Float32()),1,False,1024,group_id=group_id))
    else:valid_candidates=None
    fg = group_id if fold_group_id is None else fold_group_id
    def load_f(x):
        x=x.contiguous();node=own(LinearOffChipLoad(x,(0,),(1,),*x.shape,1,group_id=fg));graph.add_node(node);return node
    def u_f(a,f):return own(UnaryMap(graph,a,f,False,1024,group_id=fg))
    def b_f(a,c,f):return own(BinaryMap(graph,a,c,f,False,1024,group_id=fg))
    def repeat_f(a):return own(Flatten(graph,own(RepeatStatic(graph,a,steps,group_id=fg)),0,1,group_id=fg))
    # Lift finite scores and IDs before applying -inf padding to the score row.
    pair=b_f(b_f(repeat_f(load_f(torch.tensor([[1.],[0.]]))),scores,F.Mul()),
           b_f(repeat_f(load_f(torch.tensor([[0.],[1.]]))),ids,F.Mul()),F.Add())
    valid=b_f(ids,repeat_f(load_f(torch.tensor([[float(id_start+(n-1)*id_stride)]]))),F.Leq())
    if valid_candidates is not None:valid=b_f(valid,valid_candidates,F.Mul())
    # Lift the finite validity first; log([valid;ones]) avoids 0*(-inf).
    maskpair=u_f(b_f(b_f(repeat_f(load_f(torch.tensor([[1.],[0.]]))),valid,F.Mul()),
                 repeat_f(load_f(torch.stack([torch.zeros(block_size),torch.ones(block_size)]))),F.Add()),F.Log())
    pair=b_f(pair,maskpair,F.Add())
    candidate_final=None
    if candidate_topk is not None:
        if global_key_count is None or global_key_count<1:raise ValueError('candidate source needs global extent')
        align_unit = max(1, candidate_block_size // id_stride)
        if block_size % align_unit != 0 or candidate_block_size % min(id_stride, candidate_block_size):
            raise ValueError('candidate source tiles must align to one or more global candidate blocks')
        pack_c = block_size // align_unit
        if pack_c > 1 and id_stride != 1:
            raise ValueError('multi-candidate-block packing requires contiguous id_stride == 1')
        cg = fg + 1 if fold_group_id is not None else group_id
        def load_c(x):
            x=x.contiguous();node=own(LinearOffChipLoad(x,(0,),(1,),*x.shape,1,group_id=cg));graph.add_node(node);return node
        def u_c(a,f):return own(UnaryMap(graph,a,f,False,1024,group_id=cg))
        def b_c(a,c,f):return own(BinaryMap(graph,a,c,f,False,1024,group_id=cg))
        def repeat_c(a):return own(Flatten(graph,own(RepeatStatic(graph,a,steps,group_id=cg)),0,1,group_id=cg))
        base_cid=u_c(u_c((offsets,1),F.AddImmediate(float(id_start-id_start%candidate_block_size))),F.MulImmediate(1./candidate_block_size))
        last=repeat_c(load_c(torch.tensor([[float((global_key_count-1)//candidate_block_size)]])))
        def score_bias(factor):
            return u_c(b_c(b_c(repeat_c(load_c(torch.tensor([[1.],[0.]]))),factor,F.Mul()),
                       repeat_c(load_c(torch.tensor([[0.],[1.]]))),F.Add()),F.Log())
        def build_cand_lane(lane_idx):
            if pack_c == 1:
                v_lane = valid
                cid = base_cid
            else:
                m = torch.zeros(1, block_size)
                m[0, lane_idx * candidate_block_size : (lane_idx + 1) * candidate_block_size] = 1.0
                v_lane = b_c(valid, repeat_c(load_c(m)), F.Mul())
                cid = u_c(base_cid, F.AddImmediate(float(lane_idx))) if lane_idx > 0 else base_cid
            maxscore=u_c(b_c(scores,u_c(v_lane,F.Log()),F.Add()),F.RowWiseMax())
            has=u_c(v_lane,F.RowWiseMax())
            safe=b_c(maxscore,repeat_c(load_c(torch.tensor([[-torch.finfo(torch.float32).max]]))),F.Max())
            cp=b_c(b_c(repeat_c(load_c(torch.tensor([[1.],[0.]]))),safe,F.Mul()),
                 b_c(repeat_c(load_c(torch.tensor([[0.],[1.]]))),cid,F.Mul()),F.Add())
            eq=b_c(b_c(cid,last,F.Leq()),b_c(u_c(cid,F.MulImmediate(-1.0)),u_c(last,F.MulImmediate(-1.0)),F.Leq()),F.Mul())
            eq=b_c(eq,has,F.Mul())
            cp=b_c(b_c(cp,score_bias(has),F.Add()),u_c(score_bias(u_c(u_c(eq,F.MulImmediate(-1.0)),F.AddImmediate(1.0))),F.MulImmediate(-1.0)),F.Add())
            cf,_=fold_candidates(graph,cp,steps,candidate_topk,group_id=cg,own=own)
            return cf
        candidate_final = build_cand_lane(0)
        for lane_idx in range(1, pack_c):
            candidate_final = b_c(candidate_final, build_cand_lane(lane_idx), F.MergeTopK(candidate_topk))
    final,info=fold_candidates(graph,pair,steps,topk,group_id=fg,own=own)
    info.update(key_reader=keys,valid_key_elements=n*d,padding_key_elements=(steps*block_size-n)*d,
                candidate_pairs=pair,score_stream=scores,id_stream=ids,candidate_state=candidate_final,
                candidate_id_start=id_start,candidate_id_stride=id_stride,block_size=block_size,
                score_temporary_elements=h*block_size,query_elements=h*d,context_independent=True)
    return final,info


def build_spatial_index(graph,queries,head_weights,index_keys,*,grid_shape,topk=512,
                        block_size=32,domain=1,group_id=0,new_index_key=None,candidate_state=None,
                        candidate_topk=None,candidate_block_size=8):
    """Sequence-sharded live indexer with neighbor-only top-K reduction.

    One local index-key shard per chiplet, strided global IDs. Query projection
    is provided live by the layer; this function does not load/select queries
    or sparse indices on the host. It returns state at chiplet zero.
    """
    import sys
    from pathlib import Path
    sys.path.insert(0,str(Path(__file__).resolve().parent.parent))
    from spatial_common import SpatialTransport, split_tile_all, slice_tile_one
    tr=SpatialTransport(graph,grid_shape,domain,group_id)
    q=tr.broadcast(queries);weights=tr.broadcast(head_weights)
    count=tr.count;partials={};manifest=[]
    fold_gid = (group_id + 1) if group_id == 7 else group_id
    merge_gid = (group_id + 3) if group_id == 7 else group_id

    # Fast sparse Candidate-Reuse path (L24/L28/L32/L36): directly RandomOffChipLoad the
    # `cap` selected candidate blocks (e.g. 2048 / 64 = 32 blocks/chiplet = 256 tiles/chiplet!)
    # instead of streaming all 128k keys with an O(steps * cap) membership scan.
    if (candidate_state is not None and candidate_topk is None and new_index_key is None
            and count > 1 and get_stream(candidate_state).stream_dtype.shape[1] % count == 0):
        cap = get_stream(candidate_state).stream_dtype.shape[1]
        per_chip = cap // count
        rows_g, cols_g = grid_shape
        n_total, d = index_keys.shape
        n_blocks = ceil(n_total / candidate_block_size)
        blocks_t = torch.zeros(n_blocks, candidate_block_size, d, dtype=index_keys.dtype, device=index_keys.device)
        blocks_t.reshape(-1, d)[:n_total] = index_keys
        blocks_flat = blocks_t.reshape(n_blocks * candidate_block_size, d).contiguous()
        cs0 = tr.route(candidate_state, 0) if tr.rank(candidate_state) != 0 else candidate_state
        cids_u64_0 = tr.own(UnaryMap(graph, cs0, F.TopKIdsToU64(cap), False, 1024, group_id=group_id), 0)
        cs_rows = split_tile_all(graph, tr, cs0, split_row=True, chunk=1, rank=0, group_id=group_id)
        tr.own(ConsumerContext(graph, cs_rows[0], group_id=group_id), 0)
        cids_f32_0 = cs_rows[1]
        u64_copies = tr.broadcast(cids_u64_0)
        f32_copies = tr.broadcast(cids_f32_0)
        h_q = get_stream(queries).stream_dtype.shape[0]
        for rank in range(count):
            own = lambda n, rank=rank: tr.own(n, rank)
            uc = slice_tile_one(graph, tr, u64_copies[rank], split_row=False, chunk=per_chip, index=rank, rank=rank, group_id=group_id)
            fc = slice_tile_one(graph, tr, f32_copies[rank], split_row=False, chunk=per_chip, index=rank, rank=rank, group_id=group_id)
            while len(get_stream(uc).shape) < 2:
                uc = own(PromoteOuter(graph, uc, group_id=group_id))
            while len(get_stream(fc).shape) < 2:
                fc = own(PromoteOuter(graph, fc, group_id=group_id))
            ids_s = own(RetileStreamify(graph, uc, split_row=False, group_id=group_id))
            f_s = own(RetileStreamify(graph, fc, split_row=False, filter_mask=False, chunk=1, group_id=group_id))
            keys_r = own(RandomOffChipLoad(graph, blocks_flat, ids_s, candidate_block_size, d, 0, 1, group_id=group_id))
            def _load(x, g=group_id):
                x = x.contiguous(); nd = own(LinearOffChipLoad(x, (0,), (1,), *x.shape, 1, group_id=g)); graph.add_node(nd); return nd
            def _u(a, fn, g=group_id): return own(UnaryMap(graph, a, fn, False, 1024, group_id=g))
            def _b(a, c2, fn, g=group_id, st_from_input=None): return own(BinaryMap(graph, a, c2, fn, False, 1024, group_id=g, st_from_input=st_from_input))
            def _rep(a, g=group_id): return own(Flatten(graph, own(RepeatStatic(graph, a, per_chip, group_id=g)), 0, 1, group_id=g))
            q_tap = _u(q[rank], F.MulImmediate(1.0))
            ids_tok = _b(_u(f_s, F.MulImmediate(float(candidate_block_size))), _rep(_load(torch.arange(candidate_block_size).float()[None, :])), F.Add(), st_from_input=1)
            sc = _b(keys_r, _rep(q_tap), F.Matmul(True), st_from_input=1)
            sc = _b(sc, _rep(_load(torch.zeros(candidate_block_size, h_q))), F.Max())
            sc = _b(_rep(weights[rank]), sc, F.Matmul(True))
            sc = _u(sc, F.MulImmediate((h_q * d) ** -0.5))
            pair = _b(_b(_rep(_load(torch.tensor([[1.], [0.]]), fold_gid), fold_gid), sc, F.Mul(), fold_gid),
                      _b(_rep(_load(torch.tensor([[0.], [1.]]), fold_gid), fold_gid), ids_tok, F.Mul(), fold_gid), F.Add(), fold_gid)
            valid = _b(ids_tok, _rep(_load(torch.tensor([[float(n_total - 1)]]), fold_gid), fold_gid), F.Leq(), fold_gid)
            mp = _u(_b(_b(_rep(_load(torch.tensor([[1.], [0.]]), fold_gid), fold_gid), valid, F.Mul(), fold_gid),
                       _rep(_load(torch.stack([torch.zeros(candidate_block_size), torch.ones(candidate_block_size)]), fold_gid), fold_gid), F.Add(), fold_gid), F.Log(), fold_gid)
            pair = _b(pair, mp, F.Add(), fold_gid)
            fin_r, info_r = fold_candidates(graph, pair, per_chip, topk, group_id=fold_gid, own=own)
            info_r.update(key_reader=keys_r, valid_key_elements=per_chip * candidate_block_size * d,
                          padding_key_elements=0, candidate_pairs=pair, score_stream=sc, id_stream=ids_tok,
                          candidate_state=None, candidate_id_start=0, candidate_id_stride=1,
                          block_size=candidate_block_size, score_temporary_elements=h_q * candidate_block_size,
                          query_elements=h_q * d, context_independent=True)
            partials[rank] = fin_r
            manifest.append(dict(rank=rank, **info_r))
        tr_m = tr.with_phase(merge_gid)
        def merge(left, right, dest, k=topk):
            return tr_m.own(BinaryMap(graph, left, tr_m.route(right, dest), F.MergeTopK(k), False, 1024, group_id=merge_gid), dest)
        def tree_reduce(items, k=topk):
            cur = list(items)
            while len(cur) > 1:
                nxt = []
                for idx_i in range(0, len(cur), 2):
                    if idx_i + 1 < len(cur):
                        r0, s0 = cur[idx_i]; _, s1 = cur[idx_i + 1]
                        nxt.append((r0, merge(s0, s1, r0, k)))
                    else:
                        nxt.append(cur[idx_i])
                cur = nxt
            return cur[0][1]
        roots = [(row * cols_g, tree_reduce([(row * cols_g + col, partials[row * cols_g + col]) for col in range(cols_g)], topk)) for row in range(rows_g)]
        final = tree_reduce(roots, topk)
        return final, dict(final_state=final, candidate_state=None, local=manifest, partials=partials, transport=tr,
                           total_useful_key_elements=cap * candidate_block_size * d,
                           local_key_ownership='candidate_blocks', connections_per_physical_link_limit=20)
    use_contiguous_blocks = (candidate_topk is not None and len(index_keys) >= count * candidate_block_size)
    if candidate_topk is not None:
        if candidate_topk<1:raise ValueError('candidate capacity must be positive')
        if use_contiguous_blocks:
            blocks_per_chip = ceil(ceil(len(index_keys) / candidate_block_size) / count)
            pack_cblocks = 2 if (candidate_block_size == 8 and blocks_per_chip % 2 == 0) else 1
            block_size = candidate_block_size * pack_cblocks
        else:
            block_size = max(1, candidate_block_size // count)
        # Keep fixed capacity even when only a few regions exist; invalid slots
        # remain -inf and are ignored by bounded membership comparisons.

    candidates=tr.broadcast(candidate_state) if candidate_state is not None else {}
    live_owner=None
    if new_index_key is not None:
        if not len(index_keys):raise ValueError('live key requires a reserved final cache slot')
        index_keys=index_keys.clone();index_keys[-1]=0
        if use_contiguous_blocks:
            _bpc = ceil(ceil(len(index_keys) / candidate_block_size) / count)
            live_owner = (len(index_keys) - 1) // (_bpc * candidate_block_size)
        else:
            live_owner = (len(index_keys) - 1) % count
    live = {live_owner: tr.route(new_index_key, live_owner)} if live_owner is not None else {}

    fold_gid = (group_id + 1) if group_id == 7 else group_id
    merge_gid = (group_id + 3) if group_id == 7 else group_id
    if use_contiguous_blocks:
        blocks_per_chip = ceil(ceil(len(index_keys) / candidate_block_size) / count)
        chunk_keys = blocks_per_chip * candidate_block_size
    for rank in range(count):
        if use_contiguous_blocks:
            k_start = rank * chunk_keys
            k_end = min(len(index_keys), k_start + chunk_keys)
            local_keys = index_keys[k_start:k_end]
            id_start_r, id_stride_r = k_start, 1
            owns_live = (live_owner == rank)
        else:
            local_keys = index_keys[rank::count]
            id_start_r, id_stride_r = rank, count
            owns_live = (live_owner == rank)
        final,info=build_streaming_index(graph,q[rank],weights[rank],local_keys,
            topk=topk,block_size=block_size,id_start=id_start_r,id_stride=id_stride_r,group_id=group_id,fold_group_id=fold_gid,
            own=lambda n,rank=rank:tr.own(n,rank),candidate_state=candidates.get(rank),
            new_index_key=live.get(rank),new_index_id=len(index_keys)-1 if owns_live else None,
            candidate_topk=candidate_topk,global_key_count=len(index_keys),candidate_block_size=candidate_block_size)
        if owns_live:
            info['valid_key_elements']-=index_keys.shape[1]
            info['padding_key_elements']+=index_keys.shape[1]
            info['live_key_id']=len(index_keys)-1
        partials[rank]=final;manifest.append(dict(rank=rank,**info))
    # Binary-tree reduction along rows then along column zero (2*log2(N) hops).
    tr_m = tr.with_phase(merge_gid)
    rows,cols=grid_shape
    def merge(left,right,dest,k=topk):
        return tr_m.own(BinaryMap(graph,left,tr_m.route(right,dest),F.MergeTopK(k),False,1024,group_id=merge_gid),dest)
    def tree_reduce(items, k=topk):
        cur = list(items)
        while len(cur) > 1:
            nxt = []
            for i in range(0, len(cur), 2):
                if i + 1 < len(cur):
                    r0, s0 = cur[i]
                    _, s1 = cur[i + 1]
                    nxt.append((r0, merge(s0, s1, r0, k)))
                else:
                    nxt.append(cur[i])
            cur = nxt
        return cur[0][1]
    roots = [(row * cols, tree_reduce([(row * cols + col, partials[row * cols + col]) for col in range(cols)], topk)) for row in range(rows)]
    final = tree_reduce(roots, topk)
    candidate_final=None
    if candidate_topk is not None:
        cparts={m['rank']:m['candidate_state'] for m in manifest}
        croots = [(row * cols, tree_reduce([(row * cols + col, cparts[row * cols + col]) for col in range(cols)], candidate_topk)) for row in range(rows)]
        candidate_final = tree_reduce(croots, candidate_topk)
    return final,dict(final_state=final,candidate_state=candidate_final,local=manifest,partials=partials,transport=tr,
                      total_useful_key_elements=index_keys.numel()-(index_keys.shape[1] if live else 0),
                      local_key_ownership='strided',connections_per_physical_link_limit=20)
