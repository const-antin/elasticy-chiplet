"""Numerical checks of the actual STeP graph against an independent eager block."""
from dataclasses import replace
import subprocess
import sys
import numpy as np
import pytest
import torch
from networkx import topological_sort

from end_to_end.gpt_oss import GPTOSSConfig, build_layer, reference_layer, synthetic_weights, rotary_values
from step_py.ops import LinearOffChipLoad, UnaryMap, BinaryMap, OffChipStore, RepeatStatic, Accum, Bufferize, Streamify
from step_py.functions import map_fn


def evaluate_graph(graph):
    """Single-token functional interpreter for the standard primitive subset.

    Evaluates graph nodes, never calls the eager model. It tests math and graph
    wiring, not cycle timing, stop tokens, hardware lowering, or routing logic.
    """
    values, stores = {}, {}
    for node in topological_sort(graph):
        if isinstance(node, LinearOffChipLoad):
            values[node] = node.underlying
        elif isinstance(node, UnaryMap):
            a, fn = values[node.input], node.fn
            if isinstance(fn, map_fn.MulImmediate): value = a*fn.constant
            elif isinstance(fn, map_fn.AddImmediate): value = a+fn.constant
            elif isinstance(fn, map_fn.RowWiseSum): value = a.sum(-1, keepdim=True)
            elif isinstance(fn, map_fn.RowWiseMax): value = a.max(-1, keepdim=True).values
            elif isinstance(fn, map_fn.Rsqrt): value = a.rsqrt()
            elif isinstance(fn, map_fn.Exp): value = a.exp()
            else: raise AssertionError(f'unsupported unary: {fn}')
            values[node] = value
        elif isinstance(node, BinaryMap):
            a, b, fn = values[node.in1], values[node.in2], node.fn
            if isinstance(fn, map_fn.Matmul): value = a@(b.transpose(-1,-2) if fn.weight_transposed else b)
            elif isinstance(fn, map_fn.Add): value = a+b
            elif isinstance(fn, map_fn.Sub): value = a-b
            elif isinstance(fn, map_fn.Mul): value = a*b
            elif isinstance(fn, map_fn.Div): value = a/b
            elif isinstance(fn, map_fn.Max): value = torch.maximum(a,b)
            else: raise AssertionError(f'unsupported binary: {fn}')
            values[node] = value
        elif isinstance(node, Bufferize):
            assert not node.off_chip and node.rank == 1
            values[node] = values[node.input]
        elif isinstance(node, Streamify):
            assert not node.repeat_factor and node.rank == 1
            values[node] = values[node.input]
        elif isinstance(node, RepeatStatic):
            values[node] = values[node.input].unsqueeze(0).expand(node.repeat_factor,-1,-1)
        elif isinstance(node, Accum):
            assert node.fn.__class__.__name__ == "Add" and node.accum_rank == 1
            values[node] = values[node.input].sum(0)
        elif isinstance(node, OffChipStore):
            stores[node.store_file_name] = values[node.input]
        else:
            raise AssertionError(f'unsupported node: {node}')
        if node in values:
            dtype = node.stream.stream_dtype
            dtype = getattr(dtype, "buff_dtype", dtype)
            assert tuple(values[node].shape[-2:]) == dtype.shape
    return values, stores


def small_fixture(past=9, seed=5):
    # Deliberately unequal hidden=24, query width=32; 4Q/2KV GQA.
    c = GPTOSSConfig(hidden_size=24, intermediate_size=16, num_attention_heads=4,
                     num_key_value_heads=2, head_dim=8, num_experts=8,
                     experts_per_token=4, sliding_window=4, rope_scaling_factor=1)
    w = synthetic_weights(c, seed=seed, device='cpu')
    g = torch.Generator().manual_seed(seed+1)
    x = torch.randn(1,c.hidden_size,generator=g)
    kv = [torch.randn(past,c.num_key_value_heads,c.head_dim,generator=g) for _ in range(2)]
    return c,w,x,*kv


