"""One GPT-OSS-120B decode block expressed with existing STeP primitives.

Uses the Qwen layer's explicit routing-fixture interface and Llama-style GQA
(K/V loaded once per KV head, fanned out to its query heads). No opaque model
operators are used. The legacy top-k mode is a host boundary: selected_experts must
come from this input's router logits; probabilities are computed in the graph.
All arithmetic/weight storage here is FP32, not MXFP4 checkpoint decoding.
Architecture: https://github.com/openai/gpt-oss/blob/main/gpt_oss/torch/model.py
Config: https://huggingface.co/openai/gpt-oss-120b/blob/main/config.json
"""
from dataclasses import dataclass
import math

import torch
import torch.nn.functional as F
from networkx import MultiDiGraph

from step_py.ops import LinearOffChipLoad, BinaryMap, UnaryMap, OffChipStore, Bufferize, Streamify
from step_py.functions import map_fn


@dataclass(frozen=True)
class GPTOSSConfig:
    hidden_size: int = 2880
    intermediate_size: int = 2880
    num_attention_heads: int = 64
    num_key_value_heads: int = 8
    head_dim: int = 64
    num_experts: int = 128
    experts_per_token: int = 4
    sliding_window: int = 128
    rms_norm_eps: float = 1e-5
    swiglu_limit: float = 7.0
    swiglu_alpha: float = 1.702
    rope_theta: float = 150000.0
    initial_context_length: int = 4096
    rope_scaling_factor: float = 32.0
    rope_ntk_alpha: float = 1.0
    rope_ntk_beta: float = 32.0

    def __post_init__(self):
        for name in ('hidden_size', 'intermediate_size', 'num_attention_heads',
                     'num_key_value_heads', 'head_dim', 'num_experts',
                     'experts_per_token', 'sliding_window'):
            if getattr(self, name) < 1:
                raise ValueError(f'{name} must be positive')
        if self.num_attention_heads % self.num_key_value_heads or self.head_dim % 2:
            raise ValueError('GQA heads must divide evenly and head_dim must be even')
        if self.experts_per_token > self.num_experts:
            raise ValueError('experts_per_token exceeds num_experts')

    @property
    def query_width(self):
        return self.num_attention_heads * self.head_dim

    @property
    def kv_width(self):
        return self.num_key_value_heads * self.head_dim


def weight_shapes(c):
    """OpenAI reference implementation names, for a single unsharded block."""
    h, f, e = c.hidden_size, c.intermediate_size, c.num_experts
    return {
        'attn.norm.scale': (h,),
        'attn.qkv.weight': (c.query_width + 2*c.kv_width, h),
        'attn.qkv.bias': (c.query_width + 2*c.kv_width,),
        'attn.out.weight': (h, c.query_width),
        'attn.out.bias': (h,),
        'attn.sinks': (c.num_attention_heads,),
        'mlp.norm.scale': (h,),
        'mlp.gate.weight': (e, h),
        'mlp.gate.bias': (e,),
        'mlp.mlp1_weight': (e, 2*f, h),
        'mlp.mlp1_bias': (e, 2*f),
        'mlp.mlp2_weight': (e, h, f),
        'mlp.mlp2_bias': (e, h),
    }


def synthetic_weights(c=GPTOSSConfig(), *, seed=0, device='meta'):
    """Meta defaults allow full model shape checking without allocating weights."""
    generator = torch.Generator().manual_seed(seed)
    result = {}
    for name, shape in weight_shapes(c).items():
        if device == 'meta':
            result[name] = torch.empty(shape, device='meta')
        elif name.endswith('norm.scale'):
            result[name] = torch.ones(shape, device=device)
        else:
            scale = .15 if 'weight' in name else .05
            result[name] = torch.randn(shape, generator=generator).to(device) * scale
    return result


def rotary_values(c, position, *, device='cpu'):
    """GPT-OSS YaRN, including its concentration multiplier on cos and sin."""
    freq = c.rope_theta ** (torch.arange(0, c.head_dim, 2, dtype=torch.float32,
                                       device=device) / c.head_dim)
    concentration = 1.0
    if c.rope_scaling_factor > 1:
        half = c.head_dim / 2
        low = half * math.log(c.initial_context_length/(c.rope_ntk_beta*2*math.pi))/math.log(c.rope_theta)
        high = half * math.log(c.initial_context_length/(c.rope_ntk_alpha*2*math.pi))/math.log(c.rope_theta)
        if not 0 < low < high < half-1:
            raise ValueError('YaRN parameters incompatible with head_dim; use scaling=1 for tiny tests')
        mask = 1 - ((torch.arange(half, device=device)-low)/(high-low)).clamp(0, 1)
        inv = (1-mask)/(c.rope_scaling_factor*freq) + mask/freq
        concentration = 1 + .1*math.log(c.rope_scaling_factor)
    else:
        inv = 1/freq
    angles = position*inv
    return (angles.cos()*concentration).reshape(1, -1), (angles.sin()*concentration).reshape(1, -1)


