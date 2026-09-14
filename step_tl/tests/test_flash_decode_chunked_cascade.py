"""
Minimal CHUNKED (flash-decoding) variant of the 3-Scan FlashAttention
cascade, for isolating the merge-phase activation deadlock seen in the
full decode layer (see FLASH_DECODE_DEBUG_STATUS.md).

Structure mirrors `test_flash_attention_full_cascade.py` exactly, plus the
flash-decoding pieces from `end_to_end/attention/flashattn.py`:

  - all three Scans carry `chunk_factor=2` (C=2 independent online-softmax
    recurrences, interleaved as 2 Select contexts);
  - the `ctr` metadata carries the PER-CHUNK trip count (tc_total / C);
  - `TakeLast(keep_last=2)` taps the C per-chunk finals of m / l / O;
  - the merge epilogue (m_glob = max_c m_c; w_c = exp(m_c - m_glob);
    out = (sum_c w_c*O_c) / (sum_c w_c*l_c)) lives in its own
    `group_id=1`, so PnR gives it its own phase -- the exact configuration
    whose activation deadlocked the full layer at ~cycle 6,600.

The four merge zips carry `st_from_input=0` exactly like the layer does
(trust the TakeLast-derived finals side; see BinaryMap's proto field doc).

Numerics are irrelevant here (all loads are zeros; the ctr hex is provided
at Bluesim replay time from `elasticy/{id}.hex`); this fixture checks that
the chunked cascade + separate merge phase DRAINS on the real fabric.

Run: `python3 tests/test_flash_decode_chunked_cascade.py` (from the
step_tl repo root, with `src` and `src/proto` on PYTHONPATH). Writes
`../hwsim/examples/flash_decode_chunked_cascade_c2.pb`, consumed by
hwsim's `flash_decode_chunked_cascade_compiles_to_bsv`.
"""

import os

import torch
from networkx import MultiDiGraph

from step_py.ops import (
    Accum,
    BinaryMap,
    Bufferize,
    Flatten,
    Streamify,
    Broadcast,
    LinearOffChipLoad,
    OffChipStore,
    RepeatStatic,
    Scan,
    TakeLast,
    UnaryMap,
)
from step_py.functions.map_fn import Add, Div, Exp, Matmul, Max, Mul, Sub
from step_py.functions import accum_fn
from step_py.functions.init_fn import Empty, Zero
from step_py.datatype import Float32, Tile

from sim.hwsim_ser import serialize

CHUNKS = int(os.environ.get("FD_CHUNKS", "2"))
GROUP_MAIN = 0
# FD_MERGE_GROUP=0 puts the merge in the attention group (one phase, no
# phase boundary); =1 gives it its own phase, like the layer does.
GROUP_MERGE = int(os.environ.get("FD_MERGE_GROUP", "1"))
# FD_BUFFER_FASTPATH=1 applies the [T1] reconvergence fix to the merge: hold
# one invocation's C finals on the unbuffered fast path while the reducing
# path (Accum -> RepeatStatic) consumes all C of them. Same
# Bufferize(rank=1) + Streamify + Flatten idiom as qkv_gen.rms_norm.
BUFFER_FASTPATH = bool(int(os.environ.get("FD_BUFFER_FASTPATH", "0")))
# rank=1 holds one invocation's C finals; rank=2 holds the whole [B, C]
# finals stream. Which depth (if any) drains says whether this is a
# buffering-capacity defect or something else entirely.
BUFFER_RANK = int(os.environ.get("FD_BUFFER_RANK", "1"))
# FD_SCANS=1 cuts the graph down to ONE chunked Scan + its TakeLast finals
# tap + a store. There is then exactly one Select in the fabric, so the
# (sid-less) SELECT_TRACE lines in the Bluesim log are unambiguous.
SCANS = int(os.environ.get("FD_SCANS", "3"))


def _buffer_fastpath(graph, src_tap, group_id):
    """[T1] Hold the innermost stream axis of `src_tap` (one invocation's C
    per-chunk finals) so a reconvergent zip against a reduce-and-re-expand
    path cannot deadlock. rank=1 buffers exactly that axis."""
    buf = Bufferize(graph=graph, input=src_tap, rank=BUFFER_RANK,
                    group_id=group_id, passthrough=True)
    stm = Streamify(graph=graph, input=buf, repeat_factor=[1],
                    rank=BUFFER_RANK, group_id=group_id)
    # Streamify appends `repeat_factor + buffer_shape`, so the stream comes
    # back one axis too deep; flatten the two innermost axes to restore shape.
    return Flatten(graph=graph, input=stm, min_rank=0, max_rank=1,
                   group_id=group_id)


