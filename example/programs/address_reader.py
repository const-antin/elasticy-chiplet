"""
AddressReader-only smoke test: LinearOffChipLoad (→ AddressReader) → OffChipStore (→ AddressWriter).

Every example program must expose:
  - build_graph(seed: int = 42) -> MultiDiGraph
  - OUTPUT_STEM: str  (optional, defaults to module name)
"""

from networkx import MultiDiGraph

from rewrite.broadcast import infer_broadcast
from programs._op_test_common import (
    DEFAULT_SEED,
    address_reader,
    address_writer,
    rand_matrix,
    seed_everything,
)

OUTPUT_STEM = "address_reader"


def build_graph(seed: int = DEFAULT_SEED) -> MultiDiGraph:
    seed_everything(seed)
    step_graph: MultiDiGraph = MultiDiGraph()
    load = address_reader(rand_matrix(seed))
    address_writer(step_graph, load)
    return infer_broadcast(step_graph)
