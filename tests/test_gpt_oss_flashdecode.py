"""Numerics of the serialized STeP graph, separate from Bluesim control tests."""
import json
import os
from pathlib import Path
import subprocess
import sys
import numpy as np
import pytest
import torch
from networkx import MultiDiGraph
from end_to_end.gpt_oss import GPTOSSConfig, build_layer, reference_layer, synthetic_weights
from end_to_end.gpt_oss_flashdecode import build_flashdecode_grid
from step_py.ops import LinearOffChipLoad, OffChipStore, Reduce, BinaryMap
from step_py.functions import map_fn
from step_py.kernels import SpatialAttentionConfig, build_spatial_attention
from rewrite.broadcast import infer_broadcast
from sim import serialize


def run_numeric(graph, directory):
    serialize(infer_broadcast(graph),'graph.pb',True)
    code=f'import sys; sys.path[:0]={sys.path!r}; '+(
        "import step_perf; from sim import HBMConfig,SimConfig; "
        "passed,*_=step_perf.run_graph('graph.pb',False,HBMConfig(64,32,2,2,1,14),"
        "SimConfig(channel_depth=2,functional_sim=True),None); assert passed")
    result=subprocess.run([sys.executable,'-c',code],cwd=directory,capture_output=True,text=True,timeout=300)
    assert result.returncode==0,result.stdout+result.stderr


def config():
    return GPTOSSConfig(hidden_size=24,intermediate_size=16,num_attention_heads=4,
        num_key_value_heads=2,head_dim=8,num_experts=8,experts_per_token=4,
        sliding_window=4,rope_scaling_factor=1)


@pytest.mark.parametrize('past,index,chunks,grid',[
    (0,0,1,(2,2)), (0,1,3,(2,2)), (1,1,2,(2,2)),
    (9,0,1,(2,2)), (9,1,3,(2,2)), (33,0,4,(8,8)),
    (64,1,2,(8,8)), (2047,1,1,(8,8)), (2047,0,3,(8,8)),
    (1023,1,8,(2,2))])
def test_streaming_attention_oracle(tmp_path,monkeypatch,past,index,chunks,grid):
    check_attention_case(tmp_path,monkeypatch,past,index,chunks,grid,config())


