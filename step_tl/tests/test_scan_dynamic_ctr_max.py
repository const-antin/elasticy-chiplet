"""
Real end-to-end proof that `step_py.ops.Scan` -- including its real
per-invocation `ctr_max` trip-count port (see `Select.bsv`/`hwsim-df`'s
`select.rs` module docs for the hardware design) -- works all the way from
a genuine STeP program down to real BSV codegen, not just from a hand-built
Rust IR graph.

Builds a single `Scan` (`fn1=Add`), with:
  - `in1`: a real per-step operand stream (`LinearOffChipLoad`).
  - `ctr`: a real per-invocation trip-count source (`LinearOffChipLoad`,
    one tile) -- real metadata, not a per-step index stream.
  - Both output taps (`stream_idx(0)` = "next", `stream_idx(1)` = "prior")
    consumed by real `OffChipStore` sinks.

Regenerates the committed fixture at
`../hwsim/examples/scan_dynamic_ctr_max.pb`, consumed by hwsim's
`simple_step_perf_parser::test::parses_real_python_scan_program_to_bsv`
(parses -> downtiles -> packs -> places -> generates real PackedConfigs.bsv
and checks it references `Tag_Select`/`SelectConfig`/`ctr_max_input_idx`).

Run: `python3 tests/test_scan_dynamic_ctr_max.py` (from the step_tl repo
root, with `src` and `src/proto` on PYTHONPATH).
"""

import os

import torch
from networkx import MultiDiGraph

from step_py.ops import LinearOffChipLoad, OffChipStore, Scan
from step_py.functions.map_fn import Add
from step_py.functions.init_fn import Zero
from step_py.datatype import Float32, Tile

from sim.hwsim_ser import serialize


def build_graph(tc: int, tile_row: int = 4, tile_col: int = 4) -> MultiDiGraph:
    graph = MultiDiGraph()

    in1 = LinearOffChipLoad(
        underlying=torch.zeros(tc * tile_row, tile_col, dtype=torch.float32),
        stride=(1, 1),
        out_shape_tiled=(tc,),
        tile_row=tile_row,
        tile_col=tile_col,
        par_dispatch=1,
    )

    # `ctr`: one real tile per invocation, carrying this invocation's real
    # trip count -- real per-invocation metadata (e.g. a request's
    # sequence length read from memory), not a per-step index stream, and
    # not derived from `in1`'s own payload.
    ctr = LinearOffChipLoad(
        underlying=torch.zeros(tile_row, tile_col, dtype=torch.float32),
        stride=(1, 1),
        out_shape_tiled=(1,),
        tile_row=tile_row,
        tile_col=tile_col,
        par_dispatch=1,
    )

    scan = Scan(
        graph, in1, ctr,
        output_stream_dtype=Tile(shape=(tile_row, tile_col), tile_dtype=Float32()),
        fn1=Add(),
        init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=32,
    )

    # Both taps -- matches `visit_scan`'s requirement that `output_prior`
    # is always populated, not just `output`.
    OffChipStore(graph, (scan, 0), par_dispatch=1, store_file_name="scan_next")
    OffChipStore(graph, (scan, 1), par_dispatch=1, store_file_name="scan_prior")

    return graph


if __name__ == "__main__":
    graph = build_graph(tc=4)
    here = os.path.dirname(os.path.abspath(__file__))
    out_path = os.path.join(here, "..", "..", "hwsim", "examples", "scan_dynamic_ctr_max.pb")
    out_path = os.path.normpath(out_path)
    serialize(graph, out_path, functional=False, hwsim_config=None)
    print("Wrote", out_path)