def build_graph(tc_total: int, batch: int = 1, tile_row: int = 4,
                tile_col: int = 4) -> MultiDiGraph:
    assert tc_total % CHUNKS == 0, "keep the fixture's tail trivial"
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

    # `batch` is the OUTER (invocation) axis: the Scan loop restarts once
    # per point of every axis outside the innermost scanned one, so B
    # invocations x C chunk contexts = B*C loop entries, and the finals
    # taps emit B*C tiles per stream across the attention->merge phase
    # boundary. B=1 drains; the full layer crosses 512 per stream.
    outer = (batch,) if batch > 1 else ()
    s = linear_load(outer + (tc_total,))
    v = linear_load(outer + (tc_total,))
    # Per-chunk trip count, already divided by CHUNKS (the layer computes
    # this host-side as `chunk_ctr_tiled`). Its Bluesim hex must carry the
    # raw integer tc_total/CHUNKS -- Select truncates the tile's low bits.
    ctr = linear_load(outer + (1,))

    s_bc = Broadcast(graph, s, num_consumers=2)
    ctr_bc = Broadcast(graph, ctr, num_consumers=2)

    # Scan A: running max, m_next = max(m_prior, s), C=2 chunk contexts.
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
        chunk_factor=CHUNKS,
    )

    if SCANS == 1:
        m_final_only = TakeLast(graph, (scan_m, 0), keep_last=CHUNKS)
        OffChipStore(graph, m_final_only, par_dispatch=1,
                     store_file_name="flash_decode_single_scan_finals")
        return graph

    # FD_SCANS=2: one chunked Scan plus the cascade's RECONVERGENCE only --
    # the Scan's prior-state output (port 1) zipped against a broadcast of
    # its own current-state output (port 0). No second/third ring, no
    # matmul, no merge. This is the smallest graph that has both a chunked
    # multi-context Select and a reduce-and-re-expand fan-out with an
    # unbuffered fast path around it.
    if SCANS == 2:
        m_bc2 = Broadcast(graph, (scan_m, 0), num_consumers=2)
        recon_sub = BinaryMap(graph, (scan_m, 1), (m_bc2, 0), Sub(),
                              write_back_mu=False, compute_bw=32)
        recon_exp = UnaryMap(graph, recon_sub, Exp(), write_back_mu=False, compute_bw=32)
        OffChipStore(graph, recon_exp, par_dispatch=1,
                     store_file_name="flash_decode_recon_out")
        m_final_only = TakeLast(graph, (m_bc2, 1), keep_last=CHUNKS)
        OffChipStore(graph, m_final_only, par_dispatch=1,
                     store_file_name="flash_decode_recon_finals")
        return graph

    # Third consumer feeds the m-finals tap for the merge.
    m_next_bc = Broadcast(graph, (scan_m, 0), num_consumers=3)

    rescale_sub = BinaryMap(graph, (scan_m, 1), (m_next_bc, 0), Sub(), write_back_mu=False, compute_bw=32)
    rescale_old = UnaryMap(graph, rescale_sub, Exp(), write_back_mu=False, compute_bw=32)
    rescale_old_bc = Broadcast(graph, rescale_old, num_consumers=2)

    expterm_sub = BinaryMap(graph, (s_bc, 1), (m_next_bc, 1), Sub(), write_back_mu=False, compute_bw=32)
    exp_term = UnaryMap(graph, expterm_sub, Exp(), write_back_mu=False, compute_bw=32)
    exp_term_bc = Broadcast(graph, exp_term, num_consumers=2)

    pv = BinaryMap(graph, (exp_term_bc, 1), v, Matmul(weight_transposed=True), write_back_mu=False, compute_bw=32)

    # FD_SCANS=4: TWO chained chunked rings (scan_m feeding scan_l through the
    # rescale/exp_term subgraph) with the finals taps, but no `pv` matmul,
    # no third ring and no merge. Isolates "a second multi-context ring fed
    # by the first ring's derived streams" from everything downstream.
    if SCANS == 4:
        ctr_l_bc_only = Broadcast(graph, (ctr_bc, 1), num_consumers=1)
        scan_l_only = Scan(
            graph,
            in1=(rescale_old_bc, 0),
            ctr=(ctr_l_bc_only, 0),
            output_stream_dtype=out_dtype,
            fn1=Mul(),
            init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
            inclusive=True,
            write_back_mu=False,
            compute_bw=32,
            in2=(exp_term_bc, 0),
            fn2=Add(),
            chunk_factor=CHUNKS,
        )
        OffChipStore(graph, TakeLast(graph, (scan_l_only, 0), keep_last=CHUNKS),
                     par_dispatch=1, store_file_name="flash_decode_two_ring_l")
        OffChipStore(graph, TakeLast(graph, (m_next_bc, 2), keep_last=CHUNKS),
                     par_dispatch=1, store_file_name="flash_decode_two_ring_m")
        OffChipStore(graph, (rescale_old_bc, 1), par_dispatch=1,
                     store_file_name="flash_decode_two_ring_rescale")
        return graph

    ctr_l_bc = Broadcast(graph, (ctr_bc, 1), num_consumers=2)

    # Scan B: running denominator.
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
        chunk_factor=CHUNKS,
    )

    # Scan C: running output accumulator.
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
        chunk_factor=CHUNKS,
    )

    # ---- per-chunk finals (attention group, exactly like the layer) ----
    l_final = TakeLast(graph, (scan_l, 0), keep_last=CHUNKS)
    o_final = TakeLast(graph, (scan_o, 0), keep_last=CHUNKS)
    m_final = TakeLast(graph, (m_next_bc, 2), keep_last=CHUNKS)

    # FD_SCANS=5: the complete three-ring chunked cascade (including the `pv`
    # matmul) with the three finals taps stored directly -- NO merge epilogue
    # of any kind. Separates "third ring + matmul" from "the merge nodes".
    if SCANS == 5:
        OffChipStore(graph, l_final, par_dispatch=1, store_file_name="flash_decode_nomerge_l")
        OffChipStore(graph, o_final, par_dispatch=1, store_file_name="flash_decode_nomerge_o")
        OffChipStore(graph, m_final, par_dispatch=1, store_file_name="flash_decode_nomerge_m")
        return graph

    # FD_SCANS=6: three rings + ONLY the merge's reduce-and-re-expand pair
    # (Accum(Max, accum_rank=1) over the chunk axis, then RepeatStatic(C)
    # back out) with no zips at all. If this wedges at B>1 while FD_SCANS=5
    # drains, the defect is the per-invocation reduction boundary on the
    # chunked finals stream, not any BinaryMap's stop-token handling.
    if SCANS == 6:
        m_final_bc6 = Broadcast(graph, m_final, num_consumers=1, group_id=GROUP_MERGE)
        m_glob6 = Accum(
            graph, input=(m_final_bc6, 0), output_stream_dtype=out_dtype,
            fn=accum_fn.Max(),
            init_fn=Empty(shape=(tile_row, tile_col), dtype=Float32()),
            accum_rank=1, write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE,
        )
        m_glob_rep6 = RepeatStatic(graph, m_glob6, repeat_factor=CHUNKS, group_id=GROUP_MERGE)
        OffChipStore(graph, m_glob_rep6, par_dispatch=1, store_file_name="flash_decode_reexpand")
        OffChipStore(graph, l_final, par_dispatch=1, store_file_name="flash_decode_reexpand_l")
        OffChipStore(graph, o_final, par_dispatch=1, store_file_name="flash_decode_reexpand_o")
        return graph

    # FD_SCANS=7: three rings + the minimal RECONVERGENT merge -- m_final fans
    # out to (a) Accum(rank=1) -> RepeatStatic(C), the reducing path, and (b)
    # a direct unbuffered fast-path tap, and a single Sub zips the two back
    # together. No Exp, no Muls, no Div, no Accum-Adds. FD_SCANS=6 (the same
    # reduce-and-re-expand with NO zip) drains, so if this wedges the defect
    # is the reconvergence itself: the zip cannot fire until the Accum has
    # eaten all C finals of the invocation, but those same C finals are
    # sitting in the fast path's channel waiting on the zip.
    if SCANS == 7:
        m_final_bc7 = Broadcast(graph, m_final, num_consumers=2, group_id=GROUP_MERGE)
        m_glob7 = Accum(
            graph, input=(m_final_bc7, 0), output_stream_dtype=out_dtype,
            fn=accum_fn.Max(),
            init_fn=Empty(shape=(tile_row, tile_col), dtype=Float32()),
            accum_rank=1, write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE,
        )
        m_glob_rep7 = RepeatStatic(graph, m_glob7, repeat_factor=CHUNKS, group_id=GROUP_MERGE)
        fast7 = ((m_final_bc7, 1) if not BUFFER_FASTPATH
                 else _buffer_fastpath(graph, (m_final_bc7, 1), GROUP_MERGE))
        w_sub7 = BinaryMap(
            graph, fast7, m_glob_rep7, Sub(),
            write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE, st_from_input=0,
        )
        OffChipStore(graph, w_sub7, par_dispatch=1, store_file_name="flash_decode_recon_merge")
        OffChipStore(graph, l_final, par_dispatch=1, store_file_name="flash_decode_recon_merge_l")
        OffChipStore(graph, o_final, par_dispatch=1, store_file_name="flash_decode_recon_merge_o")
        return graph

    # FD_SCANS=8: FD_SCANS=7's deadlocking reconvergent merge, instrumented --
    # each side of the zip is ALSO teed to its own writer. Every writer
    # declares its own expected tile count, so whichever side delivers fewer
    # tiles than declared is the writer left unfinished in DONE_DBG. One run
    # attributes the shortfall instead of inferring it.
    if SCANS == 8:
        m_final_bc8 = Broadcast(graph, m_final, num_consumers=3, group_id=GROUP_MERGE)
        m_glob8 = Accum(
            graph, input=(m_final_bc8, 0), output_stream_dtype=out_dtype,
            fn=accum_fn.Max(),
            init_fn=Empty(shape=(tile_row, tile_col), dtype=Float32()),
            accum_rank=1, write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE,
        )
        m_glob_rep8 = RepeatStatic(graph, m_glob8, repeat_factor=CHUNKS, group_id=GROUP_MERGE)
        rep_bc8 = Broadcast(graph, m_glob_rep8, num_consumers=2, group_id=GROUP_MERGE)
        w_sub8 = BinaryMap(
            graph, (m_final_bc8, 1), (rep_bc8, 0), Sub(),
            write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE, st_from_input=0,
        )
        OffChipStore(graph, w_sub8, par_dispatch=1, store_file_name="fd_i_zip")
        # the REDUCING side, teed
        OffChipStore(graph, (rep_bc8, 1), par_dispatch=1, store_file_name="fd_i_reduced")
        # the FAST-PATH side, teed
        OffChipStore(graph, (m_final_bc8, 2), par_dispatch=1, store_file_name="fd_i_fast")
        return graph

    # ---- flash-decoding merge, own group -> own phase ----
    m_final_bc = Broadcast(graph, m_final, num_consumers=2, group_id=GROUP_MERGE)
    m_glob = Accum(
        graph,
        input=(m_final_bc, 0),
        output_stream_dtype=out_dtype,
        fn=accum_fn.Max(),
        init_fn=Empty(shape=(tile_row, tile_col), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=32,
        group_id=GROUP_MERGE,
    )
    m_glob_rep = RepeatStatic(graph, m_glob, repeat_factor=CHUNKS, group_id=GROUP_MERGE)
    w_sub = BinaryMap(
        graph, (m_final_bc, 1), m_glob_rep, Sub(),
        write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE, st_from_input=0,
    )
    w = UnaryMap(graph, w_sub, Exp(), write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE)
    w_bc = Broadcast(graph, w, num_consumers=2, group_id=GROUP_MERGE)
    lw = BinaryMap(
        graph, l_final, (w_bc, 0), Mul(),
        write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE, st_from_input=0,
    )
    l_glob = Accum(
        graph,
        input=lw,
        output_stream_dtype=out_dtype,
        fn=accum_fn.Add(),
        init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=32,
        group_id=GROUP_MERGE,
    )
    ow = BinaryMap(
        graph, o_final, (w_bc, 1), Mul(),
        write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE, st_from_input=0,
    )
    o_glob = Accum(
        graph,
        input=ow,
        output_stream_dtype=out_dtype,
        fn=accum_fn.Add(),
        init_fn=Zero(shape=(tile_row, tile_col), dtype=Float32()),
        accum_rank=1,
        write_back_mu=False,
        compute_bw=32,
        group_id=GROUP_MERGE,
    )
    attention_output = BinaryMap(
        graph, o_glob, l_glob, Div(),
        write_back_mu=False, compute_bw=32, group_id=GROUP_MERGE, st_from_input=0,
    )

    OffChipStore(graph, attention_output, par_dispatch=1, store_file_name="flash_decode_merge_output")

    return graph


if __name__ == "__main__":
    import sys
    batch = int(sys.argv[1]) if len(sys.argv) > 1 else 1
    tc_total = int(sys.argv[2]) if len(sys.argv) > 2 else 6
    print(f"building fixture: batch={batch} tc_total={tc_total} chunks={CHUNKS} "
          f"-> {batch * CHUNKS} loop entries, {batch * CHUNKS} finals tiles/stream")
    graph = build_graph(tc_total=tc_total, batch=batch)
    here = os.path.dirname(os.path.abspath(__file__))
    out_path = os.path.join(here, "..", "..", "hwsim", "examples", "flash_decode_chunked_cascade_c2.pb")
    out_path = os.path.normpath(out_path)
    serialize(graph, out_path, functional=False, hwsim_config=None)
    print("Wrote", out_path)