@pytest.mark.parametrize('layer_index', [0,1])
@pytest.mark.parametrize('past', [0,2,3,9])
@pytest.mark.parametrize('large', [False, True])
def test_step_layer_matches_eager(layer_index,past,large,tmp_path):
    c,w,x,k,v = small_fixture(past)
    if large:
        # Exercise gate upper clamp, linear both clamps, negative gate tail,
        # learned sink participation, and stable softmax under large scores.
        w['mlp.mlp1_bias'][:,::2] = torch.linspace(-30,30,c.intermediate_size)
        w['mlp.mlp1_bias'][:,1::2] = torch.linspace(30,-30,c.intermediate_size)
        w['attn.qkv.weight'] *= 12
        w['attn.sinks'] = torch.tensor([-40., 10., 50., -30.])
    expected=reference_layer(x,k,v,w,c,layer_index=layer_index)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=layer_index,store_prefix='test')
    actual,_=evaluate_graph(layer.graph)
    for key in ('output','router_logits','routing_weights','residual','normalized'):
        torch.testing.assert_close(actual[getattr(layer,key)],expected[key],atol=3e-5,rtol=3e-4)
    selected = actual[layer.router_logits].topk(c.experts_per_token,dim=-1).indices[0]
    assert selected.tolist()==list(layer.selected_experts)
    for h in range(c.num_key_value_heads):
        torch.testing.assert_close(actual[layer.current_k[h]],expected['current_k'][:,h],atol=2e-5,rtol=2e-4)
        torch.testing.assert_close(actual[layer.current_v[h]],expected['current_v'][:,h],atol=2e-5,rtol=2e-4)
    assert layer.traffic_bytes()['kv_write']==2*c.kv_width*4
    cache_tokens=min(past,c.sliding_window-1) if layer_index==0 else past
    assert layer.traffic_bytes().get('kv_read',0)==2*cache_tokens*c.kv_width*4


def test_fullshape_meta_graph_inventory():
    c=GPTOSSConfig(); w=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta')
    kv=torch.empty(2047,c.num_key_value_heads,c.head_dim,device='meta')
    for idx,kv_bytes in ((0,524288),(1,8388608)):
        layer=build_layer(x,kv,kv,w,range(4),c,layer_index=idx)
        traffic=layer.traffic_bytes()
        assert traffic['weights']==505968128
        assert traffic['kv_read']+traffic['kv_write']==kv_bytes
        assert traffic['activation_read']==traffic['activation_write']==11520
        assert tuple(layer.output.stream.stream_dtype.shape)==(1,2880)
        assert len([n for n in layer.graph if isinstance(n, LinearOffChipLoad) and n.underlying.device.type=='meta'])>100
        assert sum(n.off_chip_traffic() for n in layer.graph)==sum(traffic.values())
        # Four selected experts fetched, never all 128.
        expert_bytes=sum(e['bytes'] for e in layer.manifest if e['name'].startswith('mlp.expert'))
        assert expert_bytes==(3*2880*2880+3*2880)*4*4


def test_yarn_concentration_and_long_position():
    c=GPTOSSConfig()
    cos,sin=rotary_values(c,100_000)
    torch.testing.assert_close(cos.square()+sin.square(),torch.full_like(cos,(1+.1*np.log(32))**2))
    assert not torch.allclose(cos,rotary_values(replace(c,rope_scaling_factor=1),100_000)[0])


def test_topk_fixture_validated():
    c,w,x,k,v=small_fixture()
    for indices in ([0,0,1,2],[0,1,2],[0,1,2,8]):
        with pytest.raises(ValueError,match='top-k'):
            build_layer(x,k,v,w,indices,c)


def test_serializes_only_existing_step_primitives(tmp_path,monkeypatch):
    from sim import serialize
    from rewrite.broadcast import infer_broadcast
    c,w,x,k,v=small_fixture()
    expected=reference_layer(x,k,v,w,c)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,store_prefix='test')
    monkeypatch.chdir(tmp_path)
    serialize(infer_broadcast(layer.graph),'layer.pb',True)
    assert (tmp_path/'layer.pb').stat().st_size>1000


