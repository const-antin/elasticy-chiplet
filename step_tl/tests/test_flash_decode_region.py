"""L4: the REAL flash-decode attention region, standalone.

Why this test exists
--------------------
The project had a test gap that made the C=2 decode-layer bug undebuggable:

  L3  `test_flash_decode_chunked_cascade.py` -- a HAND-WRITTEN 3-Scan cascade
      plus a hand-written merge epilogue. It DRAINS on the fabric (cycle 2,189 at
      B=2, 3,087 at B=16). But it is not `flashattn.py`'s graph, so it does not
      prove flash decoding works.
  L5  the full decode layer -- 142 configs on 68 fabric groups. It stalls at 20
      of 256 invocations. Every measurement there is contaminated: fabric groups
      host 2-4 configs so flit counts and (st, t_st) histograms cannot be
      attributed to one config, sids are reassigned every PnR run, and the placer
      gives identical configs anywhere from 4 to 20 invocations.

L3 passes and L5 fails, so the defect lives in between -- and nothing covered it.

This test closes that gap: it drives `build_static` (the REAL production
attention builder that flash decoding actually goes through, including
flashattn.py's flash-decode merge epilogue) with synthetic QKV loads and small
tensors, and stores the output. No qkv_gen, no o_proj, no residual add, no RMS
norm, no MoE.

NOTE on the entry point: `build_dynamic_par` has NO chunking support at all --
no `chunk_factor`, no `chunk_ctr` anywhere in dynamic_parallel.py. Flash decoding
goes exclusively through `static_parallel.py::build_static`
(`chunk_factor` + `chunk_ctr`, asserts `online_softmax=True`), which is what
`dynamic_combined_elasticy.py:692` calls. Targeting the wrong builder silently
gives you plain flash ATTENTION with no merge at all.

Expected to place ~20-30 configs on 64 fabric groups, so measurements are
attributable and iteration is ~2 minutes instead of 5-30.

Run (from step_tl/, OUTSIDE any sandbox -- a torch import segfaults inside):
    FD_CHUNKS=2 PYTHONPATH=src:src/proto python tests/test_flash_decode_region.py

Knobs:
    FD_CHUNKS   chunk factor C (1 = unchunked control, >1 = flash decoding)
    FD_BATCH    number of requests
    FD_TOKENS   sequence length in tokens per request (uniform)
Writes ../hwsim/examples/flash_decode_region_c{C}.pb
"""

import dataclasses as _dc
import os
import torch
from networkx import MultiDiGraph

from end_to_end.model_configs import SmallerQwen30B
from end_to_end.attention.static_parallel import build_static
from step_py.ops import LinearOffChipLoad, OffChipStore
from step_py.datatype import Float32, Tile

from rewrite.broadcast import infer_broadcast
from sim.hwsim_ser import serialize, HWSimConfig

C = int(os.environ.get("FD_CHUNKS", "2"))
# See the group-id comment at the build_static call below: these decide whether
# the region can be placed at all.
GID_LOAD = int(os.environ.get("FD_GID_LOAD", "8"))
GID_ATTN = int(os.environ.get("FD_GID_ATTN", "8"))
GID_MERGE = (None if os.environ.get("FD_GID_MERGE", "12") in ("", "none", "None")
             else int(os.environ.get("FD_GID_MERGE", "12")))
BATCH = int(os.environ.get("FD_BATCH", "2"))
TOKENS = int(os.environ.get("FD_TOKENS", "64"))
TILE_N = 16           # tokens per KV tile (tile_seq_len in the layer)
# The downtiler requires every tile dim to be a multiple of the 16-wide hardware
# tile OR exactly 1 (downtiler.rs `validate_tile_size`). The query tile is
# [query_per_kvhead, head_dim], so SmallerQwen30B's defaults (qpk=4, head_dim=16)
# panic with "x dimension 4 is not a multiple of hardware tile size 16".
QPK = int(os.environ.get("FD_QPK", "16"))        # query_per_kvhead -> scan-state rows
HEAD_DIM = int(os.environ.get("FD_HEAD_DIM", "16"))
KV_HEADS = int(os.environ.get("FD_KV_HEADS", "2"))
PAR_FACTOR = 1        # one region: the merge is per-region, so 1 is enough to test it


