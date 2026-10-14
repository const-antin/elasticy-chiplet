"""Exercise temporal projection reuse with real full-layer STeP numerics."""
import numpy as np
import pytest
import torch
from end_to_end.gpt_oss import GPTOSSConfig,build_layer,reference_layer,synthetic_weights
from test_gpt_oss_flashdecode import run_numeric

@pytest.mark.parametrize('head_partitions',[2,4])
@pytest.mark.parametrize('query_heads',[16,32])
@pytest.mark.parametrize('layer_index',[0,1])
def test_batched_local_heads_match_eager(tmp_path,monkeypatch,layer_index,query_heads,head_partitions):
    monkeypatch.chdir(tmp_path)
    c=GPTOSSConfig(hidden_size=32,intermediate_size=32,num_attention_heads=query_heads,
        num_key_value_heads=4,head_dim=8,num_experts=8,experts_per_token=4,
        sliding_window=17,rope_scaling_factor=1)
    w=synthetic_weights(c,seed=72,device='cpu');rng=torch.Generator().manual_seed(73)
    x=torch.randn(1,32,generator=rng);k,v=[torch.randn(33,4,8,generator=rng) for _ in range(2)]
    expected=reference_layer(x,k,v,w,c,layer_index=layer_index)
    layer=build_layer(x,k,v,w,expected['selected_experts'],c,layer_index=layer_index,
        attention_grid_shape=(2,2),head_parallel_degree=head_partitions,sequence_parallel_degree=4//head_partitions,
        attention_local_chunks=8,attention_feedback_buffer=True,tensor_parallel=4,expert_parallel=1,
        neighbor_collectives=True,reduction_topology='linear',batch_local_projections=True,store_prefix='layer')
    assert layer.graph.graph['batch_local_projections']
    assert len(layer.graph.graph['output_projection_reduction']['leaves'])==4
    run_numeric(layer.graph,tmp_path)
    for name,key in [('output','output'),('router','router_logits'),('routing','routing_weights')]:
        actual=torch.from_numpy(np.load(f'layer_{name}.npy')).reshape_as(expected[key])
        torch.testing.assert_close(actual,expected[key],atol=4e-5,rtol=4e-4)
