"""Focused native regression for final-state filtering in spatial FlashDecode.

Eight heads each scan sixteen KV tiles; D=64 spans four native tiles. Stores
must receive m=8, l=8, O=32 tiles plus one End each, not all scan trajectories.
Run on the regular-PMU fabric. Tensor-mocked Bluesim checks control only;
spatial attention numerical correctness is tested separately.
"""
import torch
from networkx import MultiDiGraph
from step_py.ops import LinearOffChipLoad, Bufferize, Streamify, OffChipStore
from step_py.kernels.online_softmax import reduce_blocks
from rewrite.broadcast import infer_broadcast

OUTPUT_STEM='spatial_attention_partials'
PHASE_NAMES={0:'inputs',2:'local_attention',3:'partial_outputs'}


def build_graph(seed=42):
    graph=MultiDiGraph();heads=8;steps=16;d=64;n=16
    rng=torch.Generator().manual_seed(seed)
    def load(value,tile):
        node=LinearOffChipLoad(value,(heads*steps,steps,1),(1,heads,steps),*tile,1,group_id=0)
        graph.add_node(node);return node
    scores=load(torch.randn(1,heads,steps,1,n,generator=rng),(1,n))
    values=load(torch.randn(1,heads,steps,d,n,generator=rng),(d,n))
    partials=reduce_blocks(graph,scores,values,group_id=2,compute_bw=1024)
    for name,node in zip(('m','l','O'),partials):
        held=Bufferize(graph,node,1,group_id=2)
        ready=Streamify(graph,held,[],1,group_id=2)
        OffChipStore(graph,ready,1,store_file_name=f'partial_{name}',group_id=3)
    for node in graph:
        node.on_chiplet(domain=1,shard=0,grid_shape=(1,1))
    return infer_broadcast(graph)