def check_attention_case(tmp_path,monkeypatch,past,index,chunks,grid,c,hp=1,with_sinks=True,feedback_buffer=False,reduction_topology="tree"):
    monkeypatch.chdir(tmp_path)
    rng=torch.Generator().manual_seed(43)
    q=torch.randn(c.num_attention_heads,c.head_dim,generator=rng)*5
    kn,vn=[torch.randn(c.num_key_value_heads,c.head_dim,generator=rng) for _ in range(2)]
    k,v=[torch.randn(past,c.num_key_value_heads,c.head_dim,generator=rng) for _ in range(2)]
    sinks=torch.linspace(-80.,100.,c.num_attention_heads) if with_sinks else None
    graph=MultiDiGraph()
    def load(t):
        n=LinearOffChipLoad(t.reshape(1,-1),(0,),(1,),1,t.numel(),1)
        graph.add_node(n);return n
    result=build_spatial_attention(graph,[load(t) for t in q],[load(t) for t in kn],
        [load(t) for t in vn],k,v,SpatialAttentionConfig(c.num_attention_heads,c.num_key_value_heads,c.head_dim),
        sinks=sinks,window_size=c.sliding_window if index%2==0 else None,
        grid_shape=grid,local_chunks=chunks,tile_tokens=16,head_parallel_degree=hp,
        feedback_buffer=feedback_buffer,reduction_topology=reduction_topology)
    for h,node in enumerate(result.heads): OffChipStore(graph,node,1,store_file_name=f'h{h}')
    run_numeric(graph,tmp_path)
    keys=torch.cat((k,kn[None]),0);values=torch.cat((v,vn[None]),0)
    if index%2==0:keys=keys[-c.sliding_window:];values=values[-c.sliding_window:]
    keys=keys.transpose(0,1).repeat_interleave(c.num_attention_heads//c.num_key_value_heads,0)
    values=values.transpose(0,1).repeat_interleave(c.num_attention_heads//c.num_key_value_heads,0)
    logits=torch.einsum('hd,hnd->hn',q.double(),keys.double())/c.head_dim**.5
    probabilities=(torch.cat((logits,sinks.double()[:,None]),1).softmax(1)[:,:-1]
                   if sinks is not None else logits.softmax(1))
    expected=torch.einsum('hn,hnd->hd',probabilities,values.double()).float()
    actual=torch.cat([torch.from_numpy(np.load(f'h{h}.npy')).reshape(1,c.head_dim) for h in range(c.num_attention_heads)])
    torch.testing.assert_close(actual,expected,rtol=3e-5,atol=3e-6)
    assert torch.isfinite(actual).all()
    return result.schedule


@pytest.mark.parametrize('index,past,chunks',[(0,0,2),(0,9,3),(1,9,1),(1,33,4),(0,33,8),(1,33,8)])
@pytest.mark.parametrize("reduction_topology", ["tree", "linear"])
def test_full_layer_matches_gpt_oss_eager(tmp_path,monkeypatch,index,past,chunks,reduction_topology):
    monkeypatch.chdir(tmp_path)
    c=config(); w=synthetic_weights(c,seed=7,device='cpu')
    rng=torch.Generator().manual_seed(8)
    x=torch.randn(1,24,generator=rng)
    k,v=[torch.randn(past,2,8,generator=rng) for _ in range(2)]
    expected=reference_layer(x,k,v,w,c,layer_index=index,position=past+100)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=index,position=past+100,
        attention_grid_shape=(2,2),attention_local_chunks=chunks,attention_tile_tokens=2,
        attention_feedback_buffer=chunks==8,
        store_prefix='layer',tensor_parallel=4,expert_parallel=1,reduction_topology=reduction_topology,
        neighbor_collectives=reduction_topology=='linear')
    run_numeric(layer.graph,tmp_path)
    for name in ('output','router','routing'):
        key={'router':'router_logits','routing':'routing_weights'}.get(name,name)
        actual=torch.from_numpy(np.load(f'layer_{name}.npy')).reshape_as(expected[key])
        torch.testing.assert_close(actual,expected[key],atol=4e-5,rtol=4e-4)


@pytest.mark.parametrize("topology", ["tree", "linear", "gather"])
def test_only_local_blocks_use_reduce(topology, tmp_path, monkeypatch):
    monkeypatch.chdir(tmp_path)
    c = config()
    graph = MultiDiGraph()
    def streams(count):
        return [LinearOffChipLoad(torch.ones(1, c.head_dim), (0,), (1,), 1, c.head_dim, 1)
                for _ in range(count)]
    kv = torch.ones(127, c.num_key_value_heads, c.head_dim)
    result = build_spatial_attention(
        graph, streams(c.num_attention_heads), streams(c.num_key_value_heads),
        streams(c.num_key_value_heads), kv, kv,
        SpatialAttentionConfig(c.num_attention_heads, c.num_key_value_heads, c.head_dim),
        grid_shape=(2, 2), reduction_topology=topology)
    for head in result.heads:
        OffChipStore(graph, head, 1)
    local = [n for n in graph if isinstance(n, Reduce)]
    assert len(local) == 4
    assert {n.chiplet_placement.shard for n in local} == set(range(4))
    pb = serialize(infer_broadcast(graph), None, False)
    assert sum(op.HasField("reduce") for op in pb.operators) == 4
    assert sum(op.HasField("scan") for op in pb.operators) == (3 if topology == "gather" else 0)


def test_full_grid_structure_and_independent_chunk_parameter():
    c=GPTOSSConfig();w=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta')
    kv=torch.empty(2047,c.num_key_value_heads,c.head_dim,device='meta')
    result=build_layer(x,kv,kv,w,range(4),c,layer_index=1,
        attention_grid_shape=(8,8),attention_local_chunks=3,tensor_parallel=64,expert_parallel=1)
    s=result.graph.graph['flashdecode']
    assert len(s['engines'])==64 and s['local_chunks']==3
    reduces=[n for n in result.graph if isinstance(n,Reduce)]
    assert len(reduces)==64 and all(len(n.iteration.states)==3 for n in reduces)
    assert all(n.chiplet_placement is not None for n in reduces)
    assert len(s['global_routes'])==63
    assert sum(e['current_token'] for e in s['engines'])==1
    ranges=[e['token_range'] for e in s['engines']]
    assert ranges[0][0]==0 and ranges[-1][1]==2048
    # Ownership is round-robin. Verify exact coverage including the live token.
    assert sorted(i for e in s['engines']
                  for i in range(*e['token_range'], e['token_stride'])) == list(range(2048))
    assert not any('attn.h' in b['role'] for b in result.graph.graph['reconvergence_buffers'])
    roles=s['node_roles']
    divs=[n for n in result.graph if isinstance(n,BinaryMap) and isinstance(n.fn,map_fn.Div)
          and n.instance_id in roles and roles[n.instance_id]['role']!='mask_generation']
    assert len(divs)==1 and roles[divs[0].instance_id]['role']=='normalize'
    for route in s['global_routes']:
        a,b=route['source'],route['destination']
        assert (a//8==b//8) if route['axis']=='row' else (a%8==b%8==0)


@pytest.mark.parametrize('hp,sp',[(1,64),(2,32),(4,16),(8,8)])
@pytest.mark.parametrize('index,past',[(1,2047),(0,2047),(1,17),(0,0)])
def test_parallel_degrees_cover_kv_once(hp,sp,index,past):
    c=GPTOSSConfig();w=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta')
    cache=torch.empty(past,c.num_key_value_heads,c.head_dim,device='meta')
    layer=build_layer(x,cache,cache,w,range(4),c,layer_index=index,
        head_parallel_degree=hp,sequence_parallel_degree=sp,
        attention_local_chunks=3,tensor_parallel=16,expert_parallel=4)
    s=layer.graph.graph['flashdecode']
    assert (s['head_parallel_degree'],s['sequence_parallel_degree'])==(hp,sp)
    assert layer.expert_kernel.schedule['tensor_parallel']==16
    assert layer.expert_kernel.schedule['expert_parallel']==4
    coverage={kind:np.zeros((past,c.num_key_value_heads),dtype=np.int8) for kind in ('k','v')}
    readers=[e for e in layer.manifest if e['category']=='kv_read']
    assert len(readers)==128
    for rank in range(64):
        local=[e for e in readers if e['rank']==rank]
        assert len(local)==2 and {e['name'].rsplit('.',1)[1] for e in local}=={'k','v'}
        assert all(e['useful_bytes']+e['padding_bytes']==e['bytes'] for e in local)
        for entry in local:
            lo,hi=entry['token_range'];a,b=entry['kv_head_range']
            coverage[entry['name'].rsplit('.',1)[1]][lo:hi:entry['token_stride'],a:b]+=1
    lo=max(0,past+1-c.sliding_window) if index%2==0 else 0
    for reads in coverage.values():
        assert (reads[:lo]==0).all() and (reads[lo:]==1).all()
    assert s['useful_kv_bytes']==2*(past-lo)*c.kv_width*4
    assert s['useful_kv_bytes']+s['padding_kv_bytes']==s['local_external_kv_bytes']
    assert len(s['global_routes'])==hp*(sp-1)
    for route in s['global_routes']:
        assert route['source']//sp==route['destination']//sp==route['head_partition']
    for part in s['head_partitions']:
        engines=[e for e in s['engines'] if e['head_partition']==part['head_partition']]
        assert len(engines)==sp and sum(e['current_token'] for e in engines)==1
        assert all(e['kv_head_range']==part['kv_head_range'] for e in engines)


@pytest.mark.parametrize('hp',[1,2,4,8])
@pytest.mark.parametrize('index,past',[(1,2047),(0,2051)])
def test_all_64_chiplet_layouts_equal_reference(tmp_path,monkeypatch,hp,index,past):
    c=GPTOSSConfig()
    report=check_attention_case(tmp_path,monkeypatch,past,index,3,(8,8),c,hp)
    active=min(past,c.sliding_window-1) if index%2==0 else past
    assert report['useful_kv_bytes']==2*active*c.kv_width*4
    assert report['sequence_parallel_degree']==64//hp


@pytest.mark.parametrize('grid',[(1,1),(2,2)])
@pytest.mark.parametrize('past,index,chunks',[(0,1,3),(9,0,2),(33,1,1)])
def test_general_library_without_sinks(tmp_path,monkeypatch,past,index,chunks,grid):
    report=check_attention_case(tmp_path,monkeypatch,past,index,chunks,grid,config(),with_sinks=False)
    assert report['sink_copies_per_head']==0


def test_library_shares_existing_flashdecode_recurrence():
    from step_py.kernels.online_softmax import _online_softmax_tail
    from end_to_end.attention import flashattn
    assert flashattn._online_softmax_tail is _online_softmax_tail


@pytest.mark.parametrize('dims',[(0,1,8),(4,3,8),(4,2,0),(True,1,8)])
def test_library_rejects_invalid_dimensions(dims):
    with pytest.raises(ValueError): SpatialAttentionConfig(*dims)


@pytest.mark.parametrize('kv_heads,hp',[(1,1),(4,2)])
def test_general_mqa_and_mha(tmp_path,monkeypatch,kv_heads,hp):
    from dataclasses import replace
    c=replace(config(),num_key_value_heads=kv_heads)
    check_attention_case(tmp_path,monkeypatch,19,1,3,(2,2),c,hp,with_sinks=False)


@pytest.mark.parametrize('hp', [1, 2, 4, 8])
@pytest.mark.parametrize('past,window', [(0, None), (17, None), (2047, None), (2051, 128)])
def test_actual_kv_readers_visit_each_valid_element_once(hp, past, window):
    """Check reader data and addressing, independently of manifest ranges."""
    c = SpatialAttentionConfig(64, 8, 64)
    # Positive, exactly representable IDs distinguish useful values from zero
    # padding. K and V use opposite signs to catch accidental reader substitution.
    cache = torch.arange(1, past * 8 * 64 + 1, dtype=torch.float32).reshape(past, 8, 64)
    graph = MultiDiGraph()

    def load():
        node = LinearOffChipLoad(torch.zeros(1, 64), (0,), (1,), 1, 64, 1)
        graph.add_node(node)
        return node

    result = build_spatial_attention(
        graph, [load() for _ in range(64)], [load() for _ in range(8)],
        [load() for _ in range(8)], cache, -cache, c,
        head_parallel_degree=hp, sequence_parallel_degree=64 // hp,
        grid_shape=(8, 8), local_chunks=3, position=past + 100,
        window_size=window,
    )
    nodes = {n.instance_id: n for n in graph}
    readers = [e for e in result.manifest if e['category'] == 'kv_read']
    assert len(readers) == 128
    actual = {'k': [], 'v': []}
    padding_elements = 0
    for entry in readers:
        node = nodes[entry['node_id']]
        assert isinstance(node, LinearOffChipLoad)
        owned_heads, steps = node.out_shape_tiled
        # These strides visit the complete packed array once, with no external
        # GQA replay. Grouped matrix operations reuse the bounded block locally.
        assert owned_heads == 8 // hp
        assert node.stride == (steps, 1) and node.par_dispatch == 1
        assert node.underlying.numel() == owned_heads * steps * node.tile_row * node.tile_col
        assert int(node.off_chip_traffic()) == node.underlying.numel() * node.n_byte
        kind = entry['name'].rsplit('.', 1)[1]
        values = node.underlying.flatten()
        valid = values[values != 0]
        actual[kind].append(valid)
        padding_elements += values.numel() - valid.numel()

    first = 0 if window is None else max(0, past + 1 - window)
    expected = cache[first:].flatten().sort().values
    for kind, sign in [('k', 1), ('v', -1)]:
        observed = (sign * torch.cat(actual[kind])).sort().values
        # Equality of the full ID multiset proves both coverage and no duplicates.
        torch.testing.assert_close(observed, expected, rtol=0, atol=0)
    assert result.schedule['useful_kv_bytes'] == 2 * expected.numel() * 4
    assert result.schedule['padding_kv_bytes'] == padding_elements * 4


def test_c8_feedback_and_balanced_projection_structure():
    c=GPTOSSConfig(); w=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta')
    kv=torch.empty(2047,c.num_key_value_heads,c.head_dim,device='meta')
    for balanced, expected_depth in ((True,6),(False,63)):
        layer=build_layer(x,kv,kv,w,range(4),c,layer_index=1,
            head_parallel_degree=8,sequence_parallel_degree=8,
            attention_local_chunks=8,attention_feedback_buffer=True,
            balanced_output_reduction=balanced,tensor_parallel=64,expert_parallel=1)
        reduces=[n for n in layer.graph if isinstance(n,Reduce)]
        assert len(reduces)==64
        assert all(n.commutative and len(n.iteration.states)==3 for n in reduces)
        assert layer.graph.graph['flashdecode']['feedback_buffer'] is True
        tree=layer.graph.graph['output_projection_reduction']
        depths={i:0 for i in tree['leaves']}
        assert len(depths)==64 and len(tree['merges'])==63
        for merge in tree['merges']:
            depths[merge['node_id']]=1+max(depths[i] for i in merge['inputs'])
        assert depths[tree['root']]==expected_depth
        assert sum(e['elements'] for e in layer.manifest if e['name'].startswith('attn.out') and e['name'].endswith('.weight'))==2880*4096


@pytest.mark.parametrize('index',[0,1])
def test_c8_full_attention_dimensions(tmp_path,monkeypatch,index):
    schedule=check_attention_case(tmp_path,monkeypatch,2047,index,8,(8,8),GPTOSSConfig(),
                                  hp=8,feedback_buffer=True)
    assert schedule['feedback_buffer'] is True
    assert schedule['local_chunks']==8


@pytest.mark.parametrize('tp,ep',[(4,1),(4,2),(4,4),(64,1)])
def test_runtime_expert_indices_file_drives_complete_layer(tmp_path,monkeypatch,tp,ep):
    """A file-only routing change must affect weights AND live probabilities."""
    monkeypatch.chdir(tmp_path)
    from dataclasses import replace
    c=replace(config(),hidden_size=128,intermediate_size=128) if tp==64 else config()
    w=synthetic_weights(c,seed=77,device='cpu')
    rng=torch.Generator().manual_seed(78)
    x=torch.randn(1,c.hidden_size,generator=rng)
    k,v=[torch.randn(9,2,8,generator=rng) for _ in range(2)]
    reference=reference_layer(x,k,v,w,c,layer_index=1)
    selected=reference['selected_experts'].tolist()
    # Compile with deliberately different indices, then change ONLY metadata
    # files to the true top-k, including weights absent from the original set.
    initial=[(e+1)%c.num_experts for e in selected]
    layer=build_layer(x,k,v,w,initial,c,layer_index=1,store_prefix='runtime',
        tensor_parallel=tp,expert_parallel=ep,runtime_expert_indices=True,
        shard_tile_multiple=16 if tp==64 else 1,
        attention_grid_shape=(2,2),attention_local_chunks=8,attention_feedback_buffer=True)
    graph=infer_broadcast(layer.graph)
    serialize(graph,'graph.pb',True)
    before=Path('graph.pb').read_bytes()
    from step_py.ops import RandomOffChipLoad
    dynamic=[n for n in graph if isinstance(n,RandomOffChipLoad) and n.group_id==20]
    assert len(dynamic)==ep*(tp*5+1)
    assert all(n.underlying.shape[0]==c.num_experts for n in dynamic)
    for entry in layer.manifest:
        if entry['name'].startswith('routing.expert_indices.ep'):
            group=int(entry['name'].split('ep')[-1])
            np.save(entry['npy_file'],np.array(selected[group::ep],dtype=np.uint64).reshape(1,-1))
    code=f'import sys; sys.path[:0]={sys.path!r}; '+(
        "import step_perf; from sim import HBMConfig,SimConfig; "
        "passed,*_=step_perf.run_graph('graph.pb',False,HBMConfig(64,32,2,2,1,14),"
        "SimConfig(channel_depth=2,functional_sim=True),None); assert passed")
    result=subprocess.run([sys.executable,'-c',code],cwd=tmp_path,capture_output=True,text=True,timeout=120)
    assert result.returncode==0,result.stdout+result.stderr
    assert Path('graph.pb').read_bytes()==before
    for name,key in [('output','output'),('routing','routing_weights')]:
        actual=torch.from_numpy(np.load(f'runtime_{name}.npy')).reshape_as(reference[key])
        torch.testing.assert_close(actual,reference[key],atol=4e-5,rtol=4e-4)

@pytest.mark.parametrize('hp',[1,2,4,8])
def test_attention_temporary_buffers_do_not_grow_with_context(hp):
    """Compare actual STeP storage types, not an estimated KV traffic formula."""
    from step_py.ops import Bufferize, RepeatStatic, Accum, BinaryMap, get_stream
    from collections import Counter
    footprints=[]
    for context in (2048,131072):
        graph=MultiDiGraph()
        def load():
            n=LinearOffChipLoad(torch.empty(1,64,device='meta'),(0,),(1,),1,64,1)
            graph.add_node(n);return n
        cache=torch.empty(context-1,8,64,device='meta')
        result=build_spatial_attention(graph,[load() for _ in range(64)],
            [load() for _ in range(8)],[load() for _ in range(8)],cache,cache,
            SpatialAttentionConfig(64,8,64),sinks=torch.empty(64,device='meta'),
            head_parallel_degree=hp,sequence_parallel_degree=64//hp,
            local_chunks=8,tile_tokens=16,feedback_buffer=True)
        storage=Counter()
        for node in graph:
            if isinstance(node,(Bufferize,RepeatStatic,Accum,Reduce)):
                size=node.on_chip_requirement(False)
                assert not size.free_symbols, f'Unbounded storage: {node}: {size}'
                storage[type(node).__name__,int(size)]+=1
        footprints.append(storage)
        readers={e['node_id'] for e in result.manifest if e['category']=='kv_read'}
        for reader in (n for n in graph if n.instance_id in readers):
            # Cache data feeds the grouped matmul/recurrence directly. No
            # Bufferize or RepeatStatic can capture a sequence shard here.
            assert all(not isinstance(n,(Bufferize,RepeatStatic)) for n in graph.successors(reader))
        assert not any('mask' in e['name'] for e in result.manifest)
        # Scalar mask metadata lacks the two physical tensor axes. Taking its
        # stop markers collapses every score block into one native row-max.
        roles=result.schedule['node_roles']
        mask_joins=[n for n in graph if isinstance(n,BinaryMap)
            and roles.get(n.instance_id,{}).get('role')=='local_attention'
            and roles.get(n.input_list[0].instance_id if not isinstance(n.input_list[0],tuple)
                          else n.input_list[0][0].instance_id,{}).get('role')=='mask_generation']
        assert len(mask_joins)==64
        assert all(n.st_from_input==1 for n in mask_joins)

    assert footprints[0]==footprints[1]

@pytest.mark.parametrize('hp,sp', [(1,64),(2,32),(4,16),(8,8)])
def test_projection_ownership_follows_attention_grid_independently_of_expert_tp(hp,sp):
    c=GPTOSSConfig(); weights=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta')
    kv=torch.empty(2047,c.num_key_value_heads,c.head_dim,device='meta')
    layer=build_layer(x,kv,kv,weights,range(c.experts_per_token),c,layer_index=1,
        attention_grid_shape=(8,8),head_parallel_degree=hp,sequence_parallel_degree=sp,
        attention_local_chunks=8,tensor_parallel=8,expert_parallel=1)
    nodes={n.instance_id:n for n in layer.graph}
    entries={e['name']:e for e in layer.manifest}
    heads_per_partition=c.num_attention_heads//hp
    for head in range(c.num_attention_heads):
        partition,local=divmod(head,heads_per_partition)
        expected=partition*sp+local%sp
        for name in (f'attn.q{head}.weight',f'attn.q{head}.bias',f'attn.out{head}.weight'):
            owner=nodes[entries[name]['node_id']].chiplet_placement
            assert (owner.domain,owner.shard,owner.grid_shape)==(1,expected,(8,8))
    for name in ('input','attn.norm.scale','rope.rotation'):
        assert nodes[entries[name]['node_id']].chiplet_placement.shard == 0
    for name in ('attn.out.bias','mlp.norm.scale','mlp.gate.weight','mlp.gate.bias'):
        owner=nodes[entries[name]['node_id']].chiplet_placement
        assert (owner.domain,owner.shard)==(1,1)
    for merge in layer.graph.graph['output_projection_reduction']['merges']:
        assert nodes[merge['node_id']].chiplet_placement==nodes[merge['inputs'][0]].chiplet_placement


@pytest.mark.parametrize("past,index,hp", [(0,1,1),(1,0,2),(33,1,1),(33,0,2)])
def test_linear_attention_neighbors(tmp_path,monkeypatch,past,index,hp):
    schedule=check_attention_case(tmp_path,monkeypatch,past,index,8,(2,2),config(),
        hp=hp,feedback_buffer=True,reduction_topology="linear")
    assert len(schedule['phase_groups']['merge_levels']) == 1
    for route in schedule['global_routes']:
        a,b=route['source'],route['destination']
        assert abs(a//2-b//2)+abs(a%2-b%2)==1


def test_linear_grid_reduction_depth_and_neighbors():
    from step_py.kernels.reduction import linear_grid_reduce
    links=[]
    def combine(a,b,rank):
        links.append((b[1],rank))
        return (max(a[0],b[0])+1,rank)
    result,root=linear_grid_reduce([((0,r),r) for r in range(64)],8,combine)
    assert root==0 and result[0]==14 and len(links)==63
    assert all(abs(a//8-b//8)+abs(a%8-b%8)==1 for a,b in links)


def test_full_neighbor_collective_ownership_and_reductions():
    """Full 64-chiplet source graph: no anonymous preprocessing or handoffs."""
    c=GPTOSSConfig();w=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta')
    kv=torch.empty(131071,c.num_key_value_heads,c.head_dim,device='meta')
    layer=build_layer(x,kv,kv,w,range(4),c,layer_index=1,
        attention_grid_shape=(8,8),attention_local_chunks=8,
        head_parallel_degree=8,sequence_parallel_degree=8,
        tensor_parallel=64,expert_parallel=1,reduction_topology='linear',
        neighbor_collectives=True,attention_feedback_buffer=True)
    nodes={n.instance_id:n for n in layer.graph}
    assert all(n.chiplet_placement is not None for n in nodes.values())
    assert {n.chiplet_placement.domain for n in nodes.values()}=={1}
    def distance(a,b):return abs(a//8-b//8)+abs(a%8-b%8)
    for route in layer.graph.graph['flashdecode']['global_routes']:
        assert route['source']//8==route['destination']//8
        assert distance(route['source'],route['destination'])==1
    reductions=[nodes[r['node_id']] for r in layer.graph.graph['output_projection_reduction']['merges']]
    reductions += [nodes[int(i)] for i,r in layer.expert_kernel.schedule['node_roles'].items() if r['role']=='tp_reduce']
    assert len(reductions)==126
    for node in reductions:
        for producer in layer.graph.predecessors(node):
            assert distance(producer.chiplet_placement.shard,node.chiplet_placement.shard)<=1
