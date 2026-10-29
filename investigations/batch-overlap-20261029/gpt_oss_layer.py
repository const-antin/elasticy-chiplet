"""Reduced GPT-OSS decode fixture for run_flow.py, using real STeP primitives.

    python scripts/run_flow.py gpt_oss_layer -c

GPT_OSS_CONTEXT includes the current token (default17; 16 cached tokens).
GPT_OSS_TP/GPT_OSS_EP select fixed rank groups (default64x1), reused over expertwaves.
GPT_OSS_PHASED=1 separates attention, expert waves, and final residual for hardware.
GPT_OSS_LAYER_INDEX defaults0 (windowed); odd indices use full attention.
GPT_OSS_FULL=1 selects the full120B dimensions with shared synthetic expert data.
The default fixture preserves distinct residual/Q widths and GQA; it is not120B timing.
GPT_OSS_LOCAL_CHUNKS controls independent FlashDecode scan contexts.
GPT_OSS_FEEDBACK_BUFFER=1 requests PMUs on all three scan feedback paths.
GPT_OSS_BALANCED_OUTPUT=1 (default) reduces output projections with a binary tree.
GPT_OSS_REDUCTION_TOPOLOGY=linear overrides attention, output and expert TP
reductions with streaming row-then-column neighbor chains.
For bounded IO-PMU read-ahead, compile with HWSIM_IO_PREFETCH_TILES=512.
For C=8 on grid_n=4, HWSIM_REUSE_BOUNDARY_PMU_SLOTS=1 lets phase-boundary
buffers share idle PMU stages in existing same-chiplet compute/matmul groups.
The tested 8x8, HP=8/SP=8 fixture additionally uses
HWSIM_PACK_OWNER_RESERVATIONS='{"1":{"PMU":2,"MMU":1}}' to leave native
attention capacity for buffers still live from projection. This is compiler
headroom, not a reduction in physical resource counts.
This retains four-port checks and pins each host through the buffer's last
consumer phase; it does not remove buffering or enlarge local link tables.
GPT_OSS_LIVE_TOPK=1 selects experts from the live router.
GPT_OSS_TOPK_SIM_OVERRIDE=1 preserves the router/selection dependency and k
selection cycles, then substitutes a reference mask for compact-payload BSV.
Without live top-k, the host writes expert IDs to MetadataGen_<id>.npy.
The graph reads them at runtime for both weight selection and live logits.
All-expert TP shards are serialized; selected experts are never prepacked.
Bluesim currently uses trigger-only lowering and synthetic tensor data, so
hardware results validate control/timing, not numerical addresses.
"""
import json
from pathlib import Path
import os

import numpy as np
import torch
from rewrite.broadcast import infer_broadcast
from end_to_end.gpt_oss import GPTOSSConfig, synthetic_weights, reference_layer
from end_to_end.gpt_oss_batched import build_layer

OUTPUT_STEM = 'gpt_oss_layer'
DEFAULT_SEED = 42
PHASE_NAMES = None


