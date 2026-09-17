"""
Real end-to-end proof that the FULL 3-Scan FlashAttention line-9 cascade
(running max, running softmax denominator, running output accumulator)
can be built with genuine `step_py.ops` primitives -- not just a
hand-built Rust IR graph -- and lowered all the way to real BSV codegen.

Mirrors hwsim's hand-built IR-level
`flash_attention_line9_full_cascade_with_output_accumulator` test
(`hwsim/src/test/prepack_df_sim_graph_examples.rs`) exactly:

  Scan A (m):  m_next = max(m_prior, s)                    -- running max
  rescale_old = exp(m_prior - m_next)                       -- glue
  exp_term    = exp(s - m_next)                             -- glue
  pv          = exp_term @ v                                -- glue (real tile matmul, P_ij @ V_j)
  Scan B (l):  l_next  = l_prior * rescale_old + exp_term    -- running denominator
  Scan C (O):  O_next  = O_prior * rescale_old + pv          -- running output accumulator
  attention_output = TakeLast(O_next) / TakeLast(l_next)     -- final normalization

All three Scans share the same real per-invocation `ctr_max` (one real
tile carrying the trip count -- see `Scan`'s own class doc and
`test_scan_dynamic_ctr_max.py`), fanned out via real `Broadcast` nodes
wherever a producer feeds more than one consumer (matching
`end_to_end/attention/flashattn.py`'s existing convention -- the STeP
graph model needs explicit `Broadcast` nodes for fan-out, unlike the raw
proto/IR level where multiple operators can just reference the same
input_id).

Scope note: `init_fn` at the Python/proto level only supports `Zero`
(no constant-value init yet), so Scan A's running-max fold starts at 0
here rather than -inf. This is a real, but out-of-scope-for-this-effort,
gap in `step_py.functions.init_fn` -- numeric correctness of the real
-inf init (and of this entire recurrence, INCLUDING the -inf init) is
already independently verified at the Rust IR level in
`flash_attention_numeric_test.rs::flash_attention_line9_cascade_computes_correct_numbers`.
This test proves the COMPILER PATH (Python -> proto -> Rust parse ->
downtile -> pack -> place -> real BSV codegen), matching exactly the
scope `test_scan_dynamic_ctr_max.py` already proved for a single Scan.

Run: `python3 tests/test_flash_attention_full_cascade.py` (from the
step_tl repo root, with `src` and `src/proto` on PYTHONPATH).
"""

import os

import torch
from networkx import MultiDiGraph

from step_py.ops import Broadcast, BinaryMap, LinearOffChipLoad, OffChipStore, Scan, TakeLast, UnaryMap
from step_py.functions.map_fn import Add, Div, Exp, Matmul, Max, Mul, Sub
from step_py.functions.init_fn import Zero
from step_py.datatype import Float32, Tile

from sim.hwsim_ser import serialize