def _load(out_shape_tiled, tile_row, tile_col):
    """A LinearOffChipLoad emitting `out_shape_tiled` tiles of [tile_row, tile_col]."""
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
        # MUST be an explicit color. Left at the default 0 these loads (and the
        # OffChipStore below) form their own color, and color 0 sits in a CYCLE
        # with the attention and merge colors, so `phase_concat` contracts all of
        # them into one bundle:
        #     [auto-split] Contracted cycles into merged bundles:
        #       bundle 0: colors [0, 7, 8]
        #     bundle 0 ... needs {CU: 17} ... cannot supply
        # Colouring them with the attention region removes the cycle and lets the
        # merge color be split off into its own phase.
        group_id=GID_LOAD,
    )


def build_graph():
    mc = SmallerQwen30B()
    mc = _dc.replace(
        mc,
        head_dim=HEAD_DIM,
        query_per_kvhead=QPK,
        num_kv_heads=KV_HEADS,
        num_heads=QPK * KV_HEADS,
    )
    g = MultiDiGraph()

    n_kv = mc.num_kv_heads
    qpk = mc.query_per_kvhead
    d = mc.head_dim
    n_tiles = TOKENS // TILE_N          # KV tiles per request
    assert TOKENS % TILE_N == 0, "keep the tail trivial"
    assert n_tiles % C == 0, f"tc_total={n_tiles} must be divisible by C={C}"

    print(f"[region] C={C} batch={BATCH} tokens={TOKENS} -> {n_tiles} KV tiles/request "
          f"({n_tiles // C} per chunk), kv_heads={n_kv} qpk={qpk} head_dim={d}")

    # QKV streams, shapes per build_dynamic_par's docstring:
    #   query [1, B, N_KV_HEAD] tile [query_per_kvhead, head_dim]
    #   key   [1, B, N_KV_HEAD] tile [1, head_dim]
    #   value [1, B, N_KV_HEAD] tile [1, head_dim]
    # build_static's signature comments say key/value are torch.Tensor, but that
    # is STALE: internally it does `Flatten(step_graph, load_k, 1, 2)`, so all
    # three must be StepOps streams shaped [1, B, n_kv_head], exactly as
    # dynamic_combined_elasticy.py passes merged_q/merged_k/merged_v.
    # NOTE the shape. LinearOffChipLoad PREPENDS its own outer axis, so
    # out_shape_tiled=(BATCH, n_kv) yields the stream shape (1, BATCH, n_kv) that
    # build_static expects -- its `Flatten(load_q, 1, 2)` then gives (BATCH, n_kv),
    # which is what RepeatRef needs (ref[:-1]). Passing (1, BATCH, n_kv) here
    # produces a 4-D stream (1,1,B,n_kv) and RepeatRef asserts.
    query = _load((BATCH, n_kv), qpk, d)
    key = _load((BATCH, n_kv), 1, d)
    value = _load((BATCH, n_kv), 1, d)

    # The layer builds [batch, maxN, num_kv_heads, head_dim] then .flatten(0,-2),
    # i.e. [batch*maxN*num_kv_heads, head_dim]. Dropping the num_kv_heads factor
    # makes formatted_k_cache the wrong rank and RepeatRef asserts
    # (in_stream_shape == ref_stream_shape[:-1]).
    k_cache = torch.zeros(BATCH, TOKENS, n_kv, d, dtype=torch.float32).flatten(0, -2)
    v_cache = torch.zeros(BATCH, TOKENS, n_kv, d, dtype=torch.float32).flatten(0, -2)

    idx = torch.arange(BATCH, dtype=torch.int64).to(torch.uint64)
    # seq_len is in TILES (seq_len_tiled in the layer), padded to a multiple of C
    # so chunk_ctr = seq_len / C is exact -- build_static asserts this.
    seq_len = torch.full((BATCH,), n_tiles, dtype=torch.int64).to(torch.uint64)
    chunk_ctr = torch.full((BATCH,), n_tiles // C, dtype=torch.int64).to(torch.uint64)
    offset = torch.zeros(BATCH, dtype=torch.int64).to(torch.uint64)

    # Every key flashattn.py / dynamic_parallel.py index; a missing one is a
    # KeyError deep inside graph construction.
    compute_bw = {
        "exp": 32, "softmax_div": 32, "intra_tile_rowsum": 32,
        "tile_wise_rowsum": 32, "multv": 32, "matmul": 32,
    }

    out = build_static(
        step_graph=g,
        model_config=mc,
        query=query,
        key=key,
        value=value,
        k_cache=k_cache,
        v_cache=v_cache,
        idx=idx,
        seq_len=seq_len,
        offset=offset,
        metadata_fifo_depth=8,
        cache_write_back_fifo_depth=8,
        cache_row_offset_tiled=TOKENS // TILE_N,
        tile_N=TILE_N,
        compute_bw=compute_bw,
        mock_bf16=False,
        par_dispatch=1,
        channel_dict={},
        online_softmax=True,          # required for chunk_factor > 1
        chunk_factor=C,
        chunk_ctr=chunk_ctr if C > 1 else None,
        # Group ids matter for PLACEABILITY, not just tidiness. With every
        # group_id left at its default 0 the whole region is ONE color, and a
        # single color cannot be split across phases:
        #     bundle 0 (colors [0]) alone needs {MMU: 2, PMU: 24, IO: 10, CU: 17},
        #     which fabric_capacity {... CU: 16} cannot supply.
        # 17 CU against the fabric's 16 -- one group short, the same arithmetic
        # the full layer hits. The layer only places because `color_11` is a
        # separate phase; L4 has no second color to give back.
        #
        # FD_GID_MERGE mirrors the layer's own split (attn=8, merge=12; see
        # dynamic_combined_elasticy.py:70-83). `None` = co-phased with attention,
        # which is what the layer defaults to.
        #   FD_GID_LOAD=7   put the loads/caches in their own color too
        group_id_load=GID_LOAD, group_id_kcache=GID_LOAD, group_id_vcache=GID_LOAD,
        group_id_attn=GID_ATTN,
        group_id_merge=GID_MERGE,
    )

    OffChipStore(g, out, par_dispatch=1, store_file_name="flash_decode_region_o0",
                 group_id=GID_MERGE if GID_MERGE is not None else GID_ATTN)

    # REQUIRED. `build_flashattn_graph_unpar` deliberately repeats idx/seq_len
    # ONCE and reuses the result for its 2 and 4 consumers -- its own comment says
    # "infer_broadcast will fan it out". Without this pass those streams have
    # multiple consumers and no Broadcast, and the hwsim parser rejects the graph
    # ("EdgeID ... has no producer", via a FilterLastTile sharing a producer).
    # The layer does the same thing at dynamic_combined_elasticy.py:896.
    return infer_broadcast(g)


if __name__ == "__main__":
    graph = build_graph()
    out = os.path.join(os.path.dirname(__file__), "..", "..",
                       "hwsim", "examples", f"flash_decode_region_c{C}.pb")
    # `serialize` writes its .npy / .hex sidecars RELATIVE TO CWD, but
    # `pnr --dfsim` looks for them in the pb's own directory (dfsim.rs passes
    # `pb_parent` as --out-dir). Run from there or dfsim dies with
    #     [emit_dfsim_reader_hex] error id=3: metadata_gen has no safe random
    #     placeholder and requires MetadataGen_3.npy, which is missing
    os.makedirs(os.path.dirname(os.path.abspath(out)), exist_ok=True)
    os.chdir(os.path.dirname(os.path.abspath(out)))
    # MetadataGen writes hex, so a real HWSimConfig is required (None -> AttributeError
    # on metadata_gen_hex_len). Values match the other hwsim generators.
    serialize(
        graph,
        os.path.abspath(out),
        # FD_FUNCTIONAL=1 also writes the .npy tensor sidecars, which step_perf's
        # functional_sim REQUIRES (without them run_graph panics with
        # `Os { code: 2, kind: NotFound }`). Needed for numeric validation.
        functional=(os.environ.get("FD_FUNCTIONAL") == "1"),
        hwsim_config=HWSimConfig(
            hw_tile_size=16,
            hex_file_dim_max=8,
            select_gen_hex_len=128 // 4,
            metadata_gen_hex_len=32 // 4,
        ),
    )
    print(f"Wrote {os.path.abspath(out)}")
