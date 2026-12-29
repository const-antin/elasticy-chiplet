package PMUPatternCore;

// ============================================================================
// PMUPatternCore: pure combinational helpers shared by mkWriteAG, mkReadAG and
// mkVPDescriptorCore. No state, no rules. Every function here is a faithful
// extraction of logic that currently lives inline in BSV_PMU.bsv; the source
// line of the original is cited so behavioral parity can be audited.
//
// All names carry a "pc" prefix so this package can be imported next to
// BSV_PMU (which defines satSubTileSt / drainTileSt at package scope).
// ============================================================================

import Parameters::*;
import PMUTypes::*;
import PMUModularIfcs::*;

// ----------------------------------------------------------------------------
// 1. Accumulator thresholds (BSV_PMU.bsv: npDrain / npSub, dfsim accum_ingest)
// ----------------------------------------------------------------------------
function StopToken pcNpDrain(StopToken ar) = (ar >= 2) ? (ar - 1) : 1;
function StopToken pcNpSub(StopToken ar)   = (ar >= 3) ? (ar - 2) : 0;

// ----------------------------------------------------------------------------
// 2. Logical tile-stop helpers (BSV_PMU.bsv: satSubTileSt / drainTileSt)
// ----------------------------------------------------------------------------
function TileSt pcSatSubTileSt(TileSt a, TileSt b) = (a > b) ? a - b : 0;

function TileSt pcDrainTileSt(Bool promotes, Bool dealloc, StopToken rank,
                              StopToken token_st, TileSt t_st_in);
    TileSt rank_t = unpack(pack(rank));
    TileSt tok_t  = unpack(pack(token_st));
    TileSt thr    = pcSatSubTileSt(rank_t, 2);
    TileSt result = t_st_in;
    if (promotes && dealloc && t_st_in >= thr)
        result = pcSatSubTileSt(rank_t + tok_t, 2);
    else if (promotes && t_st_in >= thr)
        result = thr;
    return result;
endfunction

// ----------------------------------------------------------------------------
// 3. Ingest stop-token control (BSV_PMU.bsv: storeControl)
// ----------------------------------------------------------------------------
typedef struct {
    Bool      is_accum_fill;
    Bool      singleton_accum_term;
    StopToken store_st;
    StopEval  stop;
    Bool      emit_now;
} PcStoreControl deriving (Bits, Eq, FShow);

function PcStoreControl pcStoreControl(StopToken st,
        Maybe#(StopToken) accum_rank, Bool accum_filled,
        Bool parallel_active, Bool parallel_linear_to_blocked,
        StopToken rank, Bool release_on_et, Bool release_closed,
        Bool passthrough, Bool shuffle);
    Bool accum_active = isValid(accum_rank);
    StopToken ar = fromMaybe(0, accum_rank);
    Bool fill = accum_active && !accum_filled && !parallel_active
                && st < pcNpDrain(ar);
    Bool singleton = accum_active && !accum_filled
                     && st >= (parallel_active ? ar : pcNpDrain(ar));
    StopToken store_st = singleton ? st - 1 : st;
    StopToken eff_rank = parallel_active
        ? (parallel_linear_to_blocked ? 1 : 2)
        : (accum_active ? pcNpSub(ar) : rank);
    StopEval se = processStopToken(store_st, eff_rank);
    if (release_on_et)
        se = StopEval { new_st: store_st, emit: se.emit && !release_closed };
    return PcStoreControl {
        is_accum_fill: fill, singleton_accum_term: singleton,
        store_st: store_st, stop: se,
        emit_now: se.emit && !passthrough && !shuffle
    };
endfunction

// Segment / chunk terminal predicate used by the store path when it commits a
// frame into the descriptor core. Shuffle closes every bucket segment at
// st >= rank - 1 (fix for the untouched-bucket NEXT_PENDING hang, #11/#13).
function Bool pcIsChunkTerm(Bool shuffle, StopToken st_val, StopToken rank, Bool emit_now);
    return shuffle ? (st_val >= rank - 1) : emit_now;
endfunction

// ----------------------------------------------------------------------------
// 4. Egress stop-token reconstruction for non-parallel reads
//    (BSV_PMU.bsv: phase8_issue_load_rsp, phase9_offchip_local,
//     phase5_noc_receive_load -- all three share this exact rule)
// ----------------------------------------------------------------------------
function StopToken pcEgressSt(Bool is_chain_end, Bool release_on_et, Bool passthrough,
                              Bool np_accum, StopToken rank, StopToken load_st,
                              StopToken stored_st);
    StopToken st = stored_st;
    if (is_chain_end && !release_on_et && !passthrough)
        st = np_accum ? load_st : (rank + load_st);
    return st;
endfunction

// ----------------------------------------------------------------------------
// 5. Parallel (L2B / B2L) output stop-token stamping
//    (BSV_PMU.bsv: stampParallelTile, minus the register reads)
// ----------------------------------------------------------------------------
typedef struct {
    Bool      linear_to_blocked;
    UInt#(16) cols_per_chunk;
    UInt#(16) rows_per_mgroup;
    UInt#(16) n;
    UInt#(16) m;
    StopToken matrix_head_st;
    Bool      repeat_promotes;
    StopToken repeat_rank;
    Bool      is_last_repeat;
    EndToken  matrix_et;
} PcParStampCfg deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(16) tile_in_chunk;
    UInt#(16) row_in_mgroup;
    UInt#(16) chunk_col;
    UInt#(16) mg_in_block;   // already reduced modulo m by pcMgInBlockNext
} PcParPos deriving (Bits, Eq, FShow);

