"""
Dynamic combined elasticy layer with two-way parallel QKV projections.

This wraps the tensor-parallel end-to-end layer implementation so it can run
through ``scripts/run_flow.py`` and write its artifacts under
``example/out/dynamic_combined_elasticy_tp``.

Every example program must expose:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str  (optional, defaults to module name)
"""

import importlib.util
import sys
from pathlib import Path

from networkx import MultiDiGraph


REPO_ROOT = Path(__file__).resolve().parent.parent.parent
step_tl_src = REPO_ROOT / "step_tl" / "src"
for path in (
    step_tl_src,
    step_tl_src / "step_py",
    step_tl_src / "sim",
    step_tl_src / "proto",
):
    if str(path) not in sys.path:
        sys.path.insert(0, str(path))

spec = importlib.util.spec_from_file_location(
    "dynamic_combined_elasticy_tp_orig",
    REPO_ROOT / "step_tl" / "end_to_end" / "dynamic_combined_elasticy_tp.py",
)
dynamic_elasticy_tp_orig = importlib.util.module_from_spec(spec)
sys.modules["dynamic_combined_elasticy_tp_orig"] = dynamic_elasticy_tp_orig
spec.loader.exec_module(dynamic_elasticy_tp_orig)

OUTPUT_STEM = "dynamic_combined_elasticy_tp"
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    """Build the small Qwen layer with two parallel batch shards."""
    graph, _ = dynamic_elasticy_tp_orig.run_dynamic_layer(
        model_name="qwen1_5b",
        scale_seq=1,
        is_small=True,
    )
    return graph
