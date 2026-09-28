"""Stream heads through shared operators and bounded phase handoffs.

Batch instances remain explicit. KV projections are evaluated once per KV head,
then replayed for GQA. No implicit hardware tensor-parallel expansion is assumed.
"""
import torch
from math import prod
from probe import mf, infer_broadcast
from phase_support import PhasedStep
from step_py.ops import (LinearOffChipLoad, RepeatStatic, Flatten, Bufferize,
                         Streamify, Accum, Reshape, Parallelize, StaticReassemble, get_stream)
from step_py.datatype import Tile, Float32
from step_py.functions import accum_fn, init_fn


def clip_global_closure(s, value):
    """Match an explicitly flattened consumer without altering tensor axes."""
    rank = get_stream(value).rank
    value = Flatten(s.g, value, rank, rank, group_id=s.phase)
    value.max_rank = rank + 1  # implicit control closure, outside tensor shape
    return value


def build_rolled(c, p, draft, context):
    kv_stages = 2 * int(c.kv_head_groups > 1)
    phase_caps = {2: 1}
    if kv_stages:
        phase_caps[3] = 1
    s = PhasedStep(tensor_parallel=c.tensor_parallel, phase_parallel_caps=phase_caps)
    n, d, e = c.context_length+c.block_length, c.block_length, c.head_dim
    def mm(a, b):
        return s.mm(a, b, True)
    def repeat(x, count):
        return Flatten(s.g, RepeatStatic(s.g, x, count, group_id=s.phase),
                       0, 1, group_id=s.phase)
    def constant(x, count):
        return repeat(s.load(x), count)
    def heads(chunks):
        chunks = list(chunks)
        rows, cols = chunks[0].shape
        return LinearOffChipLoad(torch.cat(chunks, dim=1), stride=(0, 1),
                                 out_shape_tiled=(1, len(chunks)), tile_row=rows,
                                 tile_col=cols, par_dispatch=1, group_id=s.phase)
    def handoff(values, phase, name):
        buffers = {}
        for key, value in values.items():
            buf = Bufferize(s.g, value, rank=1, group_id=s.phase)
            s.g.nodes[buf]['cut_tensor'] = key
            buffers[key] = buf
        s.begin(phase, name)
        return {key: Streamify(s.g, buf, repeat_factor=[], rank=1, group_id=s.phase)
                for key, buf in buffers.items()}
    def norm(x, weight, width):
        mean = s.scale(s.u(mf.RowWiseSum(), s.mul(x, x)), 1/width)
        # A short head row fits the fixed fabric's reduction-path FIFO slack.
        # Materialize wide hidden rows; avoid an unnecessary PMU for each
        # eight-tile published Q/K head row. This threshold is fabric-specific.
        fast = s.materialize(x) if width > 256 else x
        return s.mul(s.mul(fast, s.u(mf.Rsqrt(), s.offset(mean, c.rms_norm_eps))), weight)
    freq = c.rope_theta ** (-torch.arange(0, e, 2, dtype=torch.float64)/e)
    angle = torch.arange(c.position_offset, c.position_offset+n, dtype=torch.float64)[:, None]*freq
    angle = torch.cat([angle, angle], -1)
    cos, sin = angle.cos().float(), angle.sin().float()
    rot = torch.zeros(e, e)
    for j in range(e//2):
        rot[j+e//2, j], rot[j, j+e//2] = -1, 1
    def rope(x, co, si, count, flattened_q=False):
        co, si, rotation = (constant(v, count) for v in (co, si, rot.T))
        if flattened_q:
            co, si, rotation = (clip_global_closure(s, v) for v in (co, si, rotation))
        return s.add(s.mul(x, co), s.mul(mm(x, rotation), si))
    for batch in range(c.batch_size):
        def store(name, value):
            s.store(f'b{batch}.{name}', value)
        s.begin(1, 'input_norm')
        x = s.load(draft[batch])
        a = norm(x, s.load(p['input_norm']), c.hidden_size)
        v = handoff(dict(residual=x, normalized=a), 2, 'kv_projection')
        x, a = v['residual'], v['normalized']
        count = c.kv_heads
        if c.kv_head_groups == 1:
            # Preserve the published graph order for the default and the
            # independently validated Q-only mapping.
            ar = repeat(a, count)
            identity = constant(torch.eye(n), count)
            if c.context_length:
                ctx = constant(context[batch], count)
                ce = constant(torch.eye(n)[:, :c.context_length], count)
                de = constant(torch.eye(n)[:, c.context_length:], count)
            def project(weight):
                dt = mm(weight, ar)
                return s.add(mm(mm(weight, ctx), ce), mm(dt, de)) if c.context_length else dt
            k = mm(identity, project(heads(p['k'].split(e))))
            k = rope(norm(k, constant(p['k_norm'], count), e), cos, sin, count)
            vt = project(heads(p['v'].split(e)))
            store('k0', k)
            store('v0', mm(identity, vt))
            v = handoff(dict(residual=x, normalized=a, keys=k, values=vt),
                        3, 'q_projection')
        else:
            # Split the expensive context/draft projections across physical
            # readers and MMUs. A lane handles strided head indices because
            # StaticReassemble consumes one head from each lane in turn.
            # Reassemble before normalization/RoPE so the original consumers
            # and GQA repetition still see the full eight-head stream.
            def route_head_lanes(value):
                stream = get_stream(value)
                flat = Flatten(s.g, value, 0, stream.rank, group_id=s.phase)
                route = Parallelize(s.g, flat, parallelize_rank=0,
                                    num_consumers=c.kv_head_groups,
                                    group_id=s.phase)
                lanes = []
                for lane in range(c.kv_head_groups):
                    part = (route, lane)
                    for axis in range(stream.rank):
                        chunk = max(1, prod(stream.shape[axis+1:]) // c.kv_head_groups)
                        part = Reshape(s.g, part, chunk_size=chunk,
                                       reshape_rank=0, write_back_mu=False,
                                       group_id=s.phase)
                    lanes.append(part)
                return lanes
            def project_lanes(key):
                parts = []
                # A single packed K or V reader supplies all four MMU lanes.
                # Head-level Parallelize sends one whole logical head to each
                # lane, preserving the original one-reader source traffic.
                weights = route_head_lanes(heads(p[key].split(e)))
                activations = route_head_lanes(repeat(a, count))
                if c.context_length:
                    contexts = route_head_lanes(constant(context[batch], count))
                    selectors_c = route_head_lanes(constant(
                        torch.eye(n)[:, :c.context_length], count))
                    selectors_d = route_head_lanes(constant(
                        torch.eye(n)[:, c.context_length:], count))
                for lane in range(c.kv_head_groups):
                    weight = weights[lane]
                    lane_dt = mm(weight, activations[lane])
                    if c.context_length:
                        lane_dt = s.add(mm(mm(weight, contexts[lane]),
                                           selectors_c[lane]),
                                        mm(lane_dt, selectors_d[lane]))
                    parts.append(lane_dt)
                s.g.graph['tensor_parallel_gemms'].append(dict(
                    phase=s.phase, m=n, n=c.kv_width, k=c.hidden_size,
                    requested=c.kv_head_groups, degree=c.kv_head_groups,
                    partition=f'{key}_head_groups',
                    compute_node_ids=[node.instance_id for node in parts]))
                flat = [Flatten(s.g, part, 0, get_stream(part).rank,
                                group_id=s.phase) for part in parts]
                merged = StaticReassemble(s.g, flat, merge_rank=0,
                                          group_id=s.phase)
                for axis in range(2):
                    shape = (1, 1, count)
                    merged = Reshape(s.g, merged,
                                     chunk_size=prod(shape[axis+1:]),
                                     reshape_rank=0, write_back_mu=False,
                                     group_id=s.phase)
                return merged
            projected_k = project_lanes('k')
            # Four head lanes already occupy all sixteen phase MMUs. Carry
            # their 640-tile raw K result to the V phase; postprocessing of
            # both projections runs after their MMU-heavy phases.
            v = handoff(dict(residual=x, normalized=a, raw_keys=projected_k),
                        3, 'v_projection')
            x, a, projected_k = (v[key] for key in
                                 ('residual', 'normalized', 'raw_keys'))
            vt = project_lanes('v')
            v = handoff(dict(residual=x, normalized=a,
                             raw_keys=projected_k, values=vt),
                        4, 'kv_postprocess')
            x, a, projected_k, vt = (v[key] for key in
                                   ('residual', 'normalized', 'raw_keys', 'values'))
            identity = constant(torch.eye(n), count)
            k = mm(identity, projected_k)
            k = rope(norm(k, constant(p['k_norm'], count), e),
                     cos, sin, count)
            store('k0', k)
            store('v0', mm(identity, vt))
            v = handoff(dict(residual=x, normalized=a, keys=k, values=vt),
                        5, 'q_projection')
        x, a, k, vt = (v[key] for key in ('residual', 'normalized', 'keys', 'values'))
        if c.q_head_groups == 1:
            q = mm(repeat(a, c.query_heads), heads(p['q'].split(e)))
            flattened_q = s.g.graph['tensor_parallel_gemms'][-1]['degree'] > 1
        else:
            # Head rows are independent. Interleave head indices across
            # sources because StaticReassemble consumes one tile from each
            # lane in turn; switch_cycles describes latency, not chunk size.
            # Every source holds its own prepacked contiguous host tensor.
            # Each group outputs only (block_length/16)*(heads_per_group*e/16)
            # physical tiles (64 for the selected published Q4 program).
            group_heads = c.query_heads // c.q_head_groups
            weight_heads = list(p['q'].split(e))
            q_parts = []
            for lane in range(c.q_head_groups):
                weight = heads(weight_heads[lane::c.q_head_groups])
                q_parts.append(s.b(mf.Matmul(True), repeat(a, group_heads), weight))
            s.g.graph['tensor_parallel_gemms'].append(dict(
                phase=s.phase, m=d, n=c.query_width, k=c.hidden_size,
                requested=c.q_head_groups, degree=c.q_head_groups,
                partition='q_head_groups',
                compute_node_ids=[node.instance_id for node in q_parts]))
            flattened = [Flatten(s.g, part, 0, get_stream(part).rank,
                                 group_id=s.phase) for part in q_parts]
            q = StaticReassemble(s.g, flattened, merge_rank=0,
                                 group_id=s.phase)
            target_shape = (1, 1, c.query_heads)
            for axis in range(len(target_shape)-1):
                q = Reshape(s.g, q, chunk_size=prod(target_shape[axis+1:]),
                            reshape_rank=0, write_back_mu=False,
                            group_id=s.phase)
            # StaticReassemble restores the final outer closure; Reshape
            # rebuilds the frontend shape. Preserve closure on Q constants.
            flattened_q = False
        q_norm = constant(p['q_norm'], c.query_heads)
        if flattened_q:
            q_norm = clip_global_closure(s, q_norm)
        q = rope(norm(q, q_norm, e), cos[-d:], sin[-d:], c.query_heads,
                 flattened_q=flattened_q)
        store('q0', q)
        v = handoff(dict(residual=x, queries=q, keys=k, values=vt),
                    4+kv_stages, 'attention')
        x, q, k, vt = (v[key] for key in ('residual', 'queries', 'keys', 'values'))
        groups = c.query_heads//c.kv_heads
        kr, vr = repeat(k, groups), repeat(vt, groups)
        if c.attention_weight_groups == 1:
            # Preserve the published reader and node construction order.
            ow = heads(p['o'].split(e, dim=1))
        lanes = c.attention_parallel
        def split_heads(value):
            flat = Flatten(s.g, value, 0, get_stream(value).rank, group_id=s.phase)
            route = Parallelize(s.g, flat, parallelize_rank=0,
                                num_consumers=lanes, group_id=s.phase)
            result = []
            for lane in range(lanes):
                part = (route, lane)
                shape = get_stream(value).shape
                for axis in range(get_stream(value).rank):
                    chunk = prod(shape[axis+1:]) // lanes
                    part = Reshape(s.g, part, chunk_size=max(1, chunk), reshape_rank=0,
                                   write_back_mu=False, group_id=s.phase)
                result.append(part)
            return result
        if lanes == 1:
            qs, ks, vs, os = [q], [kr], [vr], [ow]
        else:
            if c.attention_weight_groups == 1:
                qs, ks, vs, os = map(split_heads, (q, kr, vr, ow))
            else:
                qs, ks, vs = map(split_heads, (q, kr, vr))
                # Parallelize sends consecutive heads round-robin to lanes.
                # Each reader therefore stores its lane's strided heads in
                # local order and exposes the same (1, 1, heads/lanes) shape.
                # split_heads clips the extra global closure when flattening;
                # align only these replacement readers to that operand contract.
                weights = list(p['o'].split(e, dim=1))
                os = [clip_global_closure(s, heads(weights[lane::lanes]))
                      for lane in range(lanes)]
        probabilities, partials = [], []
        for qh, kh, vh, oh in zip(qs, ks, vs, os):
            probs = s.softmax(s.scale(mm(qh, kh), e**-.5))
            probabilities.append(probs)
            per_head = mm(mm(probs, vh), oh)
            projected = Accum(s.g, per_head, Tile(shape=(d, c.hidden_size), tile_dtype=Float32()),
                              accum_fn.Add(), init_fn.Zero(shape=(d, c.hidden_size), dtype=Float32()),
                              accum_rank=1, write_back_mu=False, compute_bw=256, group_id=s.phase)
            partials.append(Reshape(s.g, projected, chunk_size=1, reshape_rank=0,
                                    write_back_mu=False, group_id=s.phase))
        if lanes == 1:
            store('probabilities0', probabilities[0])
        else:
            flat = [Flatten(s.g, value, 0, get_stream(value).rank, group_id=s.phase)
                    for value in probabilities]
            merged = StaticReassemble(s.g, flat, merge_rank=0, group_id=s.phase)
            shape = get_stream(q).shape
            for axis in range(get_stream(q).rank):
                merged = Reshape(s.g, merged, chunk_size=prod(shape[axis+1:]), reshape_rank=0,
                                 write_back_mu=False, group_id=s.phase)
            store('probabilities0', merged)
        projected = partials[0]
        for partial in partials[1:]:
            projected = s.add(projected, partial)
        store('attention', projected)
        flattened_attention = lanes > 1 or flattened_q
        if flattened_attention:
            x = clip_global_closure(s, x)
        residual = handoff(dict(residual=s.add(x, projected)),
                           5+kv_stages, 'mlp')['residual']
        post_weight = s.load(p['post_norm'])
        if flattened_attention:
            post_weight = clip_global_closure(s, post_weight)
        post = norm(residual, post_weight, c.hidden_size)
        store('post_norm', post)
        if c.schedule == 'rolled-staged':
            v = handoff(dict(residual=residual, post=post),
                        6+kv_stages, 'mlp_gate_up')
            residual, post = v['residual'], v['post']
        if c.mlp_partition == 'intermediate':
            width = c.intermediate_size // c.tensor_parallel
            values = dict(residual=residual)
            def lane_mm(a, b, lane):
                if flattened_attention:
                    b = clip_global_closure(s, b)
                node = s.b(mf.Matmul(True), a, b)
                s.g.nodes[node]['tensor_parallel_lane'] = lane
                sa, sb = get_stream(a), get_stream(b)
                s.g.graph['tensor_parallel_gemms'].append(dict(
                    phase=s.phase, m=sa.stream_dtype.shape[0], n=sb.stream_dtype.shape[0],
                    k=sa.stream_dtype.shape[1], requested=c.tensor_parallel,
                    degree=1, partition='intermediate', lane=lane,
                    compute_node_ids=[node.instance_id]))
                return node
            for lane in range(c.tensor_parallel):
                lo, hi = lane*width, (lane+1)*width
                local = s.materialize(post)
                gate = lane_mm(local, s.load(p['gate'][lo:hi]), lane)
                up = lane_mm(local, s.load(p['up'][lo:hi]), lane)
                values[f'activation{lane}'] = s.mul(s.u(mf.Silu(), gate), up)
            values = handoff(values, 7+kv_stages, 'mlp_down')
            residual = values['residual']
            partials = [lane_mm(values[f'activation{lane}'],
                               s.load(p['down'][:, lane*width:(lane+1)*width]), lane)
                        for lane in range(c.tensor_parallel)]
            while len(partials) > 1:
                partials = [s.add(partials[i], partials[i+1]) if i+1 < len(partials)
                            else partials[i] for i in range(0, len(partials), 2)]
            mlp = partials[0]
        else:
            activated = s.mul(s.u(mf.Silu(), mm(post, s.load(p['gate']))),
                              mm(post, s.load(p['up'])))
            if c.schedule == 'rolled-staged':
                # Published cut: 16x9728 bf16 plus 16x2560 residual = 384 KiB.
                v = handoff(dict(residual=residual, activated=activated),
                            7+kv_stages, 'mlp_down')
                residual, activated = v['residual'], v['activated']
            mlp = mm(activated, s.load(p['down']))
        store('mlp', mlp)
        # The skip branch must hold the whole hidden row until the MLP's first
        # output tile, which depends on all of it; FIFO slack alone deadlocks.
        store('output', s.add(s.materialize(residual), mlp))
    return infer_broadcast(s.g)
