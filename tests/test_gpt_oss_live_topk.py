"""Live router selection must drive complete expert FFN numerics, independent of host IDs."""
import numpy as np
import pytest
import torch
from end_to_end.gpt_oss import build_layer, reference_layer, synthetic_weights
from test_gpt_oss_flashdecode import config, run_numeric


@pytest.mark.parametrize('layer_index,past', [(0,9), (1,33)])
def test_live_topk_complete_layer_ignores_host_selection(tmp_path,monkeypatch,layer_index,past):
    monkeypatch.chdir(tmp_path)
    c=config()
    w=synthetic_weights(c,seed=71,device='cpu')
    rng=torch.Generator().manual_seed(72)
    x=torch.randn(1,c.hidden_size,generator=rng)
    k,v=[torch.randn(past,c.num_key_value_heads,c.head_dim,generator=rng) for _ in range(2)]
    expected=reference_layer(x,k,v,w,c,layer_index=layer_index)
    selected=set(expected['selected_experts'].tolist())
    wrong=[i for i in range(c.num_experts) if i not in selected][:c.experts_per_token]
    layer=build_layer(x,k,v,w,wrong,c,layer_index=layer_index,
        tensor_parallel=4,expert_parallel=1,live_topk=True,
        attention_grid_shape=(2,2),head_parallel_degree=2,sequence_parallel_degree=2,
        attention_local_chunks=8,attention_feedback_buffer=True,
        neighbor_collectives=True,reduction_topology='linear',store_prefix='layer')
    assert layer.graph.graph['live_topk']['selection']=='step'
    assert not any(s['name'].startswith('routing.expert_indices') for s in layer.manifest)
    assert layer.expert_kernel.schedule['dispatch']=='runtime_indices'
    run_numeric(layer.graph,tmp_path)
    for name,key in [('output','output'),('router','router_logits')]:
        actual=torch.from_numpy(np.load(f'layer_{name}.npy')).reshape_as(expected[key])
        torch.testing.assert_close(actual,expected[key],atol=4e-5,rtol=4e-4)
    actual=torch.from_numpy(np.load('layer_routing.npy')).reshape_as(expected['routing_weights'])
    order=torch.argsort(expected['selected_experts'])
    torch.testing.assert_close(actual,expected['routing_weights'][:,order],atol=4e-5,rtol=4e-4)
