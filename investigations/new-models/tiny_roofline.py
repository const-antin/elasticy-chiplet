"""Graph-work roofline for the tiny rolled validation programs.

Counts physical 16x16 tile GEMMs (including padding/layout work), source
tensor reads and output writes. Reports with and without diagnostic branches.
Bandwidth is source/sink (external-memory) bandwidth, with unconstrained
on-chip operand reuse and phase handoffs. Not an aggregate-PMU-traffic roof.
Ignores non-GEMM throughput, routing, startup, dependencies and configuration.
This is an optimistic bound, not measured simulator performance.
"""
import json
import math
from pathlib import Path
import sys
import networkx as nx

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT/'investigations/mamba-dit-semantics'))
sys.path.insert(0, str(ROOT/'investigations/dflash-layer'))
import torch
from mamba_layer import build as mamba_build, make_inputs as mamba_inputs
from layer import build as dflash_build, make_inputs as dflash_inputs
from config import Config
from probe import mf
from step_py.ops import LinearOffChipLoad, OffChipStore, get_stream


def roofline(graph, diagnostics=False):
    phases = {gid: dict(name=name, gemm_tiles=0, read_tiles=0, write_tiles=0)
              for gid, name in graph.graph['phases'].items()}
    def tile_count(stream):
        return math.prod(stream.shape)*math.prod((v+15)//16 for v in stream.stream_dtype.shape)
    nodes = set(graph)
    if not diagnostics:
        outputs = [n for n in graph if isinstance(n, OffChipStore)
                   and n.store_file_name.split('.')[-1] == 'output']
        nodes = set(outputs)
        for output in outputs:
            nodes.update(nx.ancestors(graph, output))
    for node in nodes:
        phase = phases[node.group_id]
        if isinstance(getattr(node, 'fn', None), mf.Matmul):
            a, b = get_stream(node.in1), get_stream(node.in2)
            m, k = a.stream_dtype.shape
            n, kb = b.stream_dtype.shape
            assert node.fn.weight_transposed and k == kb
            phase['gemm_tiles'] += math.prod(a.shape)*((m+15)//16)*((n+15)//16)*((k+15)//16)
        elif isinstance(node, LinearOffChipLoad):
            phase['read_tiles'] += tile_count(node.stream)
        elif isinstance(node, OffChipStore):
            phase['write_tiles'] += tile_count(get_stream(node.input))
    for p in phases.values():
        p['ideal_cycles'] = max(p['gemm_tiles']/16, p['read_tiles']/2, p['write_tiles'])
        p['rounded_ideal_cycles'] = math.ceil(p['ideal_cycles'])
    g, r, w = (sum(p[key] for p in phases.values()) for key in ('gemm_tiles', 'read_tiles', 'write_tiles'))
    return dict(phases=phases, gemm_tiles=g, read_tiles=r, write_tiles=w,
                intensity_gemm_per_read_tile=g/r,
                aggregate_ideal_cycles=max(g/16, r/2, w),
                phased_ideal_cycles=sum(p['ideal_cycles'] for p in phases.values()),
                rounded_phased_ideal_cycles=sum(p['rounded_ideal_cycles'] for p in phases.values()),
                aggregate_roof_gemm_per_cycle=g/max(g/16, r/2, w))


if __name__ == '__main__':
    torch.set_num_threads(1)
    m = mamba_build(*mamba_inputs(16, 42, hidden_size=16, inner_size=32,
                                 state_size=16, dt_rank=16), schedule='scan')
    c = Config(schedule='rolled', dtype='float32', hidden_size=32, query_heads=2,
               kv_heads=1, head_dim=16, intermediate_size=64, isl=16, block_length=16)
    d = dflash_build(c, *dflash_inputs(c))
    report = dict(assumptions=__doc__, mamba=roofline(m), dflash=roofline(d),
                  with_diagnostics=dict(mamba=roofline(m, True), dflash=roofline(d, True)))
    path = ROOT/'investigations/new-models/tiny-roofline.json'
    path.write_text(json.dumps(report, indent=2)+'\n')
    print(path.read_text())
