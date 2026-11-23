"""Phase-parametric GPT-OSS fixture for scripts/run_flow.py.

GPT_OSS_PARALLEL_PLAN=/path/plan.json overrides the complete phase plan.
Default: the agreed 4x4 preset, full model dimensions, EP=1, local TP>=2.
GPT_OSS_CONTEXT includes the current token. Synthetic weights retain one shared
expert backing tensor; expert addresses are selected by the runtime router.
"""
import json
import os
from pathlib import Path
from dataclasses import replace
import torch
from end_to_end.gpt_oss import GPTOSSConfig, synthetic_weights
from end_to_end.gpt_oss_parallel import build_parallel_layer, PHASE_NAMES
from step_py.kernels.phase_parallel import LayerParallelism

OUTPUT_STEM='gpt_oss_parallel'


def build_graph(seed=42):
    plan_path=os.environ.get('GPT_OSS_PARALLEL_PLAN')
    if plan_path:
        plan=LayerParallelism.from_dict(json.loads(Path(plan_path).read_text()))
    else:
        plan=LayerParallelism.candidate((int(os.environ.get('HWSIM_CHIPLET_GRID_Y','4')),
                                        int(os.environ.get('HWSIM_CHIPLET_GRID_X','4'))))
    c=GPTOSSConfig()
    context=int(os.environ.get('GPT_OSS_CONTEXT','128'))
    if context<1:raise ValueError('context must include the current token')
    weights=synthetic_weights(replace(c,num_experts=1,experts_per_token=1),seed=seed,device='cpu')
    generator=torch.Generator().manual_seed(seed+1)
    weights['mlp.gate.weight']=torch.randn(c.num_experts,c.hidden_size,generator=generator)*.02
    weights['mlp.gate.bias']=torch.linspace(-.1,.1,c.num_experts)
    for key in ('mlp1_weight','mlp1_bias','mlp2_weight','mlp2_bias'):
        name='mlp.'+key;tensor=weights[name]
        weights[name]=tensor.expand(c.num_experts,*tensor.shape[1:])
    x=torch.randn(1,c.hidden_size,generator=generator)
    k,v=[torch.randn(context-1,c.num_key_value_heads,c.head_dim,generator=generator) for _ in range(2)]
    layer=build_parallel_layer(x,k,v,weights,c,parallelism=plan,
        layer_index=int(os.environ.get('GPT_OSS_LAYER_INDEX','1')),store_prefix=OUTPUT_STEM)
    contract=layer.export_contract(Path.cwd())
    Path(OUTPUT_STEM+'_manifest.json').write_text(json.dumps(dict(config=c.__dict__,
        context=context,parallelism=contract['parallelism'],streams=layer.manifest,
        phases=PHASE_NAMES,scope='one decode layer; synthetic weights'),indent=2)+'\n')
    from rewrite.broadcast import infer_broadcast
    return infer_broadcast(layer.graph)


def finalize_compile(pb_path):
    """Bind the IO contract to the serialized graph, not process-local env vars."""
    import hashlib
    path=pb_path.parent/'parallel-kernel-contract.json'
    contract=json.loads(path.read_text())
    contract['source_pb_sha256']=hashlib.sha256(pb_path.read_bytes()).hexdigest()
    ids=pb_path.parent/'required-fifo-readers.json'
    contract['required_readers_sha256']=hashlib.sha256(ids.read_bytes()).hexdigest()
    path.write_text(json.dumps(contract,indent=2)+'\n')
