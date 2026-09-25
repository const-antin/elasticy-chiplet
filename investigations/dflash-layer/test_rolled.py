from dataclasses import replace
import pytest
from config import Config
from layer import build, make_inputs
from validate import run


@pytest.mark.parametrize('context,block', [(0, 1), (5, 3), (9, 16)])
def test_rolled_heads_numerical(tmp_path, context, block):
    c = replace(Config.small(), schedule='rolled', isl=context,
                context_length=context, block_length=block)
    result = run(c, tmp_path)
    assert result['passed']
    assert len(result['phase_boundaries']['phases']) == 5


def test_rolled_head_count_does_not_replicate_graph():
    c = replace(Config.small(), schedule='rolled')
    larger = replace(c, query_heads=32, kv_heads=8)
    assert len(build(c, *make_inputs(c))) == len(build(larger, *make_inputs(larger)))


@pytest.mark.parametrize('kv_heads', [1, 4])
def test_rolled_batch_and_gqa_edges(tmp_path, kv_heads):
    c = replace(Config.small(), schedule='rolled', batch_size=2,
                block_length=3, kv_heads=kv_heads)
    assert run(c, tmp_path)['passed']