def reference_layer(x, k_cache, v_cache, weights, c=GPTOSSConfig(), *, layer_index=0,
                    position=None):
    """Independent eager oracle; caches contain already-rotated *past* keys.

    Cache shape [past, KV heads, head_dim], x shape [1, hidden_size]. An empty
    cache is allowed. position is absolute and defaults to number of past tokens.
    """
    w = weights
    past = k_cache.shape[0]
    position = past if position is None else position
    def norm(t, name):
        return F.rms_norm(t, (c.hidden_size,), w[name], c.rms_norm_eps)
    n = norm(x, 'attn.norm.scale')
    qkv = F.linear(n, w['attn.qkv.weight'], w['attn.qkv.bias'])
    q, k, v = torch.split(qkv, (c.query_width, c.kv_width, c.kv_width), -1)
    q = q.reshape(c.num_attention_heads, c.head_dim)
    k = k.reshape(1, c.num_key_value_heads, c.head_dim)
    v = v.reshape_as(k)
    cos, sin = rotary_values(c, position, device=x.device)
    def rotate(t):
        a, b = t.chunk(2, -1)
        return torch.cat((a*cos-b*sin, b*cos+a*sin), -1)
    q, k = rotate(q), rotate(k)
    lo = max(0, past+1-c.sliding_window) if layer_index % 2 == 0 else 0
    keys = torch.cat((k_cache[lo:], k), 0).transpose(0, 1)
    values = torch.cat((v_cache[lo:], v), 0).transpose(0, 1)
    repeat = c.num_attention_heads//c.num_key_value_heads
    keys, values = [t.repeat_interleave(repeat, 0) for t in (keys, values)]
    scores = torch.einsum('hd,hsd->hs', q, keys) / math.sqrt(c.head_dim)
    probs = torch.cat((scores, w['attn.sinks'][:, None]), -1).softmax(-1)[:, :-1]
    attended = torch.einsum('hs,hsd->hd', probs, values).reshape(1, c.query_width)
    residual = x + F.linear(attended, w['attn.out.weight'], w['attn.out.bias'])
    normalized = norm(residual, 'mlp.norm.scale')
    logits = F.linear(normalized, w['mlp.gate.weight'], w['mlp.gate.bias'])
    selected = torch.topk(logits, c.experts_per_token, dim=-1)
    routing = selected.values.softmax(-1)
    expert_outputs = []
    for e in selected.indices[0].tolist():
        z = F.linear(normalized, w['mlp.mlp1_weight'][e], w['mlp.mlp1_bias'][e])
        gate = z[:, ::2].clamp(max=c.swiglu_limit)
        linear = z[:, 1::2].clamp(-c.swiglu_limit, c.swiglu_limit)
        hidden = gate * torch.sigmoid(c.swiglu_alpha*gate) * (linear+1)
        expert_outputs.append(F.linear(hidden, w['mlp.mlp2_weight'][e], w['mlp.mlp2_bias'][e]))
    output = residual + (torch.stack(expert_outputs, 1)*routing[..., None]).sum(1)
    return dict(output=output, router_logits=logits, selected_experts=selected.indices[0],
                routing_weights=routing, residual=residual, normalized=normalized,
                current_k=k, current_v=v)


@dataclass
class LayerGraph:
    graph: MultiDiGraph
    output: object
    router_logits: object
    routing_weights: object
    residual: object
    normalized: object
    current_k: list
    current_v: list
    selected_experts: tuple
    manifest: list
    expert_kernel: object = None

    def traffic_bytes(self):
        """Exact external stream bytes for this FP32 graph, not peak SRAM."""
        from collections import Counter
        result = Counter()
        for entry in self.manifest:
            result[entry['category']] += entry['bytes']
        return dict(result)


