"""Full-size GPT-OSS attention-only fixture, including sinks/current token.

BOUNDED_CONTEXT includes current token; BOUNDED_HP controls head partitions.
C=8 feedback PMUs, 64 chiplets, and 16-token bounded KV blocks by default.
"""
import json
import os
import torch
from networkx import MultiDiGraph
from step_py.ops import LinearOffChipLoad, OffChipStore
from step_py.kernels import SpatialAttentionConfig, build_spatial_attention
from rewrite.broadcast import infer_broadcast
OUTPUT_STEM='bounded_spatial_attention'
PHASE_NAMES=None

def build_graph(seed=42):
    global PHASE_NAMES
    context=int(os.environ.get('BOUNDED_CONTEXT','2048'))
    hp=int(os.environ.get('BOUNDED_HP','8'))
    chunks=int(os.environ.get('BOUNDED_CHUNKS','8'))
    if context<1: raise ValueError('context includes current token')
    rng=torch.Generator().manual_seed(seed)
    graph=MultiDiGraph()
    def load(t):
        node=LinearOffChipLoad(t.reshape(1,-1),(0,),(1,),1,t.numel(),1,group_id=0)
        graph.add_node(node)
        return node
    queries=[load(torch.randn(64,generator=rng)) for _ in range(64)]
    current_k=[load(torch.randn(64,generator=rng)) for _ in range(8)]
    current_v=[load(torch.randn(64,generator=rng)) for _ in range(8)]
    k,v=[torch.randn(context-1,8,64,generator=rng) for _ in range(2)]
    result=build_spatial_attention(graph,queries,current_k,current_v,k,v,
        SpatialAttentionConfig(64,8,64),sinks=torch.linspace(-4.,4.,64),
        head_parallel_degree=hp,sequence_parallel_degree=64//hp,grid_shape=(8,8),
        local_chunks=chunks,tile_tokens=16,feedback_buffer=True)
    phase=result.schedule['phase_groups']
    PHASE_NAMES={0:'queries',phase['local']:'local_attention'}
    PHASE_NAMES.update({n:f'merge_{n}' for n in phase['merge_levels']})
    PHASE_NAMES[phase['normalize']]='normalize'
    for h,node in enumerate(result.heads):
        OffChipStore(graph,node,1,store_file_name=f'output_{h}',group_id=phase['normalize'])
    with open('bounded_spatial_attention_manifest.json','w') as f:
        json.dump(dict(attention=result.schedule,readers=result.manifest),f,indent=2)
    return infer_broadcast(graph)
