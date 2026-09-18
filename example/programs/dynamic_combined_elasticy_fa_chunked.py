"""
Chunked flash-decode workload: online-softmax attention, small Qwen1_5b.

This is the program `dynamic_combined_elasticy_fa` was until that name became
the Qwen inner-layer validation entry point, which rejects
ELASTICY_FLASH_DECODE_CHUNKS != 1. The chunked flash-decode measurements and
the DAM fabric work both target this shape, so it keeps its own name rather
than living as a flag on a program that now forbids it.

Dynamic combined elasticy layer with FlashAttention's online-softmax attention.

Identical to `dynamic_combined_elasticy` except that attention's tail is the
FlashAttention cascade (running row max, rescale, running denominator, running
output accumulator via `Scan`, finished with `TakeLast`) instead of the
single-shot `sum(exp)` softmax. Kept as a separate program rather than a flag on
the other one so both build into their own `example/out/<stem>/` tree and can be
diffed against each other.

Two things to expect when reading the results:

- The accumulators move out of a PMU and into fabric-round-trip `Scan` loops. A
  `Scan` carries state through Select -> fold -> Select, so it runs at ~1/L for
  L = that round trip unless the carried state tile spans several hardware tiles
  and the downtiler can hand it that many independent contexts to interleave. At
  SmallerQwen1_5b's shapes the output accumulator is
  [query_per_kvhead, head_dim] = [1, 16], i.e. exactly one 16x16 tile, so every
  Scan gets a single context and the loop is serial. head_dim=128 folds to 8
  contexts and fills the pipeline. So this config is the correctness milestone,
  not the throughput one.
- Bluesim cannot check the numbers: its ALU is a stub, AR_Linear synthesizes
  payloads, and CompileLayer step 2 blanks every file_path_id. A green run here
  means "drains without deadlock, end tokens correct". The cascade's arithmetic
  is covered instead by hwsim's S=1/S=2/S=8 numeric oracles.

Every example program must expose:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str  (optional, defaults to module name)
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
    """Build the layer with the online-softmax attention tail.

    Args:
        seed: Random seed (currently unused; the original function uses seed=5)

    Returns:
        A MultiDiGraph whose attention contains 3 Scan nodes and 2 TakeLast
        nodes in place of the single-shot Exp/Accum/RowWiseSum/Div chain.
    """
    graph, _ = dynamic_elasticy_orig.run_dynamic_layer(
        model_name="qwen1_5b",
        scale_seq=1,
        is_small=True,  # Use smaller model for faster iteration
        online_softmax=True,
    )
    return graph
