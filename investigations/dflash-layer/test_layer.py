from dataclasses import replace
import pytest
from config import Config


def test_published_shapes_and_growth():
    c = Config(batch_size=2, isl=11, context_length=29)
    assert c.shapes['q'] == (2, 32, 16, 128)
    assert c.shapes['kv'] == (2, 8, 45, 128)
    assert c.shapes['scores'] == (2, 32, 16, 45)
    assert c.hidden_size == 2560 and c.query_width == 4096
    assert c.dtype == 'bfloat16' and c.checkpoint_architecture_matches
    assert c.context_length != c.isl
    assert Config(isl=17).context_length == 17
    assert not replace(c, block_length=8).checkpoint_architecture_matches


@pytest.mark.parametrize('kwargs', [
    {'batch_size': 0}, {'block_length': 0}, {'context_length': -1},
    {'isl': 9, 'context_length': 8}, {'query_heads': 7}, {'kv_heads': 0},
    {'head_dim': 3}, {'hidden_size': 0}, {'intermediate_size': -2},
    {'rope_theta': 0}, {'rms_norm_eps': float('nan')},
    {'position_offset': -1}, {'dtype': 'int8'}, {'batch_size': 1.5},
])
def test_invalid_config(kwargs):
    with pytest.raises(ValueError):
        Config(**kwargs)


def test_unsupported_dtype_is_explicit():
    with pytest.raises(NotImplementedError, match='float32'):
        Config().require_simulator_dtype()
    Config(dtype='float32').require_simulator_dtype()


@pytest.mark.parametrize('batch,context,block,heads,kv,dim', [
    (1, 0, 1, 4, 2, 8), (2, 3, 4, 4, 1, 8),
    (1, 11, 16, 4, 2, 8), (2, 7, 3, 2, 2, 6),
])
def test_numerical(tmp_path, batch, context, block, heads, kv, dim):
    from validate import run
    c = replace(Config.small(), batch_size=batch, isl=min(3, context),
                context_length=context, block_length=block,
                query_heads=heads, kv_heads=kv, head_dim=dim,
                position_offset=13, rope_theta=12345., rms_norm_eps=3e-5)
    result = run(c, tmp_path, seed=123)
    assert result['passed']
    assert result['config']['context_length'] == context
    assert result['checks']['b0.output']['shape'] == [block, c.hidden_size]
