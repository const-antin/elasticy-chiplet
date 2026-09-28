"""Opt-in Q head sharding preserves the published layer numerics and source lanes."""
from pathlib import Path
import sys
import tempfile
import numpy as np
import torch
import torch.nn.functional as F

ROOT = Path(__file__).resolve().parents[3]
sys.path[:0] = [str(ROOT / 'investigations/dflash-layer'),
                str(ROOT / 'investigations/mamba-dit-semantics')]
from config import Config
from layer import build, make_inputs
from validate import run
from step_py.ops import LinearOffChipLoad


def test_q_head_groups():
    c = Config(schedule='rolled-staged', dtype='float32', tensor_parallel=4,
               attention_parallel=2, mlp_partition='intermediate', q_head_groups=4)
    p, draft, context = make_inputs(c, 42)
    graph = build(c, p, draft, context)
    # Four independent eight-head Q-weight readers, each preserving all 128
    # head rows and the 2,560 input channels. This is the intended source
    # concurrency, rather than a single reader followed by four K shards.
    q_weights = [node for node in graph if isinstance(node, LinearOffChipLoad)
                 and node.group_id == 3 and tuple(node.underlying.shape) == (128, 8*2560)]
    assert len(q_weights) == 4
    with tempfile.TemporaryDirectory(prefix='dflash-qgroups-') as temp:
        result = run(c, temp)
        # validate.run checks head zero for q0. Check all 32 heads explicitly:
        # a wrong lane merge can leave head zero intact while permuting 1–30.
        normalized = F.rms_norm(draft, (c.hidden_size,), p['input_norm'], eps=c.rms_norm_eps)
        q = F.linear(normalized, p['q']).reshape(1, c.block_length, c.query_heads, c.head_dim)
        q = F.rms_norm(q, (c.head_dim,), p['q_norm'], eps=c.rms_norm_eps)
        positions = torch.arange(c.context_length, c.context_length+c.block_length,
                                 dtype=torch.float64)
        frequency = c.rope_theta ** (-torch.arange(0, c.head_dim, 2,
                                                  dtype=torch.float64)/c.head_dim)
        angle = torch.outer(positions, frequency).repeat(1, 2)
        lo, hi = q.chunk(2, -1)
        expected = (q*angle.cos().float()[None, :, None, :] +
                    torch.cat([-hi, lo], -1)*angle.sin().float()[None, :, None, :])[0]
        actual = np.load(Path(temp) / 'b0.q0.npy').reshape(expected.shape)
        assert np.allclose(actual, expected.numpy(), atol=2e-5, rtol=2e-4)
    assert result['passed']
    assert result['checks']['b0.q0']['passed']
    assert result['checks']['b0.output']['passed']
    for invalid in (0, -1):
        try:
            Config(q_head_groups=invalid)
        except ValueError:
            pass
        else:
            raise AssertionError('q_head_groups must be positive')


if __name__ == '__main__':
    test_q_head_groups()