def build_graph(tc: int, tile_row: int = 4, tile_col: int = 4,
                weight_transposed: bool = False) -> MultiDiGraph:
    # `weight_transposed` selects which matmul IR node `pv` lowers to. It only
    # matters once the state tile is bigger than a hardware tile: the
    # downtiler can tile `MatmulT` but panics on plain `Matmul`
    # ("Cannot tile a matmul without transposing things"), and at the default
    # 4x4 the matmul folds 1x1 and is never tiled, so False works there.
    # Larger-state variants must pass True -- see
    # `gen_flash_attention_bigtile_cascade.py`.
    graph = MultiDiGraph()
    out_dtype = Tile(shape=(tile_row, tile_col), tile_dtype=Float32())

    def linear_load(out_shape_tiled):
        n = 1
        for d in out_shape_tiled:
            n *= d
        return LinearOffChipLoad(
            underlying=torch.zeros(n * tile_row, tile_col, dtype=torch.float32),
            stride=(1, 1),
            out_shape_tiled=out_shape_tiled,
            tile_row=tile_row,
            tile_col=tile_col,
            par_dispatch=1,
        )

    s = linear_load((tc,))
    v = linear_load((tc,))
    # `ctr`: one real tile per invocation carrying this invocation's real
    # trip count -- shared by all three Scans (real metadata, not a
    # per-step index stream, not derived from `s`/`v`'s own payload).
    ctr = linear_load((1,))

    s_bc = Broadcast(graph, s, num_consumers=2)
    ctr_bc = Broadcast(graph, ctr, num_consumers=2)

    # Scan A: running max, m_next = max(m_prior, s).
    scan_m = Scan(
        graph,
        in1=(s_bc, 0),
        ctr=(ctr_bc, 0),
        output_stream_dtype=out_dtype,
        fn1=Max(),
        init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=32,
    )

    m_next_bc = Broadcast(graph, (scan_m, 0), num_consumers=2)

    # rescale_old = exp(m_prior - m_next). `m_prior` has only ONE real
    # consumer here (this Map), so it doesn't need its own Broadcast --
    # unlike the Rust IR test, which also fans `m_prior` out to a debug
    # `Printer` with no Python-level equivalent.
    rescale_sub = BinaryMap(graph, (scan_m, 1), (m_next_bc, 0), Sub(), write_back_mu=False, compute_bw=32)
    rescale_old = UnaryMap(graph, rescale_sub, Exp(), write_back_mu=False, compute_bw=32)
    rescale_old_bc = Broadcast(graph, rescale_old, num_consumers=2)

    # exp_term = exp(s - m_next).
    expterm_sub = BinaryMap(graph, (s_bc, 1), (m_next_bc, 1), Sub(), write_back_mu=False, compute_bw=32)
    exp_term = UnaryMap(graph, expterm_sub, Exp(), write_back_mu=False, compute_bw=32)
    exp_term_bc = Broadcast(graph, exp_term, num_consumers=2)

    # pv = exp_term @ v -- real tile matmul (P_ij @ V_j), not an elementwise
    # stand-in. A plain BinaryMap with the Matmul map function (no
    # accumulation, no reshaping) is enough: it lowers to the identical
    # Operation::Matmul IR node BinaryMapAccum would, so there was never a
    # need for BinaryMapAccum's reduction machinery here -- this cascade has
    # exactly one K-tile per step, nothing to accumulate across.
    pv = BinaryMap(graph, (exp_term_bc, 1), v, Matmul(weight_transposed=weight_transposed), write_back_mu=False, compute_bw=32)

    # Scan B and Scan C share the identical `ctr` cadence.
    ctr_l_bc = Broadcast(graph, (ctr_bc, 1), num_consumers=2)

    # Scan B: running softmax denominator, l_next = l_prior * rescale_old + exp_term.
    scan_l = Scan(
        graph,
        in1=(rescale_old_bc, 0),
        ctr=(ctr_l_bc, 0),
        output_stream_dtype=out_dtype,
        fn1=Mul(),
        init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=32,
        in2=(exp_term_bc, 0),
        fn2=Add(),
    )

    # Scan C: running output accumulator, O_next = O_prior * rescale_old + pv.
    scan_o = Scan(
        graph,
        in1=(rescale_old_bc, 1),
        ctr=(ctr_l_bc, 1),
        output_stream_dtype=out_dtype,
        fn1=Mul(),
        init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
        inclusive=True,
        write_back_mu=False,
        compute_bw=32,
        in2=pv,
        fn2=Add(),
    )

    # Final normalization: attention_output = O_final / l_final, using
    # only the LAST value each Scan ever produces.
    l_final = TakeLast(graph, (scan_l, 0))
    o_final = TakeLast(graph, (scan_o, 0))
    attention_output = BinaryMap(graph, o_final, l_final, Div(), write_back_mu=False, compute_bw=32)

    OffChipStore(graph, attention_output, par_dispatch=1, store_file_name="attention_output")
    # Scan B/C's "prior" taps have no downstream consumer in this cascade
    # (only "next" ever feeds forward) and are deliberately left unwired --
    # `visit_scan` only requires the IR node's own output_prior field to be
    # populated (always true), not that anything downstream reads it, and
    # the rest of the pipeline (port_assignment, Broadcast/RepeatStatic/
    # Counter codegen, the DAM sim's OrphanOutPrinter) already treats an
    # unconsumed output as simply unconnected -- no hardware resource gets
    # allocated for it. Sinking these to OffChipStore (as an earlier
    # revision did) spent real off-chip write credits on data nobody ever
    # reads back; confirmed removing it is both unnecessary and strictly
    # better (fewer OC_CREDIT wr_grants/wr_stalls, faster completion) on
    # the real elasticy Bluesim fabric.

    return graph


if __name__ == "__main__":
    graph = build_graph(tc=3)
    here = os.path.dirname(os.path.abspath(__file__))
    out_path = os.path.join(here, "..", "..", "hwsim", "examples", "flash_attention_full_cascade_dynamic_ctr_max.pb")
    out_path = os.path.normpath(out_path)
    serialize(graph, out_path, functional=False, hwsim_config=None)
    print("Wrote", out_path)
