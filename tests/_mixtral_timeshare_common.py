"""Re-export MoE fixtures from example/programs (canonical source for run_flow)."""

from __future__ import annotations

from programs._mixtral_timeshare_common import (  # noqa: F401
    SmallerMixtral,
    load_expert_indices,
    make_mixtral_inputs,
)