@pytest.mark.parametrize('layer_index', [0,1])
@pytest.mark.parametrize('past', [0,3,9])
def test_native_step_runtime(tmp_path,monkeypatch,layer_index,past):
    step_perf=pytest.importorskip('step_perf')
    from sim import serialize, HBMConfig, SimConfig
    from rewrite.broadcast import infer_broadcast
    c,w,x,k,v=small_fixture(past)
    expected=reference_layer(x,k,v,w,c,layer_index=layer_index)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=layer_index,store_prefix='test',cache_tile_multiple=4)
    monkeypatch.chdir(tmp_path)
    serialize(infer_broadcast(layer.graph),'layer.pb',True)
    code = f"import sys; sys.path[:0] = {sys.path!r}; " + (
        "import step_perf; from sim import HBMConfig, SimConfig; "
        "passed,*_=step_perf.run_graph('layer.pb',False,HBMConfig(64,32,2,2,1,14),"
        "SimConfig(channel_depth=2),None); assert passed")
    run = subprocess.run([sys.executable,'-c',code],capture_output=True,text=True,timeout=30)
    assert run.returncode == 0, run.stdout + run.stderr
    actual=torch.from_numpy(np.load('test_output.npy')).reshape_as(expected['output'])
    torch.testing.assert_close(actual,expected['output'],atol=3e-5,rtol=3e-4)
    logits=torch.from_numpy(np.load('test_router.npy')).reshape_as(expected['router_logits'])
    assert logits.topk(c.experts_per_token,dim=-1).indices[0].tolist()==list(layer.selected_experts)


