"""Focused native regression for final-state filtering in spatial FlashDecode.

Eight heads each scan sixteen KV tiles; D=64 spans four native tiles. Stores
must receive m=8, l=8, O=32 tiles plus one End each, not all scan trajectories.
Run on the regular-PMU fabric. Tensor-mocked Bluesim checks control only;
spatial attention numerical correctness is tested separately.
"""
from types import SimpleNamespace
import os
import torch
from networkx import MultiDiGraph
from step_py.ops import LinearOffChipLoad, Bufferize, Streamify, OffChipStore
from step_py.utility_ops import MetadataGen
from step_py.kernels.online_softmax import _online_softmax_tail
from rewrite.broadcast import infer_broadcast

OUTPUT_STEM='spatial_attention_partials'
PHASE_NAMES={0:'inputs',2:'local_attention',3:'partial_outputs'}


def build_graph(seed=42):
    graph=MultiDiGraph();heads=8;steps=16;d=64;n=16
    chunks=int(os.environ.get('SPATIAL_PARTIAL_CHUNKS','1'))
    if chunks<1 or steps%chunks:
        raise ValueError('chunk count must divide sixteen steps')
    rng=torch.Generator().manual_seed(seed)
    def load(value,tile):
        node=LinearOffChipLoad(value,(heads*steps,steps,1),(1,heads,steps),*tile,1,group_id=0)
        graph.add_node(node);return node
    scores=load(torch.randn(1,heads,steps,1,n,generator=rng),(1,n))
    values=load(torch.randn(1,heads,steps,d,n,generator=rng),(d,n))
    counter=MetadataGen(torch.tensor(steps//chunks,dtype=torch.uint64),group_id=2)
    partials=_online_softmax_tail(graph,
        SimpleNamespace(query_per_kvhead=1,num_kv_heads=heads,head_dim=d),
        scores,values,counter,{k:1024 for k in ('matmul','exp','multv',
            'tile_wise_rowsum','intra_tile_rowsum','softmax_div')},2,
        chunk_factor=chunks,chunk_ctr_metadata=counter,scores_masked=True,
        return_partial=True)
    for name,node in zip(('m','l','O'),partials):
        held=Bufferize(graph,node,1,group_id=2)
        ready=Streamify(graph,held,[],1,group_id=2)
        OffChipStore(graph,ready,1,store_file_name=f'partial_{name}',group_id=3)
    for node in graph:
        node.on_chiplet(domain=1,shard=0,grid_shape=(1,1))
    return infer_broadcast(graph)