def build_graph(seed=DEFAULT_SEED):
    c = GPTOSSConfig(hidden_size=128, intermediate_size=128,
                     num_attention_heads=16, num_key_value_heads=2,
                     head_dim=16, num_experts=16, experts_per_token=4,
                     rope_scaling_factor=1)
    full = os.environ.get('GPT_OSS_FULL', '0') == '1'
    if full:
        c = GPTOSSConfig()
    context = int(os.environ.get('GPT_OSS_CONTEXT', '2048' if full else '17'))
    index = int(os.environ.get('GPT_OSS_LAYER_INDEX', '0'))
    tp = int(os.environ.get('GPT_OSS_TP', '64'))
    ep = int(os.environ.get('GPT_OSS_EP', '1'))
    if context < 1:
        raise ValueError('GPT_OSS_CONTEXT must include at least the current token')
    if full:
        # Allocate one physical synthetic expert, expose128 logical experts.
        # Each selected expert still owns independent off-chip read streams.
        from dataclasses import replace
        w = synthetic_weights(replace(c,num_experts=1,experts_per_token=1),seed=seed,device='cpu')
        w['mlp.gate.weight'] = torch.randn(c.num_experts,c.hidden_size,generator=torch.Generator().manual_seed(seed+2))*.02
        w['mlp.gate.bias'] = torch.linspace(-.1,.1,c.num_experts)
        for name in ('mlp1_weight','mlp1_bias','mlp2_weight','mlp2_bias'):
            tensor=w['mlp.'+name]
            w['mlp.'+name]=tensor[:1].expand(c.num_experts,*tensor.shape[1:])
    else:
        w = synthetic_weights(c, seed=seed, device='cpu')
    generator = torch.Generator().manual_seed(seed+1)
    batch=int(os.environ.get("GPT_OSS_BATCH_SIZE","2"))
    x = torch.randn(batch,c.hidden_size,generator=generator)
    k,v = [torch.randn(batch,context-1,c.num_key_value_heads,c.head_dim,generator=generator)
           for _ in range(2)]
    refs=[reference_layer(x[i:i+1],k[i],v[i],w,c,layer_index=index) for i in range(batch)]
    expected={name:torch.cat([r[name] for r in refs]) for name in ('output','router_logits','routing_weights')}
    expected['selected_experts']=torch.stack([r['selected_experts'] for r in refs])
    result = build_layer(x,k,v,w,expected['selected_experts'],c,
                         layer_index=index,store_prefix=OUTPUT_STEM,cache_tile_multiple=16,
                         overlap_attention_merge=os.environ.get("GPT_OSS_OVERLAP_MERGE","0")=="1",
                         store_routing_weights=False,tensor_parallel=tp,
                         expert_parallel=ep,shard_tile_multiple=16,runtime_expert_indices=True,
                         live_topk=os.environ.get("GPT_OSS_LIVE_TOPK", "0") == "1",
                         batch_local_projections=os.environ.get('GPT_OSS_BATCH_LOCAL_PROJECTIONS','0')=='1',
                         neighbor_collectives=os.environ.get("GPT_OSS_NEIGHBOR_COLLECTIVES", "0") == "1",
                         reduction_topology=os.environ.get("GPT_OSS_REDUCTION_TOPOLOGY", "tree"),
                         balanced_output_reduction=os.environ.get("GPT_OSS_BALANCED_OUTPUT", "1") == "1",
                         attention_grid_shape=(int(os.environ.get('HWSIM_CHIPLET_GRID_Y','8')),int(os.environ.get('HWSIM_CHIPLET_GRID_X','8'))) if os.environ.get("GPT_OSS_ATTENTION", "flashdecode") == "flashdecode" else None,
                         attention_local_chunks=int(os.environ.get("GPT_OSS_LOCAL_CHUNKS", "1")),
                         attention_feedback_buffer=os.environ.get("GPT_OSS_FEEDBACK_BUFFER", "0") == "1",
                         head_parallel_degree=int(os.environ.get("GPT_OSS_HEAD_PARALLEL", "1")),
                         sequence_parallel_degree=(int(os.environ.get("GPT_OSS_SEQUENCE_PARALLEL", str(64//int(os.environ.get("GPT_OSS_HEAD_PARALLEL", "1")))))
                             if os.environ.get("GPT_OSS_ATTENTION", "flashdecode") == "flashdecode" else None))
    for i,ref in enumerate(refs):
        expected['routing_weights'][i]=ref['routing_weights'][0,torch.argsort(ref['selected_experts'])]
    if os.environ.get('GPT_OSS_TOPK_SIM_OVERRIDE','0')=='1':
        occupied={entry['node_id'] for entry in result.manifest}
        for record,ref in zip(result.graph.graph['live_topk_requests'],refs):
            mock_id=next(i for i in range(511,-1,-1) if i not in occupied)
            occupied.add(mock_id)
            node=next(n for n in result.graph if n.instance_id==record['topk_id'])
            node.fn.mock_file=mock_id
            mask=sum(1 << int(e) for e in ref['selected_experts'])
            Path(f'{mock_id}.hex').write_text(f'{mask:064x}\n')
            record.update(mock_file=mock_id,selection='timed_simulation_override')
    phased=os.environ.get('GPT_OSS_PHASED','0')=='1'
    global PHASE_NAMES
    PHASE_NAMES={0:'projection',2:'local_attention_and_merge' if os.environ.get('GPT_OSS_OVERLAP_MERGE')=='1' else 'local_attention',3:'attention_merge',4:'attention_normalize',5:'output_projection_router'}
    if os.environ.get('GPT_OSS_OVERLAP_MERGE')=='1':PHASE_NAMES.pop(3)
    for i in range(batch):
        PHASE_NAMES[20+2*i]=f'router_request_{i}'
        PHASE_NAMES[21+2*i]=f'experts_request_{i}'
    PHASE_NAMES[20+2*batch]='residual'
    PHASE_NAMES={g:name for g,name in PHASE_NAMES.items() if any(n.group_id==g for n in result.graph)}
    for name in ('output','router_logits','routing_weights'):
        np.save(f'{OUTPUT_STEM}_expected_{name}.npy',expected[name].numpy())
    with open(f'{OUTPUT_STEM}_manifest.json','w') as f:
        json.dump(dict(config=c.__dict__, context=context, layer_index=index,batch_size=batch,
                       overlap_attention_merge=os.environ.get("GPT_OSS_OVERLAP_MERGE")=="1",
                       live_topk_requests=result.graph.graph["live_topk_requests"],
                       selected_experts=result.selected_experts,
                       full_model_dimensions=full, cache_tile_multiple=16, hardware_phased=phased,
                       precision='FP32', routing=result.graph.graph.get('live_topk', {}).get('selection', 'runtime host expert-index files; verify live logits'),
                       live_topk=result.graph.graph.get('live_topk'),
                       expert_kernel=result.expert_kernel.schedule,
                       flashdecode=result.graph.graph.get("flashdecode"),
                       traffic_bytes=result.traffic_bytes(), streams=result.manifest,
                       reconvergence_buffers=result.graph.graph.get("reconvergence_buffers", []),
                       output_projection_reduction=result.graph.graph["output_projection_reduction"]),f,indent=2)
    return infer_broadcast(result.graph)
