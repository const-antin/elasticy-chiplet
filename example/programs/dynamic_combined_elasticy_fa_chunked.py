"""Small Qwen decode with the shared temporal softmax reduction.

The program name is retained for existing experiment directories.
Physical tile folding and temporal interleaving are separate compiler choices.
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

# Load the end-to-end layer by path, same as the single-shot program does. A
# distinct module name keeps the two programs' module objects separate if both
# are imported in one process.
import importlib.util
spec = importlib.util.spec_from_file_location(
    "dynamic_combined_elasticy_orig_fa_chunked",
    REPO_ROOT / "step_tl" / "end_to_end" / "dynamic_combined_elasticy.py"
)
dynamic_elasticy_orig = importlib.util.module_from_spec(spec)
sys.modules["dynamic_combined_elasticy_orig_fa_chunked"] = dynamic_elasticy_orig
spec.loader.exec_module(dynamic_elasticy_orig)

OUTPUT_STEM = "dynamic_combined_elasticy_fa_chunked"
DEFAULT_SEED = 42


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    graph, _ = dynamic_elasticy_orig.run_dynamic_layer(
        model_name="qwen1_5b",
        scale_seq=1,
        is_small=True,  # Use smaller model for faster iteration
        online_softmax=True,
    )
    return graph
