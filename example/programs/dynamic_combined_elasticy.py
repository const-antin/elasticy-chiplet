"""
Dynamic combined elasticy attention + layer norm + MoE example program.

Every example program must expose:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str  (optional, defaults to module name)

This wraps the end-to-end dynamic attention+MoE layer implementation and builds
a graph suitable for testing with run_flow.py.
"""

from networkx import MultiDiGraph
import sys
from pathlib import Path

# Add step_tl paths so we can import from end_to_end
REPO_ROOT = Path(__file__).resolve().parent.parent.parent
step_tl_src = REPO_ROOT / "step_tl" / "src"
for p in (step_tl_src, step_tl_src / "step_py", step_tl_src / "sim", step_tl_src / "proto"):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

# Now import from the original dynamic_combined_elasticy module
import importlib.util
spec = importlib.util.spec_from_file_location(
    "dynamic_combined_elasticy_orig",
    REPO_ROOT / "step_tl" / "end_to_end" / "dynamic_combined_elasticy.py"
)
dynamic_elasticy_orig = importlib.util.module_from_spec(spec)
sys.modules["dynamic_combined_elasticy_orig"] = dynamic_elasticy_orig
spec.loader.exec_module(dynamic_elasticy_orig)

OUTPUT_STEM = "dynamic_combined_elasticy"
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    """Build the dynamic attention+MoE graph using default parameters.

    This calls run_dynamic_layer with reasonable defaults for quick testing
    and returns just the graph for integration into the run_flow pipeline.

    Args:
        seed: Random seed (currently unused; the original function uses seed=5)

    Returns:
        A MultiDiGraph representing the attention+layer norm+MoE computation.
    """
    graph, _ = dynamic_elasticy_orig.run_dynamic_layer(
        model_name="qwen1_5b",
        scale_seq=1,
        is_small=False,  # Use smaller model for faster iteration
    )
    return graph
