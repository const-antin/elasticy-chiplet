"""
Smaller Mixtral MoE — dynamic tiling + config time-multiplexing.

Legacy pytest name kept for run_flow::

  python3.11 scripts/run_flow.py test_elasticy_timeshare_mixtral -cda
"""

from __future__ import annotations

from networkx import MultiDiGraph

from programs._mixtral_timeshare_common import build_mixtral_timeshare_graph

OUTPUT_STEM = "test_elasticy_timeshare_mixtral"
DEFAULT_SEED = 5


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    return build_mixtral_timeshare_graph(seed=seed, dynamic=True)
