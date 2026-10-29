"""Reusable GPT-OSS expert waves on fixed tensor/expert-parallel rank groups.

Every EP group owns one TP-rank pipeline, reused for all of its expert tokens.
Different pipeline stages may process consecutive experts concurrently, but no
extra rank group is allocated for those experts. Ownership is logical metadata.
"""
from dataclasses import dataclass
from math import ceil

import torch
from step_py.datatype import Float32, Tile
from step_py.functions import map_fn, accum_fn, init_fn
from step_py.ops import (RandomOffChipLoad, LinearOffChipLoad, RepeatStatic, BinaryMap, UnaryMap,
                         Accum, ChipletPlacement, balanced_chiplet_grid, get_stream)


@dataclass
class ExpertWaveGraph:
    output: object
    group_outputs: list
    rank_partials: list
    manifest: list
    schedule: dict


def build_expert_waves(graph, inputs, routing_weights, weights, selected_experts,
                       config, *, tensor_parallel=1, expert_parallel=1,
                       shard_tile_multiple=1, chiplet_domain=0, group_base=20, chiplet_grid_shape=None, expert_indices=None, reduction_topology="tree", distribute_root_io=False):
    """Column-parallel gate/up, local activation, row-parallel down, sum to root.

    expert_indices optionally supplies one U64 stream per EP group. Every
    value selects one expert from a full all-expert TP-shard image, producing
    the same tile shape regardless of the ID. No selected-weight gather is
    performed in this mode. The legacy prepacked fixture remains available
    for comparisons when expert_indices is omitted.

    Inputs are one normalized row [1,H] and top-k probabilities [1,K], each
    with stream shape [1,1]. Expert weights have OpenAI's interleaved gate/up
    rows. The intermediate dimension is balanced across TP ranks, padded locally
    to shard_tile_multiple; gate/up padding and down columns are zero. Down bias
    is applied exactly once after rank reduction.

    The selected tree or streaming row/column chain reduces each expert output
    to rank0, which consumes it
    for weighting. This single-output contract needs no broadcast of replicas.
    Expert slots are distributed round-robin to EP groups, with zero inactive
    tokens in their last wave. Repeat and per-wave loads keep the same operators
    and rank IDs alive across waves; this is not spatial unrolling per expert.
    """
    for name, value in (('tensor_parallel',tensor_parallel), ('expert_parallel',expert_parallel),
                        ('shard_tile_multiple',shard_tile_multiple)):
        if type(value) is not int or value < 1:
            raise ValueError(f'{name} must be a positive integer')
    if expert_parallel > config.experts_per_token:
        raise ValueError('expert_parallel cannot exceed selected expert count')
    if tensor_parallel > config.intermediate_size:
        raise ValueError('tensor_parallel cannot exceed expert intermediate width')
    if len(selected_experts) != config.experts_per_token:
        raise ValueError('selected_experts length must equal experts_per_token')
    if len(set(selected_experts)) != len(selected_experts) or any(
            type(e) is not int or not 0 <= e < config.num_experts for e in selected_experts):
        raise ValueError('selected_experts must be distinct valid expert indices')
    shape=get_stream(inputs).shape
    if len(shape)!=2 or shape[0]!=1 or get_stream(routing_weights).shape!=shape:
        raise ValueError(f'expert waves require matching [1,batch] row streams: {shape}, {get_stream(routing_weights).shape}')
    batch=int(shape[1])
    if batch < 1 or (batch > 1 and expert_indices is None):
        raise ValueError('batched expert waves require runtime indices')
    if get_stream(inputs).stream_dtype.shape != (1,config.hidden_size):
        raise ValueError('expert input tile must be [1,hidden_size]')
    if get_stream(routing_weights).stream_dtype.shape != (1,config.experts_per_token):
        raise ValueError('routing tile must contain one probability per selected expert')
    if type(group_base) is not int or group_base < 0:
        raise ValueError('group_base must be a nonnegative integer')
    rank_count = tensor_parallel * expert_parallel
    if reduction_topology not in ("tree", "linear"):
        raise ValueError("reduction_topology must be tree or linear")
    chiplet_grid_shape = chiplet_grid_shape or balanced_chiplet_grid(rank_count)
    ChipletPlacement(chiplet_domain, rank_count - 1, chiplet_grid_shape)
    h,f,k = config.hidden_size,config.intermediate_size,config.experts_per_token
    waves=ceil(k/expert_parallel)
    manifest,groups,partials_by_group,schedule_groups=[],[],[],[]
    node_roles={}
    for ep in range(expert_parallel):
        gid=group_base
        root_rank=ep*tensor_parallel
        slots=[wave*expert_parallel+ep for wave in range(waves)]
        experts=[selected_experts[slot] if slot<k else None for slot in slots]
        schedule_group=dict(ep_group=ep,rank_ids=list(range(root_rank,root_rank+tensor_parallel)),
                            group_id=gid,slots=slots,experts=experts,ranks=[])
        schedule_groups.append(schedule_group)
        current_role='dispatch'
        def own(node,rank=0):
            node_roles[node.instance_id]=dict(node_id=node.instance_id,role=current_role,
                ep_group=ep,tp_rank=rank,rank=root_rank+rank,operator=type(node).__name__)
            return node.on_chiplet(domain=chiplet_domain,shard=root_rank+rank,grid_shape=chiplet_grid_shape)
        def load(value,name,rank=0,category='weights'):
            # Exactly one fixed reader per rank/projection, with a wave axis.
            node=own(LinearOffChipLoad(value.contiguous(),(0,1),(batch,waves),
                                      value.shape[-2],value.shape[-1],1,group_id=gid),rank)
            graph.add_node(node)
            node_roles[node.instance_id]['role']='load_'+name
            manifest.append(dict(name=name,category=category,elements=value.numel(),
                                 bytes=int(node.off_chip_traffic()),node_id=node.instance_id,
                                 ep_group=ep,rank=root_rank+rank,waves=waves))
            return node
        def dynamic_load(value, name, rank=0):
            # Store all experts, in expert-major TP-shard order. The file does
            # not depend on top-k; each runtime index selects one fixed tile.
            node = own(RandomOffChipLoad(graph, value, expert_indices[ep],
                value.shape[-2], value.shape[-1], 0, 1, group_id=gid), rank)
            node_roles[node.instance_id]['role'] = 'load_'+name
            manifest.append(dict(name=name, category='weights', elements=value.numel(),
                bytes=int(node.off_chip_traffic()), node_id=node.instance_id,
                ep_group=ep, rank=root_rank+rank, waves=waves,
                dispatch='runtime expert index', full_expert_count=config.num_experts,
                fixed_tile_shape=list(value.shape[-2:]), address_unit='expert shard'))
            return node
        def all_expert_shard(value, rows, cols):
            # Expanded synthetic fixtures retain their shared storage in RAM;
            # serialization still writes a complete all-expert tensor image.
            shared = value.stride(0) == 0
            source = value[:1] if shared else value
            result = torch.zeros(source.shape[0], rows, cols, device=value.device, dtype=value.dtype)
            result[:, :source.shape[-2], :source.shape[-1]] = source
            return result.expand(config.num_experts, rows, cols) if shared else result
        def unary(a,fn,rank=0):
            return own(UnaryMap(graph,a,fn,False,1024,group_id=gid),rank)
        def binary(a,b,fn,rank=0):
            return own(BinaryMap(graph,a,b,fn,False,1024,group_id=gid),rank)
        def add(a,b,rank=0): return binary(a,b,map_fn.Add(),rank)
        def mul(a,b,rank=0): return binary(a,b,map_fn.Mul(),rank)
        def scale(a,v,rank=0): return unary(a,map_fn.MulImmediate(float(v)),rank)
        def constant(v,name,rank):
            return load(torch.full((waves,1,1),v),name,rank,'constants')
        def clamp_max(a,limit,rank):
            return scale(binary(scale(a,-1,rank),constant(-limit,'clamp.upper',rank),map_fn.Max(),rank),-1,rank)
        def padded(parts,rows,cols):
            result=[]
            for part in parts:
                if part is None:
                    result.append(torch.zeros(rows,cols,device=weights['mlp.mlp1_weight'].device))
                else:
                    pad=torch.zeros(rows,cols,device=part.device,dtype=part.dtype)
                    pad[:part.shape[0],:part.shape[1]]=part
                    result.append(pad)
            return torch.stack(result)
        repeated=own(RepeatStatic(graph,inputs,waves,group_id=gid))
        rank_partials=[]
        for rank in range(tensor_parallel):
            lo=(rank*f)//tensor_parallel
            hi=((rank+1)*f)//tensor_parallel
            valid=hi-lo
            width=ceil(valid/shard_tile_multiple)*shard_tile_multiple
            schedule_group['ranks'].append(dict(rank=root_rank+rank,lo=lo,hi=hi,
                                                valid_width=valid,padded_width=width))
            def first_projection(offset,name):
                if expert_indices is not None:
                    mats = weights['mlp.mlp1_weight'][:,2*lo+offset:2*hi:2,:]
                    biases = weights['mlp.mlp1_bias'][:,2*lo+offset:2*hi:2].unsqueeze(1)
                    weight = dynamic_load(all_expert_shard(mats,width,h),name+'.weight',rank)
                    bias = dynamic_load(all_expert_shard(biases,1,width),name+'.bias',rank)
                    return add(binary(repeated,weight,map_fn.Matmul(True),rank),bias,rank)
                mats=[weights['mlp.mlp1_weight'][e,2*lo+offset:2*hi:2]
                      if e is not None else None for e in experts]
                biases=[weights['mlp.mlp1_bias'][e,2*lo+offset:2*hi:2].reshape(1,-1)
                        if e is not None else None for e in experts]
                projected=binary(repeated,load(padded(mats,width,h),name+'.weight',rank),map_fn.Matmul(True),rank)
                return add(projected,load(padded(biases,1,width),name+'.bias',rank),rank)
            current_role='gate'
            gate=first_projection(0,'mlp.expert.gate')
            current_role='up'
            up=first_projection(1,'mlp.expert.up')
            current_role='swiglu'
            gate=clamp_max(gate,config.swiglu_limit,rank)
            up=clamp_max(up,config.swiglu_limit,rank)
            up=binary(up,constant(-config.swiglu_limit,'clamp.lower',rank),map_fn.Max(),rank)
            denom=unary(unary(scale(gate,-config.swiglu_alpha,rank),map_fn.Exp(),rank),map_fn.AddImmediate(1.0),rank)
            active=mul(binary(gate,denom,map_fn.Div(),rank),unary(up,map_fn.AddImmediate(1.0),rank),rank)
            current_role='down'
            if expert_indices is not None:
                down = all_expert_shard(weights['mlp.mlp2_weight'][:,:,lo:hi],h,width)
                down_reader = dynamic_load(down,'mlp.expert.down.weight',rank)
            else:
                down = [weights['mlp.mlp2_weight'][e,:,lo:hi] if e is not None else None for e in experts]
                down_reader = load(padded(down,h,width),'mlp.expert.down.weight',rank)
            partial=binary(active,down_reader,map_fn.Matmul(True),rank)
            rank_partials.append((partial,rank))
        # Balanced rank reduction: destination owns the low rank of each range.
        partials_by_group.append([node for node,_ in rank_partials])
        current_role='tp_reduce'
        level=rank_partials
        if reduction_topology == 'linear':
            from step_py.kernels.reduction import linear_grid_reduce
            result, owner = linear_grid_reduce(
                [(node, root_rank+rank) for node,rank in rank_partials], chiplet_grid_shape[1],
                lambda left,right,rank: add(left,right,rank-root_rank))
            level = [(result, owner-root_rank)]
        else:
            while len(level)>1:
                next_level=[]
                for i in range(0,len(level),2):
                    if i+1==len(level):
                        next_level.append(level[i]); continue
                    left,owner=level[i]; right,_=level[i+1]
                    next_level.append((add(left,right,owner),owner))
                level=next_level
        current_role='output_bias'
        # The root consumes the bias, but an adjacent TP shard can read it.
        # This frees root IO capacity without adding a long link or new phase.
        bias_rank=1 if distribute_root_io and tensor_parallel>1 else 0
        if expert_indices is not None:
            bias_reader = dynamic_load(weights['mlp.mlp2_bias'].unsqueeze(1),'mlp.expert.down.bias',bias_rank)
        else:
            bias = [weights['mlp.mlp2_bias'][e].reshape(1,h) if e is not None else None for e in experts]
            bias_reader = load(padded(bias,1,h),'mlp.expert.down.bias',bias_rank)
        reduced=add(level[0][0],bias_reader)
        # Probabilities are selected from live logits, independently per wave.
        current_role='routing'
        # RepeatStatic lowers only scalar or hardware-aligned vector tiles.
        # Pad live top-k probabilities once, before introducing the wave axis.
        route_width=ceil(k/shard_tile_multiple)*shard_tile_multiple
        route_source=routing_weights
        if route_width!=k:
            pad_matrix=torch.zeros(route_width,k)
            pad_matrix[:k]=torch.eye(k)
            pad_load=own(LinearOffChipLoad(pad_matrix,(0,),(batch,),route_width,k,1,group_id=gid))
            graph.add_node(pad_load)
            node_roles[pad_load.instance_id]['role']='load_routing.pad'
            manifest.append(dict(name='routing.pad',category='routing_metadata',
                elements=pad_matrix.numel(),bytes=int(pad_load.off_chip_traffic()),
                node_id=pad_load.instance_id,ep_group=ep,rank=root_rank,waves=1))
            route_source=binary(routing_weights,pad_load,map_fn.Matmul(True))
        route=own(RepeatStatic(graph,route_source,waves,group_id=gid))
        selectors=torch.zeros(waves,1,route_width)
        for wave,slot in enumerate(slots):
            if slot<k: selectors[wave,0,slot]=1
        probability=binary(route,load(selectors,'routing.wave_selector',category='routing_metadata'),map_fn.Matmul(True))
        current_role='weight'
        weighted=mul(reduced,probability)
        current_role='expert_accum'
        group_output=own(Accum(graph,weighted,Tile(Float32(),(1,h)),accum_fn.Add(),
                               init_fn.Zero((1,h),Float32()),1,False,1024,group_id=gid))
        groups.append(group_output)
    # EP combination sums contributions from each selected-expert group.
    level=[(node,ep*tensor_parallel) for ep,node in enumerate(groups)]
    while len(level)>1:
        next_level=[]
        for i in range(0,len(level),2):
            if i+1==len(level):
                next_level.append(level[i]); continue
            left,rank=level[i]; right,_=level[i+1]
            node=BinaryMap(graph,left,right,map_fn.Add(),False,1024,group_id=group_base)
            node.on_chiplet(domain=chiplet_domain,shard=rank,grid_shape=chiplet_grid_shape)
            node_roles[node.instance_id]=dict(node_id=node.instance_id,role='ep_reduce',
                ep_group=None,tp_rank=0,rank=rank,operator=type(node).__name__)
            next_level.append((node,rank))
        level=next_level
    schedule=dict(batch_size=batch,request_axis='outer to expert slots',tensor_parallel=tensor_parallel,expert_parallel=expert_parallel,
                  rank_count=rank_count,chiplet_domain=chiplet_domain,chiplet_grid_shape=chiplet_grid_shape,
                  waves=waves,selected_experts=list(selected_experts),groups=schedule_groups,
                  dispatch='runtime_indices' if expert_indices is not None else 'prepacked_fixture',
                  index_sources=[n.instance_id for n in expert_indices] if expert_indices is not None else [],
                  shard_tile_multiple=shard_tile_multiple,
                  execution='fixed rank pipelines; ordered expert tokens, cross-stage wave overlap allowed',
                  collective=f'sum_to_root; {reduction_topology} TP reduction, output bias once per expert',
                  reduction_topology=reduction_topology,
                  node_roles=node_roles,
                  logical_ownership_only=True)
    return ExpertWaveGraph(level[0][0],groups,partials_by_group,manifest,schedule)