@pytest.mark.parametrize('layer_index', [0,1])
def test_masked_cache_padding_preserves_math(layer_index):
    c,w,x,k,v=small_fixture(9)
    expected=reference_layer(x,k,v,w,c,layer_index=layer_index)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=layer_index,cache_tile_multiple=4)
    actual,_=evaluate_graph(layer.graph)
    torch.testing.assert_close(actual[layer.output],expected['output'],atol=3e-5,rtol=3e-4)
    active=min(9,c.sliding_window-1) if layer_index==0 else 9
    assert layer.graph.graph['padded_past_tokens']==((active+3)//4)*4
    assert layer.traffic_bytes()['kv_read']==((active+3)//4)*4*2*c.kv_width*4


def test_example_infers_distinct_edges_for_square(tmp_path,monkeypatch):
    from programs.gpt_oss_layer import build_graph
    from step_py.ops import Broadcast
    monkeypatch.chdir(tmp_path)
    monkeypatch.delenv('GPT_OSS_FULL',raising=False)
    graph=build_graph()
    squares=[node for node in graph if isinstance(node,BinaryMap)
             and isinstance(node.fn,map_fn.Mul) and isinstance(node.in1,tuple)
             and isinstance(node.in2,tuple) and node.in1[0] is node.in2[0]]
    assert len(squares)==2
    assert not any(isinstance(n,OffChipStore) and n.store_file_name.endswith('_routing') for n in graph)
    assert any(isinstance(n,OffChipStore) and n.store_file_name.endswith('_router') for n in graph)
    for square in squares:
        assert isinstance(square.in1[0],Broadcast)
        assert square.in1[1]!=square.in2[1]


@pytest.mark.parametrize('tp,ep',[(1,1),(1,4),(2,2),(3,3),(5,1),(16,1)])
@pytest.mark.parametrize('multiple',[1,4,16])
def test_streamed_expert_waves_match_eager(tp,ep,multiple):
    c,w,x,k,v=small_fixture()
    # Unequal per-expert output biases catch accidental TP-fold bias scaling.
    w['mlp.mlp2_bias']+=torch.arange(c.num_experts)[:,None]*.4
    w['mlp.mlp1_bias'][:,::2]=torch.linspace(-20,20,c.intermediate_size)
    w['mlp.mlp1_bias'][:,1::2]=torch.linspace(20,-20,c.intermediate_size)
    expected=reference_layer(x,k,v,w,c,layer_index=1)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=1,
                      tensor_parallel=tp,expert_parallel=ep,shard_tile_multiple=multiple)
    actual,_=evaluate_graph(layer.graph)
    torch.testing.assert_close(actual[layer.output],expected['output'],atol=5e-5,rtol=3e-4)
    schedule=layer.expert_kernel.schedule
    assert schedule['rank_count']==tp*ep
    assert schedule['waves']==(4+ep-1)//ep
    private=[node for node in layer.graph if node.chiplet_placement is not None]
    assert {node.chiplet_placement.shard for node in private}==set(range(tp*ep))
    assert {node.chiplet_placement.domain for node in private}=={0}
    for group in schedule['groups']:
        spans=group['ranks']
        assert sum(rank['valid_width'] for rank in spans)==c.intermediate_size
        assert all(rank['padded_width']%multiple==0 for rank in spans)
        readers=[entry for entry in layer.expert_kernel.manifest if entry['ep_group']==group['ep_group']]
        assert sum(entry['name']=='mlp.expert.down.bias' for entry in readers)==1
        assert sum(entry['name']=='mlp.expert.down.weight' for entry in readers)==tp
        assert all(entry['waves']==(1 if entry['name']=='routing.pad' else schedule['waves']) for entry in readers)


def test_streamed_fullshape_tp64_reuses_ranks():
    c=GPTOSSConfig();w=synthetic_weights(c)
    x=torch.empty(1,c.hidden_size,device='meta');kv=torch.empty(2047,8,64,device='meta')
    layer=build_layer(x,kv,kv,w,range(4),c,tensor_parallel=64,expert_parallel=1,shard_tile_multiple=16)
    schedule=layer.expert_kernel.schedule
    assert schedule['rank_count']==64 and schedule['waves']==4
    assert schedule['chiplet_grid_shape']==(8,8)
    assert {n.chiplet_placement.grid_shape for n in layer.graph if n.chiplet_placement is not None}=={(8,8)}
    assert schedule['groups'][0]['experts']==[0,1,2,3]
    assert all(rank['valid_width']==45 and rank['padded_width']==48 for rank in schedule['groups'][0]['ranks'])
    down=[n for n in layer.expert_kernel.manifest if n['name']=='mlp.expert.down.weight']
    assert len(down)==64
    wave_readers={e['node_id'] for e in layer.expert_kernel.manifest if e['name']!='routing.pad'}
    assert {tuple(node.stream.shape) for node in layer.graph if node.instance_id in wave_readers}=={(1,1,4)}
    assert sum(entry['bytes'] for entry in down)==64*4*2880*48*4


@pytest.mark.parametrize('kwargs',[{'tensor_parallel':0},{'tensor_parallel':True},
    {'expert_parallel':0},{'expert_parallel':5},{'tensor_parallel':17},
    {'shard_tile_multiple':0}])
def test_streamed_experts_reject_invalid_configs(kwargs):
    kwargs=dict(kwargs)
    c,w,x,k,v=small_fixture()
    with pytest.raises(ValueError):
        build_layer(x,k,v,w,range(4),c,tensor_parallel=kwargs.pop('tensor_parallel',1),
                    expert_parallel=kwargs.pop('expert_parallel',1),**kwargs)


@pytest.mark.parametrize('tp,ep,multiple',[(3,3,4),(8,1,4),(3,3,16),(8,1,16),(64,1,16)])
def test_native_streamed_experts(tmp_path,monkeypatch,tp,ep,multiple):
    pytest.importorskip('step_perf')
    from sim import serialize
    from rewrite.broadcast import infer_broadcast
    c,w,x,k,v=small_fixture()
    if tp==64:
        c=replace(c,intermediate_size=128)
        w=synthetic_weights(c,seed=5,device='cpu')
    w['mlp.mlp2_bias']+=torch.arange(c.num_experts)[:,None]*.4
    expected=reference_layer(x,k,v,w,c,layer_index=1)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=1,store_prefix='test',
                      tensor_parallel=tp,expert_parallel=ep,shard_tile_multiple=multiple)
    monkeypatch.chdir(tmp_path)
    serialize(infer_broadcast(layer.graph),'layer.pb',True)
    code = f"import sys; sys.path[:0] = {sys.path!r}; " + (
        "import step_perf; from sim import HBMConfig, SimConfig; "
        "passed,*_=step_perf.run_graph('layer.pb',False,HBMConfig(64,32,2,2,1,14),"
        "SimConfig(channel_depth=2),None); assert passed")
    run=subprocess.run([sys.executable,'-c',code],capture_output=True,text=True,timeout=30)
    assert run.returncode==0,run.stdout+run.stderr
    actual=torch.from_numpy(np.load('test_output.npy')).reshape_as(expected['output'])
    torch.testing.assert_close(actual,expected['output'],atol=5e-5,rtol=3e-4)