def build_layer(x, k_cache, v_cache, weights, selected_experts, c=GPTOSSConfig(), *,
                layer_index=0, position=None, store_prefix=None, cache_tile_multiple=1,
                store_routing_weights=True, tensor_parallel=None, expert_parallel=None,
                shard_tile_multiple=1, chiplet_domain=0, buffer_reconvergence=True,
                attention_grid_shape=None, attention_local_chunks=1, attention_tile_tokens=16,
                head_parallel_degree=1, sequence_parallel_degree=None,
                balanced_output_reduction=True, attention_feedback_buffer=False, runtime_expert_indices=False,
                live_topk=False, topk_mock_file=None,
                reduction_topology="tree", neighbor_collectives=False, batch_local_projections=False,
                overlap_attention_merge=False):
    """Build a trace-specialized BS=1 decode graph with existing STeP operators.

    selected_experts is the legacy host top-k boundary. With live_topk=True,
    router scores drive selection and this fixture does not control dispatch.
    The optional topk_mock_file retains that dependency and timing but replaces
    the selection mask for synthetic-payload simulation; it is not numerical routing.
    The caller MUST check it against emitted router_logits (see runner/tests).
    runtime_expert_indices writes those IDs as scalar metadata; fixed-shape
    random readers address all-expert TP-shard tensors at runtime. Replacing
    the index files changes both expert weights and selected live logits.
    The current Bluesim trigger lowering validates control/timing only.
    Store current K/V separately; there is no full-cache rewrite. For a windowed
    layer only the latest window-1 past vectors are read. Meta tensors supported
    for shape/traffic analysis; numerical serialization requires real tensors.
    cache_tile_multiple optionally rounds past-KV reads up and masks padding;
    these physical bytes are included in the manifest. Disabling the optional
    routing-weight debug store leaves router logits available for top-k checks.
    Explicit tensor_parallel/expert_parallel selects reusable expert-wave
    pipelines; both None retain the original unsharded graph for comparison.
    Rank placement is logical ownership, not a physical chiplet assignment.
    Reduction and residual bypasses use explicit on-chip PMU row buffers so
    their backpressure cannot prevent the dependent reduction from finishing.
    buffer_reconvergence=False retains the unbuffered graph for comparison.
    attention_grid_shape selects streaming, sequence-sharded FlashDecode;
    attention_local_chunks independently controls interleaved local scan states.
    None retains the legacy materialized backend for comparison.
    reduction_topology="linear" selects row/column neighbor chains for attention,
    head-output summation and expert TP; EP combination retains its existing tree.
    """
    if reduction_topology not in ("tree", "linear"):
        raise ValueError("reduction_topology must be tree or linear")
    if attention_grid_shape is None and sequence_parallel_degree is not None:
        from step_py.ops import balanced_chiplet_grid
        attention_grid_shape=balanced_chiplet_grid(head_parallel_degree*sequence_parallel_degree)
    batch = x.shape[0]
    if x.ndim != 2 or x.shape[1] != c.hidden_size or batch not in (1,2,4,8,16):
        raise ValueError('expected [batch, hidden], batch in 1/2/4/8/16')
    if k_cache.shape != v_cache.shape or k_cache.ndim != 4 or k_cache.shape[0] != batch or tuple(k_cache.shape[2:]) != (c.num_key_value_heads,c.head_dim):
        raise ValueError('independent caches must be [batch,past,KV,dim]')
    if attention_grid_shape is None or batch_local_projections or not live_topk:
        raise ValueError('batched experiment requires spatial attention, separate projections, and live top-k')
    if reduction_topology != 'linear':
        raise ValueError('batched experiment requires neighbor linear reductions')
    for name, shape in weight_shapes(c).items():
        if name not in weights or tuple(weights[name].shape) != shape:
            raise ValueError(f'invalid weight shape for {name}, expected {shape}')
    batch_selected = [tuple(map(int, row)) for row in selected_experts]
    if len(batch_selected) != batch: raise ValueError('one top-k fixture per request')
    selected = batch_selected[0]
    if len(selected) != c.experts_per_token or len(set(selected)) != len(selected) or any(e < 0 or e >= c.num_experts for e in selected):
        raise ValueError('selected_experts must contain exactly top-k distinct valid indices')
    if not isinstance(cache_tile_multiple, int) or cache_tile_multiple < 1:
        raise ValueError('cache_tile_multiple must be a positive integer')
    if layer_index < 0:
        raise ValueError('layer_index must be nonnegative')
    past = k_cache.shape[1]
    position = past if position is None else position
    if position < past:
        raise ValueError('position cannot precede cached past tokens')
    graph, manifest = MultiDiGraph(), []
    phase_group = 0
    bypass_buffers = []
    def hold(a, role):
        if buffer_reconvergence and role.startswith('routing.'):
            from step_py.ops import RepeatStatic,Flatten
            row=RepeatStatic(graph,a,1,group_id=a.group_id)
            held=Bufferize(graph,row,1,group_id=a.group_id)
            replay=Streamify(graph,held,[],1,group_id=a.group_id)
            out=Flatten(graph,replay,0,1,group_id=a.group_id)
            bypass_buffers.append(dict(node_id=held.instance_id,replay_id=replay.instance_id,role=role,scope='one request'))
            return out
        # Routing top-k fits in one physical tile when hardware tiling is
        # requested. Its reduction does not need a streaming-row bypass.
        single_tile_routing = role.startswith('routing.') and c.experts_per_token <= shard_tile_multiple
        if not buffer_reconvergence or single_tile_routing:
            return a
        # One decode row is a complete buffered chunk. Streamify replays it
        # once, preserving dtype/shape and using the ordinary PMU token loop.
        node = Bufferize(graph, a, 1, group_id=a.group_id)
        replay = Streamify(graph, node, [], 1, group_id=a.group_id)
        bypass_buffers.append(dict(node_id=node.instance_id, replay_id=replay.instance_id, role=role))
        return replay
    def load(value, name, category='weights'):
        if value.ndim == 1:
            value = value.reshape(1, -1)
        value = value.contiguous()
        node = LinearOffChipLoad(value, (0,), (1,), *value.shape, 1, group_id=phase_group)
        graph.add_node(node)
        manifest.append(dict(name=name, category=category, elements=value.numel(),
                             bytes=int(node.off_chip_traffic()), node_id=node.instance_id))
        return node
    def unary(a, fn):
        return UnaryMap(graph, a, fn, False, 1024, group_id=phase_group)
    def binary(a, b, fn):
        return BinaryMap(graph, a, b, fn, False, 1024, group_id=phase_group)
    def add(a, b): return binary(a, b, map_fn.Add())
    def mul(a, b): return binary(a, b, map_fn.Mul())
    def scale(a, factor): return unary(a, map_fn.MulImmediate(float(factor)))
    def linear(a, weight, bias, name):
        out = binary(a, load(weight, name+'.weight'), map_fn.Matmul(True))
        return add(out, load(bias, name+'.bias')) if bias is not None else out
    def norm(a, weight, name):
        square = mul(a, a)
        mean = scale(unary(square, map_fn.RowWiseSum()), 1/c.hidden_size)
        inverse = unary(unary(mean, map_fn.AddImmediate(c.rms_norm_eps)), map_fn.Rsqrt())
        return mul(mul(hold(a, name+'.reduction_bypass'), inverse), load(weight, name))
    def clamp_max(a, limit):
        # min(a, limit) = -max(-a, -limit); all operations already lower in STeP.
        return scale(binary(scale(a, -1), load(torch.tensor([[-limit]]), 'clamp', 'constants'), map_fn.Max()), -1)
    def store(a, name, category):
        node = OffChipStore(graph, a, 1, store_file_name=name,
            group_id=a.group_id if batch_local_projections and category=='kv_write' else phase_group)
        if neighbor_collectives and category == 'kv_write':
            owner=a.chiplet_placement
            rows,cols=owner.grid_shape
            if cols>1:
                destination=owner.shard+(1 if owner.shard%cols<cols-1 else -1)
                node.on_chiplet(domain=owner.domain,shard=destination,grid_shape=owner.grid_shape)

        manifest.append(dict(name=name, category=category, elements=int(node.off_chip_traffic())//4,
                             bytes=int(node.off_chip_traffic()), node_id=node.instance_id))
    def split_batch(node):
        from step_py.ops import RetileStreamify, Flatten, Parallelize, PromoteOuter
        gid=node.group_id
        stream=RetileStreamify(graph,node,split_row=True,group_id=gid)
        stream=Flatten(graph,stream,0,1,group_id=gid)
        def split(src,n):
            if n==1:return [PromoteOuter(graph,src,group_id=gid)]
            p=Parallelize(graph,src,0,2,group_id=gid)
            even,odd=split((p,0),n//2),split((p,1),n//2)
            return [v for pair in zip(even,odd) for v in pair]
        before=set(graph)
        out=split(stream,batch)
        owner=node.chiplet_placement
        if owner is not None:
            for n in (set(graph)-before)|{stream,stream.input if hasattr(stream,'input') else stream}:
                if hasattr(n,'on_chiplet'):n.on_chiplet(domain=owner.domain,shard=owner.shard,grid_shape=owner.grid_shape)
        return out
    def join_batch(nodes,group):
        # Concatenate in request order, then assemble a B-row matrix.
        from step_py.ops import StaticReassemble, Flatten, Accum, PromoteOuter
        from step_py.datatype import Tile,Float32
        from step_py.functions import accum_fn,init_fn
        def combine(items):
            if len(items)==1:return items[0]
            return StaticReassemble(graph,[combine(items[::2]),combine(items[1::2])],1,group_id=group)
        joined=combine(nodes)
        flat=PromoteOuter(graph,Flatten(graph,joined,0,1,group_id=group),group_id=group)
        width=nodes[0].stream.stream_dtype.shape[1]
        packed=Accum(graph,flat,Tile(Float32(),(batch,width)),accum_fn.RetileRow(),
            init_fn.Empty((0,width),Float32()),1,False,1024,group_id=group)
        return PromoteOuter(graph,packed,group_id=group)
    source = load(x, 'input', 'activation_read')
    normalized = norm(source, weights['attn.norm.scale'], 'attn.norm.scale')
    cos, sin = rotary_values(c, position)
    rotation = torch.cat((torch.cat((torch.diag(cos[0]), torch.diag(sin[0])), 1),
                          torch.cat((-torch.diag(sin[0]), torch.diag(cos[0])), 1)), 0)
    # Use explicit transposed RHS storage so shared operands need no
    # compiler transpose propagation across their multiple consumers.
    rotation = load(rotation.T, 'rope.rotation', 'constants')
    d = c.head_dim
    def own_projection(nodes, head):
        if attention_grid_shape is None:
            return
        count = attention_grid_shape[0] * attention_grid_shape[1]
        hp = head_parallel_degree
        sp = sequence_parallel_degree or count // hp
        # Keep GQA head families in the attention ownership domain while
        # distributing their projection engines along its sequence axis.
        heads_per_partition = c.num_attention_heads // hp
        partition, local_head = divmod(head, heads_per_partition)
        shard = partition * sp + local_head % sp
        for node in nodes:
            node.on_chiplet(domain=chiplet_domain+1, shard=shard,
                            grid_shape=attention_grid_shape)
    # Shared normalization/rotary operands start on one grid chiplet;
    # receiver-side chains distribute them to the owned projection branches.
    own_projection(list(graph), 0)
    # Fixed local head streams reuse one projection pipeline per owner/type.
    # This changes scheduling only; every weight is still read once.
    projection_cache = {}
    query_batches = {}
    def projection_rank(head):
        count = attention_grid_shape[0] * attention_grid_shape[1]
        sp = sequence_parallel_degree or count // head_parallel_degree
        partition, local_head = divmod(head, c.num_attention_heads // head_parallel_degree)
        return partition * sp + local_head % sp
    def stream_weight(value, name):
        node = LinearOffChipLoad(value.contiguous(), (1,), (value.shape[0],) ,
            value.shape[-2],value.shape[-1],1,group_id=phase_group)
        graph.add_node(node)
        manifest.append(dict(name=name,category='weights',elements=value.numel(),
            bytes=int(node.off_chip_traffic()),node_id=node.instance_id))
        return node
    def build_projection_batch(kind):
        from step_py.ops import RepeatStatic, Flatten, Parallelize, PromoteOuter
        if attention_grid_shape is None:
            raise ValueError('local projection batching requires spatial attention')
        count = c.num_attention_heads if kind == 'q' else c.num_key_value_heads
        base = {'q':0,'k':c.query_width,'v':c.query_width+c.kv_width}[kind]
        owners = {}
        for i in range(count):
            head = i if kind == 'q' else i*(c.num_attention_heads//c.num_key_value_heads)
            owner=projection_rank(head)
            if kind=='q':
                sp=sequence_parallel_degree or (attention_grid_shape[0]*attention_grid_shape[1]//head_parallel_degree)
                owner=(head//(c.num_attention_heads//head_parallel_degree))*sp
            owners.setdefault(owner,[]).append((i,head))
        for rank, entries in owners.items():
            before=set(graph);n=len(entries)
            w=torch.stack([weights['attn.qkv.weight'][base+i*d:base+(i+1)*d] for i,_ in entries])
            b=torch.stack([weights['attn.qkv.bias'][base+i*d:base+(i+1)*d].reshape(1,d) for i,_ in entries])
            x=RepeatStatic(graph,Flatten(graph,normalized,0,1,group_id=phase_group),n,group_id=phase_group)
            y=add(binary(x,stream_weight(w,f'attn.{kind}.owner{rank}.weight'),map_fn.Matmul(True)),
                  stream_weight(b,f'attn.{kind}.owner{rank}.bias'))
            if kind!='v':
                rot=RepeatStatic(graph,Flatten(graph,rotation,0,1,group_id=phase_group),n,group_id=phase_group)
                y=binary(y,rot,map_fn.Matmul(True))
            # Finish the projection into bounded local storage before the
            # next phase assembles query matrices. Store at most one local
            # head batch; its size does not depend on the KV context length.
            held=Bufferize(graph,y,1,group_id=phase_group)
            replay=Streamify(graph,held,[],1,group_id=1)
            if kind=='q':
                query_batches[rank//sp]=replay
                representative=(rank//sp)*(c.num_attention_heads//head_parallel_degree)
                own_projection((n for n in graph if n not in before),representative)
                continue
            flat=Flatten(graph,replay,0,1,group_id=1)
            def split(source, items):
                if len(items)==1:
                    # Return a node, preserving the ordinary [1,1] head stream.
                    leaf=PromoteOuter(graph,source,group_id=1)
                    projection_cache[base+items[0][0]*d]=leaf
                    return
                factor=2 if len(items)%2==0 else 3
                if len(items)%factor:raise ValueError('head batch must factor into 2 and 3')
                node=Parallelize(graph,source,0,factor,group_id=1)
                for j in range(factor):split((node,j),items[j::factor])
            split(flat,entries)
            own_projection((n for n in graph if n not in before),entries[0][1])
    def project_head(offset, rotary, name):
        if batch_local_projections:
            if offset not in projection_cache:
                build_projection_batch('q' if offset<c.query_width else ('k' if offset<c.query_width+c.kv_width else 'v'))
            return projection_cache[offset]

        before = set(graph)
        weight, bias = weights['attn.qkv.weight'], weights['attn.qkv.bias']
        projected = linear(normalized, weight[offset:offset+d], bias[offset:offset+d], name)
        result = binary(projected, rotation, map_fn.Matmul(True)) if rotary else projected
        if offset < c.query_width:
            head = offset // d
        else:
            kv = ((offset - c.query_width) % c.kv_width) // d
            head = kv * (c.num_attention_heads // c.num_key_value_heads)
        own_projection((n for n in graph if n not in before), head)
        return result
    lo = max(0, past+1-c.sliding_window) if layer_index % 2 == 0 else 0
    active_past = past-lo
    padded_past = ((active_past+cache_tile_multiple-1)//cache_tile_multiple)*cache_tile_multiple
    padding = padded_past-active_past
    mask = None
    if padding and attention_grid_shape is None:
        mask_value = torch.zeros(1,padded_past)
        mask_value[:,active_past:] = -torch.inf
        mask = load(mask_value, 'cache.padding_mask', 'constants')
    def cache_tensor(tensor):
        if not padding:
            return tensor
        return torch.cat((tensor, torch.zeros(padding,d,device=tensor.device,dtype=tensor.dtype)))
    keys, values, current_k, current_v = [], [], [], []
    for kv in range(c.num_key_value_heads):
        key = project_head(c.query_width+kv*d, True, f'attn.k{kv}')
        value = project_head(c.query_width+c.kv_width+kv*d, False, f'attn.v{kv}')
        current_k.append(key); current_v.append(value)
        if store_prefix is not None:
            store(key, f'{store_prefix}_k{kv}', 'kv_write')
            store(value, f'{store_prefix}_v{kv}', 'kv_write')
        else:
            # K/V output traffic is still represented by actual store nodes.
            store(key, f'gpt_oss_k{kv}', 'kv_write')
            store(value, f'gpt_oss_v{kv}', 'kv_write')
        if past > lo and attention_grid_shape is None:
            key = load(cache_tensor(k_cache[lo:, kv]), f'cache.k{kv}', 'kv_read')
            value = load(cache_tensor(v_cache[lo:, kv]).T, f'cache.v{kv}', 'kv_read')
        keys.append(key); values.append(value)
    attended_heads = []
    if attention_grid_shape is not None:
        from end_to_end.gpt_oss_flashdecode import build_flashdecode_grid
        if batch_local_projections:
            build_projection_batch('q');queries=None
        else:
            queries = [project_head(head*d, True, f'attn.q{head}')
                       for head in range(c.num_attention_heads)]
        from dataclasses import replace
        hp=head_parallel_degree
        qper=c.num_attention_heads//hp; kvper=c.num_key_value_heads//hp
        query_rows=[split_batch(n) for n in queries]
        key_rows=[split_batch(n) for n in current_k]
        value_rows=[split_batch(n) for n in current_v]
        qordered=[query_rows[h*qper+j][b] for h in range(hp) for b in range(batch) for j in range(qper)]
        kordered=[key_rows[h*kvper+j][b] for h in range(hp) for b in range(batch) for j in range(kvper)]
        vordered=[value_rows[h*kvper+j][b] for h in range(hp) for b in range(batch) for j in range(kvper)]
        def cache_order(t):
            return t.reshape(batch,past,hp,kvper,c.head_dim).permute(1,2,0,3,4).reshape(past,hp*batch*kvper,c.head_dim)
        expanded=replace(c,num_attention_heads=batch*c.num_attention_heads,num_key_value_heads=batch*c.num_key_value_heads)
        sinks=weights['attn.sinks'].reshape(hp,1,qper).expand(hp,batch,qper).reshape(-1)
        flash = build_flashdecode_grid(graph,qordered,kordered,vordered,cache_order(k_cache),cache_order(v_cache),sinks,expanded,
            layer_index=layer_index,position=position,grid_shape=attention_grid_shape,
            local_chunks=attention_local_chunks,head_parallel_degree=hp,sequence_parallel_degree=sequence_parallel_degree,
            tile_tokens=attention_tile_tokens,chiplet_domain=chiplet_domain+1,
            feedback_buffer=attention_feedback_buffer,reduction_topology=reduction_topology)
        if overlap_attention_merge:
            phases=flash.schedule['phase_groups']; old=set(phases['merge_levels']); scan=phases['local']
            for node in graph:
                if node.group_id in old: node.group_id=scan
            for route in flash.schedule['global_routes']:
                if route['phase_group'] in old:route['phase_group']=scan
            phases['global_merge']=scan; phases['merge_levels']=[scan] if old else []
        flash.schedule.update(batch_size=batch,overlap_attention_merge=overlap_attention_merge,
            request_head_order='head partition, request, local KV head, GQA query')
        for entry in flash.manifest:
            entry['batch_size']=batch
        attended_heads=[join_batch([flash.heads[(head//qper)*batch*qper+b*qper+head%qper]
            for b in range(batch)],flash.schedule['phase_groups']['normalize']) for head in range(c.num_attention_heads)]
        manifest.extend(flash.manifest)
        graph.graph['flashdecode'] = flash.schedule
        phase_group = flash.schedule["phase_groups"]["normalize"]+1
    else:
        for head in range(c.num_attention_heads):
            kv = head // (c.num_attention_heads//c.num_key_value_heads)
            q = project_head(head*d, True, f'attn.q{head}')
            score_current = scale(binary(q, current_k[kv], map_fn.Matmul(True)), d**-.5)
            sink = load(weights['attn.sinks'][head:head+1], f'attn.sink{head}')
            max_score = binary(score_current, sink, map_fn.Max())
            if past > lo:
                score_past = scale(binary(q, keys[kv], map_fn.Matmul(True)), d**-.5)
                if mask is not None:
                    score_past = add(score_past, mask)
                max_score = binary(unary(score_past, map_fn.RowWiseMax()), max_score, map_fn.Max())
            exp_current = unary(binary(score_current, max_score, map_fn.Sub()), map_fn.Exp())
            sink_exp = unary(binary(sink, max_score, map_fn.Sub()), map_fn.Exp())
            denom = add(exp_current, sink_exp)
            if past > lo:
                exp_past = unary(binary(hold(score_past, f'attn.h{head}.max_bypass'), max_score, map_fn.Sub()), map_fn.Exp())
                denom = add(denom, unary(exp_past, map_fn.RowWiseSum()))
            attended = mul(binary(exp_current, denom, map_fn.Div()), current_v[kv])
            if past > lo:
                probability = binary(hold(exp_past, f'attn.h{head}.sum_bypass'), denom, map_fn.Div())
                attended = add(attended, binary(probability, values[kv], map_fn.Matmul(True)))
            attended_heads.append(attended)
    # Independent head projections feed the selected streaming reduction.
    # Topology changes neither the projection arithmetic nor external reads.
    projected_heads = []
    if batch_local_projections:
        from step_py.ops import Parallelize, Flatten, PromoteOuter, Accum
        from step_py.datatype import Tile, Float32
        from step_py.functions import accum_fn, init_fn
        owners={};output_streams={}
        sp=sequence_parallel_degree or (attention_grid_shape[0]*attention_grid_shape[1]//head_parallel_degree)
        for h,attention_stream in enumerate(flash.head_streams):
            gid=attention_stream.group_id
            def own_output(node,rank):
                node.on_chiplet(domain=chiplet_domain+1,shard=rank,grid_shape=attention_grid_shape)
                return node
            flat=own_output(Flatten(graph,attention_stream,0,1,group_id=gid),h*sp)
            def split_ranks(stream, ranks):
                if len(ranks)==1:
                    output_streams[ranks[0]]=own_output(PromoteOuter(graph,stream,group_id=gid),ranks[0])
                    return
                factor=2 if len(ranks)%2==0 else 3
                node=own_output(Parallelize(graph,stream,0,factor,group_id=gid),ranks[0])
                for j in range(factor):split_ranks((node,j),ranks[j::factor])
            split_ranks(flat,list(range(h*sp,(h+1)*sp)))
        for head in range(c.num_attention_heads):owners.setdefault(projection_rank(head),[]).append(head)
        for rank, heads in owners.items():
            before=set(graph)
            stream=output_streams[rank]
            w=torch.stack([weights['attn.out.weight'][:,h*d:(h+1)*d] for h in heads])
            contributions=binary(stream,stream_weight(w,f'attn.out.owner{rank}.weight'),map_fn.Matmul(True))
            projected=Accum(graph,contributions,Tile(Float32(),(1,c.hidden_size)),accum_fn.Add(),
                init_fn.Zero((1,c.hidden_size),Float32()),1,False,1024,group_id=phase_group)
            projected=PromoteOuter(graph,projected,group_id=phase_group)
            own_projection((n for n in graph if n not in before),heads[0])
            projected_heads.append(projected)
    else:
        for head, attended in enumerate(attended_heads):
            before = set(graph)
            projected = linear(attended, weights['attn.out.weight'][:, head*d:(head+1)*d],
                               None, f'attn.out{head}')
            own_projection((n for n in graph if n not in before), head)
            projected_heads.append(projected)
    output_reduction = []
    level = projected_heads
    if reduction_topology == "linear":
        from step_py.kernels.reduction import linear_grid_reduce
        def combine(left, right, rank):
            merged = add(left, right)
            owner = left.chiplet_placement
            if owner is not None:
                merged.on_chiplet(domain=owner.domain, shard=rank, grid_shape=owner.grid_shape)
            output_reduction.append(dict(node_id=merged.instance_id,
                inputs=[left.instance_id, right.instance_id]))
            return merged
        projected, _ = linear_grid_reduce(
            [(node, node.chiplet_placement.shard if node.chiplet_placement else 0)
             for node in projected_heads],
            attention_grid_shape[1] if attention_grid_shape else 1, combine)
    elif balanced_output_reduction:
        while len(level) > 1:
            following = []
            for i in range(0, len(level), 2):
                if i+1 == len(level):
                    following.append(level[i])
                else:
                    merged = add(level[i], level[i+1])
                    if level[i].chiplet_placement is not None:
                        owner = level[i].chiplet_placement
                        merged.on_chiplet(domain=owner.domain, shard=owner.shard,
                                          grid_shape=owner.grid_shape)
                    output_reduction.append(dict(node_id=merged.instance_id,
                        inputs=[level[i].instance_id, level[i+1].instance_id]))
                    following.append(merged)
            level = following
        projected = level[0]
    else:
        projected = level[0]
        for partial in level[1:]:
            merged = add(projected, partial)
            output_reduction.append(dict(node_id=merged.instance_id,
                inputs=[projected.instance_id, partial.instance_id]))
            projected = merged
    graph.graph['output_projection_reduction'] = dict(
        kind='linear_grid' if reduction_topology == 'linear' else ('balanced' if balanced_output_reduction else 'serial'),
        leaves=[n.instance_id for n in projected_heads], merges=output_reduction,
        root=projected.instance_id)
    routing_before = set(graph)
    residual = add(hold(source, 'attn.residual_bypass'), add(projected, load(weights['attn.out.bias'], 'attn.out.bias')))
    post = norm(residual, weights['mlp.norm.scale'], 'mlp.norm.scale')
    router = linear(post, weights['mlp.gate.weight'], weights['mlp.gate.bias'], 'mlp.gate')
    # Both selection modes normalize only the selected live logits, as
    # GPT-OSS requires; live_topk also derives the selected IDs on-device.
    from step_py.ops import RetileStreamify,Flatten,RepeatStatic,Accum,PromoteOuter
    from step_py.datatype import Tile,Float32
    from step_py.functions import accum_fn,init_fn
    def request_stream(matrix):
        rows=RetileStreamify(graph,matrix,split_row=True,group_id=phase_group)
        return rows
    post=request_stream(post)
    router_matrix=router
    # A singleton inside the request axis makes Shuffle operate independently
    # on each request. Shuffling the request axis itself would mix expert IDs.
    router=RepeatStatic(graph,request_stream(router),1,group_id=phase_group)
    expert_indices = None
    if topk_mock_file is not None and not live_topk:
        raise ValueError('topk_mock_file requires live_topk')
    if live_topk:
        if (expert_parallel or 1) != 1:
            raise ValueError('live top-k expert waves currently require EP=1')
        if c.num_experts > 256:
            raise ValueError('live top-k supports at most 256 experts')
        from step_py.ops import Shuffle, Flatten, RandomOffChipLoad, Accum, PromoteOuter
        from step_py.functions import accum_fn, init_fn
        from step_py.datatype import Tile, Float32
        # TopK consumes the complete score row before it emits its mask.
        # Capture the other branch explicitly to break that bounded fork/join.
        saved_logits = Bufferize(graph, router, 1, group_id=phase_group)
        replay_logits = Streamify(graph, saved_logits, [], 1, group_id=phase_group)
        mask = unary(router, map_fn.TopKMultihot(c.experts_per_token, c.num_experts,
                                               mock_file=topk_mock_file))
        buckets = Shuffle(graph, replay_logits, mask, 1,
                          dyn_dims=[c.experts_per_token, 1], group_id=phase_group)
        indices = unary((buckets, 1), map_fn.SelectToScalar())
        expert_indices = [indices]
        # Shuffle orders selected experts by ID; the scores, probabilities,
        # and dynamic weight addresses all use precisely that same order.
        rows = RandomOffChipLoad(graph, torch.eye(c.num_experts), indices,
                                1, c.num_experts, 0, 1, group_id=phase_group)
        ordered_logits = Flatten(graph, (buckets, 0), 0, 1, group_id=phase_group)
        chosen = binary(ordered_logits, rows, map_fn.Matmul(True))
        selected_logits = Accum(graph, chosen, Tile(Float32(), (1,c.experts_per_token)),
            accum_fn.RetileCol(), init_fn.Empty((1,0),Float32()), 1,False,1024,
            group_id=phase_group)
        manifest.append(dict(name='routing.expert_lookup.live',category='routing_metadata',
            elements=c.num_experts*c.num_experts,bytes=int(rows.off_chip_traffic()),node_id=rows.instance_id))
        bypass_buffers.append(dict(node_id=saved_logits.instance_id,replay_id=replay_logits.instance_id,
                                   role='routing.live_topk_logits'))
        graph.graph['live_topk'] = dict(router_id=router.instance_id,topk_id=mask.instance_id,
            indices_id=indices.instance_id,k=c.experts_per_token,width=c.num_experts,
            order='ascending expert ID',mock_file=topk_mock_file,
            selection='step' if topk_mock_file is None else 'timed_simulation_override')
    elif runtime_expert_indices:
        from step_py.ops import RandomOffChipLoad, Accum
        from step_py.utility_ops import MetadataGen
        from step_py.datatype import Tile, Float32
        from step_py.functions import accum_fn, init_fn
        ep_count = expert_parallel or 1
        if c.experts_per_token % ep_count:
            raise ValueError('runtime expert dispatch requires top-k divisible by EP')
        # One host-written scalar metadata file per EP stream. EP=1 uses one
        # file for both routing and every weight reader; values remain runtime
        # data and are never embedded in instructions or weight images.
        expert_indices = []
        for ep in range(ep_count):
            indices = MetadataGen(torch.tensor(selected[ep::ep_count],dtype=torch.uint64).reshape(1,-1),
                                  group_id=phase_group)
            graph.add_node(indices)
            expert_indices.append(indices)
            manifest.append(dict(name=f'routing.expert_indices.ep{ep}',category='routing_metadata',
                elements=len(selected[ep::ep_count]),bytes=8*len(selected[ep::ep_count]),
                node_id=indices.instance_id,npy_file=f'{indices}.npy',hex_file=f'{indices.instance_id}.hex'))
        # The identity table is independent of the selected experts. Runtime
        # row reads select live logits, keeping probabilities and weights tied
        # to exactly the same indices, including after a file-only update.
        selectors = []
        for ep, indices in enumerate(expert_indices):
            rows = RandomOffChipLoad(graph,torch.eye(c.num_experts),indices,1,c.num_experts,0,1,
                                     group_id=phase_group)
            gathered = Accum(graph,rows,Tile(Float32(),(c.experts_per_token//ep_count,c.num_experts)),
                accum_fn.RetileRow(),init_fn.Empty((0,c.num_experts),Float32()),1,False,1024,
                group_id=phase_group)
            # Put this EP group's rows in original top-k slot order. A static
            # slot map is legal: it contains slots, never expert IDs.
            slots = torch.zeros(c.experts_per_token,c.experts_per_token//ep_count)
            for wave in range(c.experts_per_token//ep_count): slots[wave*ep_count+ep,wave]=1
            # [K,E] = [K,K/EP] @ gathered; use a transpose to fit Matmul.
            if ep_count == 1:
                selectors.append(gathered)
            else:
                selectors.append(binary(load(slots,f'routing.ep{ep}.slots','routing_metadata'),gathered,map_fn.Matmul(False)))
            manifest.append(dict(name=f'routing.expert_lookup.ep{ep}',category='routing_metadata',
                elements=c.num_experts*c.num_experts,bytes=int(rows.off_chip_traffic()),node_id=rows.instance_id))
        selector = selectors[0]
        for other in selectors[1:]: selector = add(selector,other)
        selected_logits = binary(router,selector,map_fn.Matmul(True))
    else:
        selector = torch.zeros(c.experts_per_token, c.num_experts)
        selector[torch.arange(c.experts_per_token), torch.tensor(selected)] = 1
        selected_logits = binary(router, load(selector, 'routing.selector', 'routing_metadata'), map_fn.Matmul(True))
    route_exp = unary(binary(hold(selected_logits, 'routing.max_bypass'), unary(selected_logits, map_fn.RowWiseMax()), map_fn.Sub()), map_fn.Exp())
    routing = binary(hold(route_exp, 'routing.sum_bypass'), unary(route_exp, map_fn.RowWiseSum()), map_fn.Div())
    # Scalar routing and normalization are a local control path. Only its
    # shared outputs are forwarded to the independently owned expert grid.
    # Use the neighboring projection shard: the reduction root retains
    # attention-final buffers while this path needs its own IO resources.
    own_projection((n for n in graph if n not in routing_before and n.chiplet_placement is None),
                   min(1, c.num_attention_heads-1))
    expert_kernel = None
    if tensor_parallel is not None or expert_parallel is not None or runtime_expert_indices or live_topk:
        from end_to_end.gpt_oss_experts_streamed import build_expert_waves
        expert_kernel = build_expert_waves(
            graph,post,routing,weights,selected,c,
            tensor_parallel=1 if tensor_parallel is None else tensor_parallel,
            expert_parallel=1 if expert_parallel is None else expert_parallel,
            shard_tile_multiple=shard_tile_multiple,
            chiplet_domain=chiplet_domain+1 if neighbor_collectives else chiplet_domain,
            chiplet_grid_shape=attention_grid_shape if neighbor_collectives else None,
            expert_indices=expert_indices, reduction_topology=reduction_topology,
            distribute_root_io=neighbor_collectives)
        mixture = expert_kernel.output
        manifest.extend(expert_kernel.manifest)
        graph.graph['expert_kernel'] = expert_kernel.schedule
    else:
        mixture = None
        for slot, expert in enumerate(selected):
            weight1, bias1 = weights['mlp.mlp1_weight'][expert], weights['mlp.mlp1_bias'][expert]
            gate = linear(post, weight1[::2], bias1[::2], f'mlp.expert{expert}.gate')
            up = linear(post, weight1[1::2], bias1[1::2], f'mlp.expert{expert}.up')
            gate = clamp_max(gate, c.swiglu_limit)
            up = clamp_max(up, c.swiglu_limit)
            up = binary(up, load(torch.tensor([[-c.swiglu_limit]]), 'clamp.lower', 'constants'), map_fn.Max())
            denom = unary(unary(scale(gate, -c.swiglu_alpha), map_fn.Exp()), map_fn.AddImmediate(1.0))
            activated = mul(binary(gate, denom, map_fn.Div()), unary(up, map_fn.AddImmediate(1.0)))
            result = linear(activated, weights['mlp.mlp2_weight'][expert], weights['mlp.mlp2_bias'][expert], f'mlp.expert{expert}.down')
            selector_slot = torch.zeros(1, c.experts_per_token); selector_slot[0, slot] = 1
            probability = binary(routing, load(selector_slot, f'routing.slot{slot}', 'routing_metadata'), map_fn.Matmul(True))
            weighted = mul(result, probability)
            mixture = weighted if mixture is None else add(mixture, weighted)
    def request_matrix(stream,width,group):
        matrix=Accum(graph,stream,Tile(Float32(),(batch,width)),accum_fn.RetileRow(),
            init_fn.Empty((0,width),Float32()),1,False,1024,group_id=group)
        return PromoteOuter(graph,matrix,group_id=group)
    mixture=request_matrix(mixture,c.hidden_size,20)
    routing=request_matrix(routing,c.experts_per_token,phase_group)
    router=router_matrix
    graph.graph['live_topk'].update(batch_size=batch,request_axis='outer to expert slots')
    graph.graph['live_topk_requests']=[graph.graph['live_topk']]
    graph.graph['batch_size']=batch
    graph.graph['batch_schedule']='shared projection weights; streamed request/expert axes'
    phase_group=21
    output = add(hold(residual, 'mlp.residual_bypass'), mixture)
    store(output, (store_prefix or 'gpt_oss')+'_output', 'activation_write')
    # Debug outputs are optional and accounted separately from model traffic.
    if store_prefix is not None:
        store(router, store_prefix+'_router', 'debug_write')
        if store_routing_weights:
            store(routing, store_prefix+'_routing', 'debug_write')
    if neighbor_collectives:
        if reduction_topology != 'linear' or attention_grid_shape is None:
            raise ValueError('neighbor collectives require linear reductions and a spatial grid')
        # Layout-only adapters, stores, and residual plumbing inherit an actual
        # adjacent operation's owner. Arithmetic and tensor streams are unchanged.
        # Explicit owners always win; no sequence-sized storage is introduced.
        pending = {node for node in graph if node.chiplet_placement is None}
        while pending:
            changed = []
            for node in sorted(pending, key=lambda n: n.instance_id):
                neighbors = list(graph.predecessors(node)) + list(graph.successors(node))
                owner = next((n.chiplet_placement for n in neighbors
                              if n.chiplet_placement is not None), None)
                if owner is not None:
                    node.on_chiplet(domain=owner.domain, shard=owner.shard,
                                    grid_shape=owner.grid_shape)
                    changed.append(node)
            if not changed:
                raise ValueError('collective ownership has an unconnected unowned component')
            pending.difference_update(changed)
        if expert_kernel is not None:
            expert_kernel.schedule['chiplet_domain'] = chiplet_domain+1
        graph.graph['neighbor_collectives'] = True
    graph.graph.update(batch_local_projections=batch_local_projections,model='gpt-oss-120b', layer_index=layer_index,
                       routing=('live router top-k' if topk_mock_file is None else 'live router with timed top-k override') if live_topk else ('runtime host index files' if runtime_expert_indices else 'explicit host top-k fixture'), precision='FP32',
                       past_tokens=past, active_past_tokens=active_past,
                       padded_past_tokens=padded_past,
                       reconvergence_buffers=bypass_buffers)
    return LayerGraph(graph, output, router, routing, residual, post, current_k,
                      current_v, tuple(batch_selected), manifest, expert_kernel)
