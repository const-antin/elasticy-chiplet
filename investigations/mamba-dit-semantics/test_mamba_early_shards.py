"""Numerical ordering regression for partition-before-column-replay."""
import torch
import mamba_layer
from mamba_layer import run


def test_two_early_shards_preserve_all_state_and_output_values(tmp_path, monkeypatch):
    original = mamba_layer.make_inputs
    def varied_skip(*args, **kwargs):
        p, hidden = original(*args, **kwargs)
        p["D"] = torch.linspace(0.3, 1.7, p["D"].numel())
        return p, hidden
    monkeypatch.setattr(mamba_layer, "make_inputs", varied_skip)
    result = run(tmp_path, length=16, seed=42, schedule='scan',
                 hidden_size=32, inner_size=64, state_size=16, dt_rank=16,
                 state_parallel=4, precompute_update=True, defer_gating=True,
                 early_replay_shards=2)
    assert result['passed'], result['checks']
    assert result['checks']['states']['shape'] == [16, 64, 16]
    assert result['checks']['prior_states']['shape'] == [16, 64, 16]