def test_expert_wave_count_does_not_allocate_more_operators():
    from collections import Counter
    c,w,x,k,v=small_fixture()
    inventories=[]
    for topk in (4,8):
        config=replace(c,experts_per_token=topk)
        layer=build_layer(x,k,v,w,range(topk),config,tensor_parallel=4,expert_parallel=1,shard_tile_multiple=16)
        private=[n for n in layer.graph if n.chiplet_placement is not None]
        inventories.append(Counter((type(n).__name__,type(n.fn).__name__ if hasattr(n,'fn') else '') for n in private))
        assert layer.expert_kernel.schedule['waves']==topk
        assert len([entry for entry in layer.expert_kernel.manifest if entry['name']=='mlp.expert.down.weight'])==4
    assert inventories[0]==inventories[1]


@pytest.mark.parametrize('attention', ['materialized','flashdecode'])
def test_hardware_example_has_acyclic_context_schedule(tmp_path, monkeypatch, attention):
    import importlib.util
    from pathlib import Path
    import networkx as nx
    path = Path(__file__).resolve().parents[1] / 'example/programs/gpt_oss_layer.py'
    spec = importlib.util.spec_from_file_location('gpt_oss_hardware_example', path)
    example = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(example)
    monkeypatch.chdir(tmp_path)
    monkeypatch.setenv('GPT_OSS_ATTENTION', attention)
    monkeypatch.setenv('GPT_OSS_FULL', '0')
    monkeypatch.setenv('GPT_OSS_TP', '4')
    monkeypatch.setenv('GPT_OSS_EP', '2')
    monkeypatch.setenv('GPT_OSS_PHASED', '1')
    graph = example.build_graph()
    contexts = nx.DiGraph()
    contexts.add_edges_from((a.group_id, b.group_id) for a,b in graph.edges()
                           if a.group_id != b.group_id)
    assert list(nx.topological_sort(contexts)) == ([0,2,*range(3,11),20,21] if attention == "flashdecode" else [0,20,21])
    import json
    manifest = json.loads(Path('gpt_oss_layer_manifest.json').read_text())
    assert manifest['hardware_phased']
    assert manifest['expert_kernel']['rank_count'] == 8
    # Top-k=4 fits a single 16-wide hardware tile; no unsupported narrow PMU row.
    assert manifest['reconvergence_buffers']
    assert not any(item['role'].startswith('routing.')
                   for item in manifest['reconvergence_buffers'])


def test_reduction_and_residual_bypasses_are_explicit_onchip_buffers():
    c,w,x,k,v = small_fixture(past=9)
    layer = build_layer(x,k,v,w,range(4),c)
    buffers = [n for n in layer.graph if isinstance(n, Bufferize)]
    roles = layer.graph.graph['reconvergence_buffers']
    assert len(buffers) == 6 + 2*c.num_attention_heads
    assert {r['node_id'] for r in roles} == {n.instance_id for n in buffers}
    assert {'attn.norm.scale.reduction_bypass','mlp.norm.scale.reduction_bypass',
            'attn.residual_bypass','mlp.residual_bypass'} <= {r['role'] for r in roles}
    for node in buffers:
        assert not node.passthrough and not node.off_chip
        replay = next(n for n in layer.graph if isinstance(n, Streamify) and n.input is node)
        assert replay.stream == node.input.stream
    plain = build_layer(x,k,v,w,range(4),c,buffer_reconvergence=False)
    assert not any(isinstance(n, Bufferize) for n in plain.graph)
    assert layer.traffic_bytes() == plain.traffic_bytes()
    a,_=evaluate_graph(layer.graph); b,_=evaluate_graph(plain.graph)
    torch.testing.assert_close(a[layer.output],b[plain.output])