function Tuple2#(StopToken, EndToken) pcParallelStamp(PcParStampCfg c, PcParPos p);
    UInt#(16) max_heads = c.linear_to_blocked ? c.rows_per_mgroup : c.n;
    UInt#(16) n_chunks  = c.linear_to_blocked ? c.n : c.rows_per_mgroup;
    Bool last_tile = (p.tile_in_chunk + 1 == c.cols_per_chunk);
    Bool last_head = (p.row_in_mgroup + 1 == max_heads);
    Bool last_cc   = (p.chunk_col + 1 == n_chunks);
    Bool last_mg   = (p.mg_in_block + 1 == c.m);
    StopToken eff_rank = c.linear_to_blocked ? 1 : 2;
    StopToken outer_boost = (c.matrix_head_st >= eff_rank) ? (c.matrix_head_st - eff_rank) : 0;
    StopToken st = 0;
    if (c.linear_to_blocked) begin
        if (last_tile && last_head && last_cc && last_mg) st = 4 + outer_boost;
        else if (last_tile && last_head && last_cc)       st = 3;
        else if (last_tile && last_head)                  st = 2;
        else if (last_tile)                               st = 1;
    end else begin
        if (last_tile && last_head && last_cc && last_mg) st = 2 + outer_boost;
        else if (last_tile && last_head)                  st = 1;
    end
    if (c.repeat_promotes && st >= c.repeat_rank)
        st = c.is_last_repeat ? st + 1 : c.repeat_rank;
    Bool terminator = last_tile && last_head && last_cc && last_mg;
    EndToken et = (terminator && c.is_last_repeat) ? c.matrix_et : 0;
    return tuple2(st, et);
endfunction

// Wrap-around m-group-in-block counter. Replaces the dynamic
// "mgroup_idx % rg_parallel_m" divider (BSV_PMU.bsv stampParallelTile).
function UInt#(16) pcMgInBlockNext(UInt#(16) cur, UInt#(16) m);
    return (m == 0 || cur + 1 >= m) ? 0 : cur + 1;
endfunction

// ----------------------------------------------------------------------------
// 6. Balanced priority encoders (lowest set bit). Log-depth trees instead of
//    the linear "for i: if (mask[i]==1) n = i" scans.
// ----------------------------------------------------------------------------
function Maybe#(UInt#(4)) pcFirstBit16(Bit#(16) m);
    Maybe#(UInt#(4)) r = tagged Invalid;
    if (m != 0) begin
        Bit#(4) idx = 0;
        Bit#(16) v = m;
        if (v[7:0] == 0)  begin idx[3] = 1; v = v >> 8; end
        if (v[3:0] == 0)  begin idx[2] = 1; v = v >> 4; end
        if (v[1:0] == 0)  begin idx[1] = 1; v = v >> 2; end
        if (v[0] == 0)    begin idx[0] = 1; end
        r = tagged Valid unpack(idx);
    end
    return r;
endfunction

(* noinline *)
function Maybe#(UInt#(7)) pcFirstBit128(Bit#(128) m);
    Maybe#(UInt#(7)) r = tagged Invalid;
    if (m != 0) begin
        Bit#(7) idx = 0;
        Bit#(128) v = m;
        if (v[63:0] == 0) begin idx[6] = 1; v = v >> 64; end
        if (v[31:0] == 0) begin idx[5] = 1; v = v >> 32; end
        if (v[15:0] == 0) begin idx[4] = 1; v = v >> 16; end
        if (v[7:0] == 0)  begin idx[3] = 1; v = v >> 8;  end
        if (v[3:0] == 0)  begin idx[2] = 1; v = v >> 4;  end
        if (v[1:0] == 0)  begin idx[1] = 1; v = v >> 2;  end
        if (v[0] == 0)    begin idx[0] = 1; end
        r = tagged Valid unpack(idx);
    end
    return r;
endfunction

// ----------------------------------------------------------------------------
// 7. Client-local frame-link resolver (shared by mkVPDescriptorCore and tests)
//
// Frames of a page are committed contiguously 0..commit_idx. A page is linked
// to at most one successor, at link_idx (the frame that was the tail when the
// successor page received its first store). Precedence:
//   (1) has_link && idx == link_idx   -> NEXT_SET(next_vpage)
//   (2) idx < commit_idx               -> NEXT_FRAME
//   (3) terminal_none                  -> NEXT_NONE
//   (4) otherwise                      -> NEXT_PENDING (live tail)
// payload_ready is False when the frame has not been committed yet.
// ----------------------------------------------------------------------------
function Tuple3#(Bool, NextKind, Maybe#(VirtualPageId)) pcResolveFrameLink(
        Bool term_valid, PageTermEntry term,
        Bool link_valid, PageLinkEntry lnk, FrameOffset idx);
    Bool payload_ready = term_valid && (idx <= term.commit_idx);
    NextKind nk = NEXT_PENDING;
    Maybe#(VirtualPageId) nxt = tagged Invalid;
    if (payload_ready) begin
        if (link_valid && idx == lnk.link_idx) begin
            nk = NEXT_SET;
            nxt = tagged Valid lnk.next_vpage;
        end else if (idx < term.commit_idx)
            nk = NEXT_FRAME;
        else if (term.terminal_none)
            nk = NEXT_NONE;
    end
    return tuple3(payload_ready, nk, nxt);
endfunction

endpackage
