"""Opt-in KV head sharding preserves all K/V heads and output numerics."""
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


def test_kv_head_groups():
    c = Config(schedule='rolled-staged', dtype='float32', tensor_parallel=4,
               attention_parallel=2, mlp_partition='intermediate',
               q_head_groups=4, kv_head_groups=4)
    p, draft, context = make_inputs(c, 42)
    graph = build(c, p, draft, context)
    kv_weights = [node for node in graph if isinstance(node, LinearOffChipLoad)
                  and node.group_id in (2, 3)
                  and tuple(node.underlying.shape) == (128, 8*2560)]
    assert len(kv_weights) == 2  # one K and one V reader, separate phases
    assert {phase: sum(node.group_id == phase for node in kv_weights)
            for phase in (2, 3)} == {2: 1, 3: 1}
    with tempfile.TemporaryDirectory(prefix='dflash-kvgroups-') as temp:
        result = run(c, temp)
        normalized = F.rms_norm(draft, (c.hidden_size,), p['input_norm'], eps=c.rms_norm_eps)
        # K/V projection combines the old context with the normalized new
        # block. All eight head rows matter; one-head checks miss permutations.
        projected_input = torch.cat((context, normalized), dim=1)
        k = F.linear(projected_input, p['k']).reshape(1, -1, c.kv_heads, c.head_dim)
        k = F.rms_norm(k, (c.head_dim,), p['k_norm'], eps=c.rms_norm_eps)
        positions = torch.arange(c.position_offset, c.position_offset+k.shape[1],
                                 dtype=torch.float64)
        frequency = c.rope_theta ** (-torch.arange(0, c.head_dim, 2,
                                                  dtype=torch.float64)/c.head_dim)
        angle = torch.outer(positions, frequency).repeat(1, 2)
        lo, hi = k.chunk(2, -1)
        expected_k = k*angle.cos().float()[None, :, None, :] + \
            torch.cat([-hi, lo], -1)*angle.sin().float()[None, :, None, :]
        expected_v = F.linear(projected_input, p['v']).reshape(1, -1, c.kv_heads, c.head_dim)
        actual_k = np.load(Path(temp) / 'b0.k0.npy').reshape(expected_k.shape)
        actual_v = np.load(Path(temp) / 'b0.v0.npy').reshape(expected_v.shape)
        assert np.allclose(actual_k, expected_k.numpy(), atol=2e-5, rtol=2e-4)
        assert np.allclose(actual_v, expected_v.numpy(), atol=2e-5, rtol=2e-4)
        # Check all Q heads in the combined mapping as well; q0 alone can
        # miss a lane-order permutation.
        q = F.linear(normalized, p['q']).reshape(1, c.block_length,
                                                  c.query_heads, c.head_dim)
        q = F.rms_norm(q, (c.head_dim,), p['q_norm'], eps=c.rms_norm_eps)
        q_angle = angle[c.context_length:c.context_length+c.block_length]
        lo, hi = q.chunk(2, -1)
        expected_q = (q*q_angle.cos().float()[None, :, None, :] +
                      torch.cat([-hi, lo], -1)*q_angle.sin().float()[None, :, None, :])
        actual_q = np.load(Path(temp) / 'b0.q0.npy').reshape(expected_q.shape)
        assert np.allclose(actual_q, expected_q.numpy(), atol=2e-5, rtol=2e-4)
    assert result['passed']
    assert result['checks']['b0.output']['passed']
    for invalid in (0, -1, 3):
        try:
            Config(kv_head_groups=invalid)
        except ValueError:
            pass
        else:
            raise AssertionError('kv_head_groups must be a positive KV-head divisor')


if __name__ == '__main__':
    test_kv_head_groups()
