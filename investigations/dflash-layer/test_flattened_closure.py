"""Model-local normalization of independent operands after flattened lanes."""
from dataclasses import replace
from config import Config
from layer import build, make_inputs
from step_py.ops import Flatten, get_stream
from validate import run


def clips(graph):
    return [node for node in graph if isinstance(node, Flatten)
            and node.max_rank == get_stream(node.input).rank + 1]


def test_unparallelized_rolled_graph_needs_no_explicit_clips():
    c=replace(Config.small(),schedule='rolled-staged')
    assert not clips(build(c,*make_inputs(c)))


def test_parallel_q_and_attention_operands_keep_exact_shapes(tmp_path):
    c=replace(Config.small(),schedule='rolled-staged',hidden_size=256,
              head_dim=16,intermediate_size=256,isl=16,context_length=16,
              tensor_parallel=4,attention_parallel=2,mlp_partition='intermediate')
    graph=build(c,*make_inputs(c))
    authored=clips(graph)
    assert len(authored)==18
    for node in authored:
        assert get_stream(node)==get_stream(node.input)
        assert node.min_rank+1==node.max_rank
    assert run(c,tmp_path)['passed']
