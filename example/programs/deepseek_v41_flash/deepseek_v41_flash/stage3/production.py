"""Full released shapes: structural lowering only, no allocated checkpoint."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import sys
import numpy as np
import torch

MODEL=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(MODEL))
from window_layer import released_config,weights,variant
from spatial_layer import build_spatial_layer
from precision import LEGACY, BF16, contract, audit_serialized_graph
from sim import serialize
from kimi_k26.dfsim_router import adapt_router
from minimax_m3.dfsim_index import read_graph

p=argparse.ArgumentParser()
p.add_argument("--layer",type=int,choices=[0,1,2,3,14,20,21,24],required=True)
p.add_argument("--context",type=int,choices=[2048,131072],required=True)
p.add_argument("--out",type=Path,required=True)
p.add_argument("--direct-row-pack",action="store_true")
p.add_argument("--evaluation-variant",choices=[LEGACY,BF16],default=BF16)
p.add_argument("--hp",type=int,default=1)
p.add_argument("--sp",type=int,default=64)
p.add_argument("--chunks",type=int,default=8)
p.add_argument("--dim-shard",action="store_true")
a=p.parse_args()
out=a.out.resolve();out.mkdir(parents=True,exist_ok=False)
c=released_config();w=weights(c,device="meta");v=variant(a.layer);position=a.context-1
x=torch.empty(c.hc,c.d,device="meta")
cache=torch.empty(c.window-1,c.hd,device="meta")
pre=torch.empty(c.hc,device="meta")
comp=engram=pool=None
if v["ratio"]:
    n=a.context//v["ratio"]
    comp=dict(cache=torch.empty(n,c.hd,device="meta"),indices=list(range(512)))
    if v["index_source"]:
        comp.update(index_keys=torch.empty(n,128,device="meta"),
                    index_weights=dict(q=torch.empty(32,128,c.qr,device="meta"),
                                       weights=torch.empty(32,c.d,device="meta")))
    if v["kv_source"]:
        comp["source"]=dict(
            compressor=dict(kv_weight=torch.empty(c.hd,c.d,device="meta"),
                            gate_weight=torch.empty(c.hd,c.d,device="meta"),
                            norm_weight=torch.empty(c.hd,device="meta"),
                            previous_kv=torch.empty(1,c.hd,device="meta"),
                            previous_scores=torch.empty(1,c.hd,device="meta"),
                            ratio=v["ratio"],slot=position%v["ratio"]),
            index_k=torch.empty(128,c.hd,device="meta"),
            index_norm=torch.empty(128,device="meta"))
    if v["candidate_source"]:comp.update(candidate_source=True,topk_blocks=2048,block_size=8)
    if a.layer==24:
        # Explicit prior-layer boundary state, never selected by this host.
        pool=torch.stack([torch.zeros(2048),torch.arange(2048).float()])
if v["engram"]:
    engram=dict(table=torch.empty(384006168 if a.layer==1 else 384016682,256,device="meta"),
                hash_ids=list(range(24)),projection=torch.empty((c.hc+1)*c.d,24*256,device="meta"),
                q_weight=torch.empty(c.hc,c.d,device="meta"),k_weight=torch.empty(c.hc,c.d,device="meta"))
g=build_spatial_layer(a.layer,x,cache,pre,w,c,position=position,compressed=comp,
                     engram=engram,candidate_state=pool,grid_shape=(8,8),
                     head_parallel_degree=a.hp,sequence_parallel_degree=a.sp,
                     local_chunks=a.chunks,block_tokens=16,index_block=32,direct_row_pack=a.direct_row_pack,precision_variant=a.evaluation_variant,dim_shard=a.dim_shard)
os.chdir(out);serialize(g,"graph.pb",False)
paths={}
for node in g:
    data=getattr(node,"underlying",None)
    if isinstance(data,torch.Tensor) and data.device.type!="meta":
        if data.numel()>1048576:raise ValueError("unexpected large concrete constant")
        name=f"{type(node).__name__}_{node.instance_id}.npy"
        np.save(name,data.detach().numpy());paths[node.instance_id]=name
pb=read_graph(out/"graph.pb")
for node in pb.operators:
    kind=node.WhichOneof("op_type")
    if node.id in paths and kind in ("linear_off_chip_load","random_off_chip_load","metadata_gen"):
        getattr(node,kind).npy_path=paths[node.id]
(out/"graph.pb").write_bytes(pb.SerializeToString())
report=dict(evaluation_variant=a.evaluation_variant,precision_contract=contract(a.evaluation_variant),layer=a.layer,variant=v,context=a.context,hp=a.hp,sp=a.sp,chunks=a.chunks,direct_row_pack=a.direct_row_pack,
            nodes=len(g),channel_depth=20,connections_per_physical_link=20,
            source_hashes={f.name:hashlib.sha256(f.read_bytes()).hexdigest() for f in MODEL.glob("*.py")},
            physical_link_occupancy_verified=False,scope="production structural export only",
            numerical_pass=False)
if "index_spatial" in g.graph:
    def ref(value):return [value[0].instance_id,value[1]] if isinstance(value,tuple) else [value.instance_id,0]
    spatial=g.graph["index_spatial"]
    report["index_selection"]=dict(
        source_sha256=hashlib.sha256((MODEL/"spatial_index.py").read_bytes()).hexdigest(),
        final=ref(spatial["final_state"]),
        local=[dict(rank=item["rank"],score=ref(item["score_stream"]),
                    pair=ref(item["candidate_pairs"]),scan=ref(item["scan"]),
                    final=ref(spatial["partials"][item["rank"]]),steps=item["steps"],
                    width=item["block_size"],offset=item["candidate_id_start"],
                    stride=item["candidate_id_stride"],valid_max=n-1,k=item["topk"])
               for item in spatial["local"]])
(out/"fixture.json").write_text(json.dumps(report,indent=2)+"\n")
adapt_router(out/"graph.pb",expected_width=384,expected_k=6,label="DeepSeekV41Flash")
if a.evaluation_variant==BF16:
    report["quantization_audit"]=audit_serialized_graph(read_graph(out/"graph.pb"))
    (out/"fixture.json").write_text(json.dumps(report,indent=2)+"\n")
print(json.dumps({k:v for k,v in report.items() if k!="index_selection"}))
