package CachePMU;

import Vector::*;
import FIFO::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ClientServer::*;
import ConfigReg::*;

import CommitIfc::*;
import Types::*;
import Parameters::*;
`ifdef NODE_LAYOUT
import NodeLayout::*;
`endif
import Configs::*;
import PMUTypes::*;
import BSV_PMU::*;
import CacheTypes::*;
import L1Cache::*;
import CacheImports::*;

// ============================================================================
// Cache-backed PMU
//
// An alternate implementation of BSV_PMU_IFC that stores tiles in a private L1
// cache (backed by the shared L2 subsystem) instead of the PMU's BRAM plus
// virtual-pointer set chain. Selected at build time by -D USE_CACHE_MEMORY at
// the single mkBSV_PMU instantiation site in ReconfigurableMemoryUnit.bsv, so
// everything above that boundary -- storage-limit accounting, self-loop repeat,
// parallel credit refunds, end-token acking -- is shared verbatim between the
// two backends.
//
// BSV_PMU_IFC is exposed as a nested subinterface rather than implemented
// directly so BSV_PMU.bsv itself needs no edit to add the toL2 port.
//
// Addressing
// ----------
// Tiles occupy a monotone tile_idx per PMU. Because the L2 and off-chip memory
// are shared across all 36 PMUs, the VirtualAddr stream field must distinguish
// PMU instances: it carries the flattened PMU index (px * NEIGHBOR_HEIGHT + py, so
// 0..35 for a 4x9 grid), which fits in the 7 OC_VPN_ID_BITS that the off-chip
// VPN reserves for it.
//
// Reconfiguration deliberately does NOT invalidate the L1. The tile counter
// restarts, so a new configuration reuses addresses the previous one wrote.
// That is safe because the bufferize protocol always stores a chunk before any
// ref for it can be read back, so stale lines are overwritten before they can
// be observed; the only cost is capacity held by dead lines.
//
// Neighbor spill
// --------------
// The inter-PMU mesh and NoC ports are tied off: capacity overflow goes to L2
// and then off-chip rather than to a neighbor PMU. The ports remain on the
// interface so the neighbor wiring in ModernHeteroSystem.bsv compiles unchanged
// for either backend.
// ============================================================================

// Per-issued-read metadata, queued alongside each L1 read request. The L1 read
// Server responds in order, so a FIFO here replaces the PMU's saved-cursor
// registers: everything the response needs is computed once at issue time.
// Per-issued-read metadata, queued alongside each L1 read request.
//
// Read-back reconstruction follows BSV_PMU.bsv:2150-2166. The key point is that
// only a chunk's FINAL tile has its stop level recomputed; every interior tile
// emits the level it was stored with. t_st is always derived from the STORED
// t_st, never from the ref's.
// The L1 exposes a single read Server, so accumulation's read-modify-write
// shares it with output reads. Responses come back in order, so tagging each
// issued read is enough to route its response.
typedef enum { Rd_Output, Rd_AccumRmw, Rd_AccumDrain } RdKind deriving (Bits, Eq, FShow);

typedef struct {
    RdKind    kind;
    // Final tile of this chunk (BSV_PMU's nk_val == NEXT_NONE).
    Bool      is_last;
    // Parallel reads derive the output level from the read position and forward
    // the stored t_st unchanged; non-parallel reads take the branch below.
    Bool      is_parallel;
    // Parallel: the computed output level. Non-parallel: the requesting ref's
    // own level (BSV_PMU's load_st), used both to rebuild the terminator and to
    // drive the t_st promotion.
    StopToken st;
    Bool      dealloc;
} RdMeta deriving (Bits, Eq, FShow);

interface CachePMU_IFC;
    interface BSV_PMU_IFC pmu;
    interface Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)) toL2;
endinterface

// A Put that always accepts and drops. Used for the tied-off neighbor mesh
// inputs: wiring them to the same FIFOs as the outputs would instead build a
// loopback that forwards mesh traffic straight back out, and would expose the
// FIFO's notFull as backpressure to a neighbor's Get.
function Put#(t) discardPut();
    return (interface Put;
                method Action put(t x);
                    noAction;
                endmethod
            endinterface);
endfunction

module mkCachePMU#(
        PMUCoord px,
        PMUCoord py,
        Vector#(NUM_DIRS, Bool) neighbors,
        Bit#(4) stage_position)(CachePMU_IFC);

    L1Cache#(L1_LINE_SIZE, L1_NUM_SETS, L1_NUM_WAYS) cache <- mkL1Cache_Synth;

    // ------------------------------------------------------------------
    // Configuration state (mirrors BSV_PMU.reconfigure's register set)
    // ------------------------------------------------------------------
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(StopToken) rg_rank <- mkReg(0);
    Reg#(Maybe#(UInt#(8))) rg_priority <- mkReg(tagged Invalid);
    Reg#(Maybe#(StopToken)) rg_accum_rank <- mkReg(tagged Invalid);
    Reg#(UInt#(16)) rg_internal_repeat_max <- mkReg(0);
    Reg#(UInt#(16)) rg_internal_repeat_ctr <- mkReg(0);
    Reg#(StopToken) rg_repeat_rank <- mkReg(0);
    Reg#(Bool) rg_repeat_promotes <- mkReg(False);
    Reg#(Bool) rg_accum_reduces_t_st <- mkReg(False);
    Reg#(Bool) rg_token_promotes_t_st <- mkReg(False);
    Reg#(Bool) rg_passthrough <- mkReg(False);
    Reg#(Bool) rg_release_on_et <- mkReg(False);

    Reg#(Bool) rg_parallel_active <- mkReg(False);
    Reg#(UInt#(8)) rg_parallel_n <- mkReg(1);
    Reg#(UInt#(8)) rg_parallel_m <- mkReg(1);
    Reg#(UInt#(8)) rg_par_rows_per_mgroup <- mkReg(1);
    Reg#(UInt#(8)) rg_par_cols_per_chunk <- mkReg(1);
    Reg#(Bool) rg_parallel_linear_to_blocked <- mkReg(False);

    PulseWire w_reconfiguring <- mkPulseWire;

    // ------------------------------------------------------------------
    // Store-side state
    // ------------------------------------------------------------------
    Reg#(TileIdx) rg_store_next <- mkReg(0);        // monotone write cursor
    Reg#(TileIdx) rg_chunk_start <- mkReg(0);       // first tile of open chunk
    Reg#(CacheTileCount) rg_chunk_len <- mkReg(0);  // tiles in open chunk

    // Parallel store: one matrix is buffered at a time; the store side is held
    // off until the read side has fully drained it (rg_par_matrix_buffered),
    // which is also what gates the store-side end token.
    Reg#(TileIdx) rg_par_matrix_start <- mkReg(0);
    Reg#(Bool) rg_par_matrix_buffered <- mkConfigReg(False);
    Reg#(StopToken) rg_par_matrix_head_st <- mkReg(0);

    // ------------------------------------------------------------------
    // Read-side state
    // ------------------------------------------------------------------
    // Non-parallel sequential read of one chunk.
    Reg#(Bool) rg_rd_active <- mkConfigReg(False);
    Reg#(TileIdx) rg_rd_base <- mkReg(0);
    Reg#(CacheTileCount) rg_rd_total <- mkReg(0);
    Reg#(CacheTileCount) rg_rd_issued <- mkReg(0);
    Reg#(Bool) rg_rd_dealloc <- mkReg(False);
    Reg#(StopToken) rg_rd_token_st <- mkReg(0);
    Reg#(TileSt) rg_rd_token_t_st <- mkReg(0);

    // Parallel read cursor. The four levels are, outermost first:
    //   m-group -> chunk_col -> head -> tile-within-chunk
    Reg#(Bool) rg_pr_active <- mkConfigReg(False);
    Reg#(UInt#(8)) rg_pr_mgroup <- mkReg(0);
    Reg#(UInt#(8)) rg_pr_chunk_col <- mkReg(0);
    Reg#(UInt#(8)) rg_pr_head <- mkReg(0);
    Reg#(UInt#(8)) rg_pr_tile <- mkReg(0);
    Reg#(Bool) rg_pr_dealloc <- mkReg(False);

    // Repeat-section restart point (see the section-replay logic in par_issue).
    Reg#(UInt#(8)) rg_sect_start_chunk_col <- mkReg(0);
    Reg#(UInt#(8)) rg_sect_start_mgroup <- mkReg(0);

    FIFOF#(RdMeta) rd_meta <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) data_out_q <- mkBypassFIFOF;

    // Pending ref to publish on token_out.
    Reg#(Maybe#(ChannelMessageBits)) rg_pending_token <- mkConfigReg(tagged Invalid);

    // ------------------------------------------------------------------
    // End-of-stream state (mirrors BSV_PMU.bsv:172-237)
    //
    // The stream's end is a standalone Tag_EndToken message, strictly after
    // every real tile -- not a bit riding on the last tile. Each output port
    // carries its own independent marker, and on both ports real traffic always
    // takes priority over the marker.
    // ------------------------------------------------------------------
    Reg#(Bool) rg_pending_end_token_out <- mkConfigReg(False);
    Reg#(Bool) rg_pending_end_token_data_out <- mkConfigReg(False);

    // release_on_et keeps every tile's natural stop levels (the rank plays no
    // part in chunking), so the last stored tile's own values are exactly the
    // terminator's. Tracking them avoids a read-back at flush time, when there
    // is no incoming tile to take them from. See BSV_PMU.bsv:228-237.
    Reg#(StopToken) rg_last_stored_st <- mkConfigReg(0);
    Reg#(TileSt) rg_last_stored_t_st <- mkConfigReg(0);

    // Whether a chunk has been started but not yet closed. Stands in for
    // BSV_PMU's isValid(rg_head): it is what distinguishes a release_on_et
    // stream that still owes a flush from one with nothing buffered.
    Reg#(Bool) rg_chunk_open <- mkConfigReg(False);

    // Passthrough: read cursor trailing the store cursor, and the stream-ended
    // latch. A CReg orders the two rules that touch the latch (set on the
    // arriving end token, cleared once the tail has drained) so they can both
    // act in the same cycle without one shadowing the other's write.
    Reg#(TileIdx) rg_pt_read_next <- mkReg(0);
    // Retire storage only after data_out_q owns the returned payload. Issued
    // reads still name their slots. Port 1 lets a store observe retirement
    // from port 0 in the same cycle without reversing the response schedule.
    Reg#(TileIdx) rg_pt_retired[2] <- mkCReg(2, 0);
    Reg#(Bool) rg_pt_end_stored[2] <- mkCReg(2, False);

    // ------------------------------------------------------------------
    // Non-parallel accumulation (BSV_PMU.bsv:1555-1867)
    //
    // The first group FILLs a contiguous region; later groups read-modify-write
    // onto it; a tile whose level clears the drain threshold DRAINs the region
    // as one chunk. Parallel accum is deliberately not ported -- BSV_PMU scopes
    // its own force-drain to the non-parallel path, treating an incomplete
    // parallel matrix at stream end as already-malformed input it does not try
    // to rescue (BSV_PMU.bsv:1817).
    // ------------------------------------------------------------------
    Reg#(Bool)      rg_accum_filled     <- mkConfigReg(False);
    // Wider than BSV_PMU's UInt#(8) cursor: it walks (set, frame) for the
    // parallel layout, whereas the cache addresses a parallel accumulator matrix
    // as one flat run of tiles, which can exceed 255.
    Reg#(UInt#(16)) rg_accum_pos        <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_accum_len        <- mkConfigReg(0);
    Reg#(TileIdx)   rg_accum_base       <- mkConfigReg(0);
    Reg#(StopToken) rg_accum_saved_st   <- mkConfigReg(0);
    Reg#(TileSt)    rg_accum_saved_t_st <- mkConfigReg(0);
    Reg#(Tile)      rg_accum_incoming   <- mkRegU;
    Reg#(TileIdx)   rg_accum_addr       <- mkConfigReg(0);
    Reg#(Bool)      rg_accum_is_close   <- mkConfigReg(False);
    Reg#(Bool)      rg_accum_pending    <- mkConfigReg(False);
    // Every RMW of a group hits the same location, so a read issued in the exact
    // cycle the previous writeback commits would return the stale value and
    // silently drop one addend. Mirrors BSV_PMU.bsv:1569.
    PulseWire       w_accum_wb <- mkPulseWire;

    // ------------------------------------------------------------------
    // Handshake wires
    // ------------------------------------------------------------------
    Wire#(Maybe#(ChannelMessage)) w_data_in_msg <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessage)) w_token_in_msg <- mkDWire(tagged Invalid);
    PulseWire w_data_in_accept <- mkPulseWire;
    PulseWire w_token_in_accept <- mkPulseWire;
    PulseWire ack_data_out <- mkPulseWire;
    PulseWire ack_token_out <- mkPulseWire;

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    // ------------------------------------------------------------------
    // Derived parallel geometry
    //
    // heads_per_mg and n_chunks swap roles between the two modes; every other
    // formula below is mode-independent, which is why the cache needs none of
    // the PMU's per-row head table.
    // ------------------------------------------------------------------
    function UInt#(8) heads_per_mg() =
        rg_parallel_linear_to_blocked ? rg_par_rows_per_mgroup : rg_parallel_n;
    function UInt#(8) n_chunks() =
        rg_parallel_linear_to_blocked ? rg_parallel_n : rg_par_rows_per_mgroup;

    // Tiles spanned by one m-group.
    function TileIdx mgroupStride() =
        zeroExtend(heads_per_mg()) * zeroExtend(n_chunks())
        * zeroExtend(rg_par_cols_per_chunk);

    // Offset of a cursor position within the matrix. For Linear_To_Blocked the
    // stored layout is row-major and `head` is a row; for Blocked_To_Linear the
    // stored layout is block-major and `head` is a block. Both collapse to the
    // same expression once heads_per_mg and n_chunks are swapped, so a single
    // formula covers both directions.
    function TileIdx parOffset(UInt#(8) mgroup, UInt#(8) chunk_col,
                               UInt#(8) head, UInt#(8) tile);
        TileIdx cpc = zeroExtend(rg_par_cols_per_chunk);
        return zeroExtend(mgroup) * mgroupStride()
             + zeroExtend(head) * zeroExtend(n_chunks()) * cpc
             + zeroExtend(chunk_col) * cpc
             + zeroExtend(tile);
    endfunction

    // Sparse router slots are not memory identities: dense endpoint IDs keep
    // the 84-memory monolithic fabric within the seven-bit VPN stream field.
    function StreamID myStream();
        UInt#(16) dense = 0;
        for (Integer y = 0; y < valueOf(NEIGHBOR_HEIGHT); y = y + 1) begin
            for (Integer x = 0; x < valueOf(NEIGHBOR_WIDTH); x = x + 1) begin
`ifdef NODE_LAYOUT
                Integer e = layout_neighbor_slot_endpoint(y * valueOf(NEIGHBOR_WIDTH) + x);
`else
                // Inverse of ModernHeteroSystem's spill_x/spill_y: 3x2 cells
                // A B P0 / C P1 . , and the bottom row's P2 under P1.
                Integer e = -1;
                Integer mesh_cell = x / 3;
                Integer column = x % 3;
                Bool mmu_row = y % 2 == 0 && y < 2 * valueOf(GRID_N);
                Integer mmus_before = valueOf(NUM_PMUS_X) * valueOf(NUM_PMUS_Y)
                    + 3 * ((y / 2) * valueOf(GRID_N) + mesh_cell);
                if ((mmu_row && column == 2) || (!mmu_row && column == 1))
                    e = y * valueOf(NUM_PMUS_X) + mesh_cell;
                else if (mmu_row) e = mmus_before + column;
                else if (y % 2 == 1 && column == 0) e = mmus_before + 2;
`endif
                if (e >= 0 && px == fromInteger(x) && py == fromInteger(y))
                    dense = fromInteger(e);
            end
        end
        return StreamID { id: dense, compute_type: ComputeType_PMU };
    endfunction

    function VirtualAddr addrOf(TileIdx idx);
        // Canonicalize passthrough addresses before L1/L2 see them. Otherwise
        // the caches distinguish indices which alias in off-chip translation.
        TileIdx address = rg_passthrough
            ? unpack(pack(idx) & fromInteger(valueOf(CACHE_ADDRESSABLE_TILES) - 1))
            : idx;
        return VirtualAddr { stream: myStream(), tile_idx: address };
    endfunction

    function GlobalPortID outId() =
        GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    function ChannelMessageBits mkTileMsg(Tile t, StopToken st, TileSt t_st) =
        pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, t_st),
            id: outId() });

    function ChannelMessageBits mkRefMsg(CacheRefBody body, StopToken st, TileSt t_st) =
        pack(ChannelMessage {
            body: tagged Tag_Data tuple3(
                tagged Tag_Ref tuple2(packCacheRef(body), True), st, t_st),
            id: outId() });

    // Mirrors BSV_PMU's drainTileSt: the read side may promote the logical tile
    // stop level of a chunk terminator.
    // dfsim drain_at / subpiece_at for the non-parallel accumulator. The
    // reduce group closes one level BELOW the configured accum rank, which is
    // what keeps a whole stream from collapsing into a single group
    // (BSV_PMU.bsv:964).
    function StopToken npDrain(StopToken ar) = (ar >= 2) ? (ar - 1) : 1;
    function StopToken npSub(StopToken ar)   = (ar >= 3) ? (ar - 2) : 0;
    // The parallel accumulator reduces at the configured rank itself, since its
    // groups are whole matrices closed by the reduce axis one level above the
    // matrix terminator. The non-parallel one cuts a level lower
    // (BSV_PMU.bsv:1654).
    function StopToken accumDrainLevel(Bool parallel, StopToken ar) =
        parallel ? ar : npDrain(ar);

    function TileSt satSubTileSt(TileSt a, TileSt b) = (a >= b) ? (a - b) : 0;

    function TileSt drainTileSt(Bool promotes, Bool dealloc, StopToken rank,
                                StopToken token_st, TileSt t_st_in);
        TileSt rank_t = unpack(pack(rank));
        TileSt tok_t  = unpack(pack(token_st));
        TileSt thr    = satSubTileSt(rank_t, 2);
        TileSt result = t_st_in;
        if (promotes && dealloc && t_st_in >= thr)
            result = satSubTileSt(rank_t + tok_t, 2);
        else if (promotes && t_st_in >= thr)
            result = thr;
        return result;
    endfunction

    // ------------------------------------------------------------------
    // Parallel output stop-token level
    //
    // Transcribed from BSV_PMU.bsv phase8_issue_load_rsp. These levels are the
    // externally observable contract of a reblocking read, so they are computed
    // from the same predicates rather than re-derived: Linear_To_Blocked
    // terminates a matrix at st=4 and Blocked_To_Linear at st=2, with the outer
    // dimension level re-summed onto the matrix terminator.
    // ------------------------------------------------------------------
    function StopToken parOutputSt(UInt#(8) mgroup, UInt#(8) chunk_col,
                                   UInt#(8) head, UInt#(8) tile);
        Bool last_tile = (tile + 1 == rg_par_cols_per_chunk);
        Bool last_head = (head + 1 == heads_per_mg());
        Bool last_cc   = (chunk_col + 1 == n_chunks());
        UInt#(8) mg_in_block = (rg_parallel_m == 0)
                                   ? mgroup : (mgroup % rg_parallel_m);
        Bool last_mg = (mg_in_block + 1 == rg_parallel_m);

        StopToken eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
        StopToken outer_boost = (rg_par_matrix_head_st >= eff_rank)
                                    ? (rg_par_matrix_head_st - eff_rank) : 0;

        StopToken st = 0;
        if (rg_parallel_linear_to_blocked) begin
            if (last_tile && last_head && last_cc && last_mg)
                st = 4 + outer_boost;
            else if (last_tile && last_head && last_cc)
                st = 3;
            else if (last_tile && last_head)
                st = 2;
            else if (last_tile)
                st = 1;
        end else begin
            if (last_tile && last_head && last_cc && last_mg)
                st = 2 + outer_boost;
            else if (last_tile && last_head)
                st = 1;
        end

        // Repeat-promote: a section terminator is flattened to exactly
        // repeat_rank on every non-final pass, because the outer closure it
        // would otherwise report has not happened yet -- the section is about
        // to repeat. Only the section's final pass shows its natural value + 1.
        Bool is_last_repeat = (rg_internal_repeat_max == 0)
            || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
        StopToken out = st;
        if (rg_repeat_promotes && st >= rg_repeat_rank)
            out = is_last_repeat ? (st + 1) : rg_repeat_rank;
        return out;
    endfunction

    // Stop-token level a completed sub-block terminates on, used to decide
    // whether it closes a repeat section. Mirrors sect_st in BSV_PMU's do_ack.
    function StopToken sectionSt(UInt#(8) mgroup, UInt#(8) chunk_col);
        Bool last_cc = (chunk_col + 1 >= n_chunks());
        Bool last_mg = (mgroup + 1 >= rg_parallel_m);
        StopToken st = rg_parallel_linear_to_blocked
            ? ((last_cc && last_mg) ? 4 : (last_cc ? 3 : 2))
            : ((last_cc && last_mg) ? 2 : 1);
        return st;
    endfunction

    // ==================================================================
    // STORE PATH
    //
    // A chunk closes when a tile arrives with st >= rank; that tile is the last
    // of the chunk and triggers the ref. Release-on-end-token mode (sentinel
    // rank) instead buffers the whole stream and closes on the end token.
    // ==================================================================

    // Passthrough stores through the cache-backed address window. The reader
    // retires a slot once its payload has reached data_out_q; a full unread
    // window backpressures the producer until response retirement.
    // It never closes a chunk (no rank, no refs) and keeps each tile's natural
    // stop levels, which the read side replays verbatim.
    rule store_tile (configured == CONFIGURED
                     && !w_reconfiguring
                     && (!rg_passthrough ||
                         rg_store_next - rg_pt_retired[1] < fromInteger(valueOf(CACHE_ADDRESSABLE_TILES)))
                     && !isValid(rg_pending_token)
                     && !(isValid(rg_accum_rank) && rg_accum_filled)
                     && !(rg_parallel_active && rg_par_matrix_buffered)
                     &&& w_data_in_msg matches tagged Valid .cm
                     &&& cm.body matches tagged Tag_Data {.d, .st, .t_st}
                     &&& d matches tagged Tag_Tile .t);
        Bool accum_active = isValid(rg_accum_rank);
        StopToken ar = fromMaybe(0, rg_accum_rank);
        // The fill pass runs while no group is complete yet and the level stays
        // below the drain threshold (BSV_PMU.bsv:998).
        Bool is_accum_fill = accum_active && !rg_accum_filled
                             && !rg_parallel_active && st < npDrain(ar);
        // Parallel accumulation fills through the normal parallel store path so
        // the matrix lands in its blocked layout, but publishes nothing: the
        // reduce axis sits above the matrix, so the result only becomes readable
        // when a later copy closes it (BSV_PMU.bsv:991-1002).
        Bool par_accum_fill = accum_active && rg_parallel_active
                              && !rg_accum_filled && st < ar;
        Bool par_accum_matrix_term = par_accum_fill && (st + 1 >= ar);
        // A reduce axis with a single sub-piece never "completes" a fill, so its
        // terminator falls through this plain store path. Collapse the reduced
        // level here so a size-1 axis reduces like any other
        // (BSV_PMU.bsv:1029).
        Bool singleton_accum_term = accum_active && !rg_accum_filled
                                    && st >= accumDrainLevel(rg_parallel_active, ar);
        StopToken store_st = (singleton_accum_term && st >= 1) ? (st - 1) : st;

        // Accumulation cuts groups at the sub-piece boundary rather than at the
        // configured bufferize rank (BSV_PMU.bsv:1045).
        StopToken eff_rank = rg_parallel_active
                                 ? (rg_parallel_linear_to_blocked ? 1 : 2)
                                 : (accum_active ? npSub(ar) : rg_rank);
        StopEval ev = processStopToken(store_st, eff_rank);
        Bool closes = (rg_release_on_et || rg_passthrough) ? False : ev.emit;

        // The fill lays the group out contiguously, so the RMW/drain cursor is
        // just an offset from where position 0 landed.
        TileIdx waddr = rg_store_next;
        // Keep monotone cursors until reconfiguration; only their physical
        // addresses wrap. Never silently wrap the ownership counters.
        if (rg_passthrough && waddr == maxBound)
            $fatal(1, "CachePMU: passthrough monotone cursor exhausted before reconfiguration");
        if ((is_accum_fill || par_accum_fill) && rg_accum_pos == 0)
            rg_accum_base <= waddr;

        TileSt store_t_st = (singleton_accum_term && rg_accum_reduces_t_st)
                                ? satSubTileSt(t_st, 1) : t_st;

        cache.write.put(L1WriteReq {
            addr: addrOf(waddr),
            data: CacheTile { t: t, st: closes ? ev.new_st : store_st,
                              t_st: store_t_st } });

        rg_store_next <= rg_store_next + 1;
        w_data_in_accept.send();

        // Kept current for release_on_et's flush, harmless (unused) otherwise.
        rg_last_stored_st <= st;
        rg_last_stored_t_st <= t_st;
        rg_chunk_open <= !closes;

        if (is_accum_fill) begin
            // Fill completing latches the group and rewinds the cursor; no ref is
            // published, since the group is not readable until it drains
            // (BSV_PMU.bsv:1255).
            if (closes) begin
                rg_accum_filled <= True;
                rg_accum_len <= rg_accum_pos + 1;
                rg_accum_pos <= 0;
            end else
                rg_accum_pos <= rg_accum_pos + 1;
        end else if (par_accum_fill) begin
            // Unlike the non-parallel fill this arms on the matrix terminator
            // rather than on a sub-piece boundary, and deliberately falls through
            // without publishing a ref or setting rg_par_matrix_buffered.
            if (par_accum_matrix_term) begin
                rg_accum_filled <= True;
                rg_accum_len <= rg_accum_pos + 1;
                rg_accum_pos <= 0;
            end else
                rg_accum_pos <= rg_accum_pos + 1;
        end else if (closes) begin
            if (rg_parallel_active) begin
                // A parallel bufferize accumulates whole matrices rather than
                // publishing a ref per row: the matrix becomes readable once
                // its final row closes, and the read side self-drives from
                // there, which is what the wrapper's lump credit refund
                // expects.
                StopToken par_eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
                if (ev.new_st >= par_eff_rank) begin
                    rg_par_matrix_buffered <= True;
                    rg_par_matrix_head_st <= ev.new_st;
                    rg_pending_token <= tagged Valid mkRefMsg(
                        CacheRefBody {
                            stream: myStream(),
                            start_tile: rg_par_matrix_start,
                            num_tiles: truncate(
                                rg_store_next + 1 - rg_par_matrix_start),
                            st_rank: ev.new_st },
                        ev.new_st, t_st);
                end
            end else begin
                rg_pending_token <= tagged Valid mkRefMsg(
                    CacheRefBody {
                        stream:     myStream(),
                        start_tile: rg_chunk_start,
                        num_tiles:  rg_chunk_len + 1,
                        st_rank:    ev.new_st },
                    ev.new_st, t_st);
            end

            rg_chunk_start <= rg_store_next + 1;
            rg_chunk_len <= 0;
        end else if (!rg_passthrough) begin
            // Passthrough publishes no CacheRefBody and has no chunk length.
            rg_chunk_len <= rg_chunk_len + 1;
        end
    endrule

    // ==================================================================
    // READ PATH -- non-parallel
    // ==================================================================

    rule accept_ref (configured == CONFIGURED
                     && !rg_passthrough
                     && !rg_parallel_active
                     && !rg_rd_active
                     && !w_reconfiguring
                     &&& w_token_in_msg matches tagged Valid .cm
                     &&& cm.body matches tagged Tag_Data {.d, .st, .t_st}
                     &&& d matches tagged Tag_Ref {.r, .dealloc});
        CacheRefBody body = unpackCacheRef(r);
        rg_rd_active <= True;
        rg_rd_base <= body.start_tile;
        rg_rd_total <= body.num_tiles;
        rg_rd_issued <= 0;
        rg_rd_dealloc <= dealloc;
        rg_rd_token_st <= st;
        rg_rd_token_t_st <= t_st;
        w_token_in_accept.send();
    endrule

    rule issue_read (rg_rd_active && rg_rd_issued < rg_rd_total && rd_meta.notFull);
        Bool is_last = (rg_rd_issued + 1 == rg_rd_total);
        cache.read.request.put(L1ReadReq {
            addr: addrOf(rg_rd_base + zeroExtend(rg_rd_issued)),
            markDead: rg_rd_dealloc });

        rd_meta.enq(RdMeta {
            kind: Rd_Output,
            is_last: is_last,
            is_parallel: False,
            st: rg_rd_token_st,
            dealloc: rg_rd_dealloc });

        rg_rd_issued <= rg_rd_issued + 1;
        if (is_last) rg_rd_active <= False;
    endrule

    // ==================================================================
    // READ PATH -- parallel (Linear_To_Blocked / Blocked_To_Linear)
    // ==================================================================

    rule par_accept_ref (configured == CONFIGURED
                         && rg_parallel_active
                         && rg_par_matrix_buffered
                         && !rg_pr_active
                         && !w_reconfiguring
                         &&& w_token_in_msg matches tagged Valid .cm
                         &&& cm.body matches tagged Tag_Data {.d, .*, .*}
                         &&& d matches tagged Tag_Ref {.*, .dealloc});
        rg_pr_active <= True;
        rg_pr_mgroup <= 0;
        rg_pr_chunk_col <= 0;
        rg_pr_head <= 0;
        rg_pr_tile <= 0;
        rg_pr_dealloc <= dealloc;
        rg_sect_start_chunk_col <= 0;
        rg_sect_start_mgroup <= 0;
        w_token_in_accept.send();
    endrule

    rule par_issue_read (configured == CONFIGURED
                         && rg_parallel_active
                         && rg_pr_active
                         && rd_meta.notFull
                         && !w_reconfiguring);
        TileIdx off = parOffset(rg_pr_mgroup, rg_pr_chunk_col,
                                rg_pr_head, rg_pr_tile);
        cache.read.request.put(L1ReadReq {
            addr: addrOf(rg_par_matrix_start + off),
            markDead: rg_pr_dealloc });

        rd_meta.enq(RdMeta {
            kind: Rd_Output,
            is_last: False,
            is_parallel: True,
            st: parOutputSt(rg_pr_mgroup, rg_pr_chunk_col, rg_pr_head, rg_pr_tile),
            dealloc: rg_pr_dealloc });

        // Advance the cursor: tile -> head -> chunk_col -> m-group.
        //
        // Every piece of cursor state is computed into a local and written to
        // its register exactly once at the end. Assigning inside the nested
        // branches instead lets two writes to the same register both execute on
        // one path (a section boundary that is also the matrix boundary writes
        // the section-start registers twice), which BSV rejects as G0004.
        UInt#(8) nxt_tile = 0;
        UInt#(8) nxt_head = rg_pr_head;
        UInt#(8) nxt_cc = rg_pr_chunk_col;
        UInt#(8) nxt_mg = rg_pr_mgroup;
        UInt#(8) nxt_sect_cc = rg_sect_start_chunk_col;
        UInt#(8) nxt_sect_mg = rg_sect_start_mgroup;
        UInt#(16) nxt_rep_ctr = rg_internal_repeat_ctr;
        Bool nxt_active = True;
        Bool nxt_buffered = rg_par_matrix_buffered;
        StopToken nxt_head_st = rg_par_matrix_head_st;
        TileIdx nxt_matrix_start = rg_par_matrix_start;

        if (rg_pr_tile + 1 < rg_par_cols_per_chunk) begin
            nxt_tile = rg_pr_tile + 1;
        end else if (rg_pr_head + 1 < heads_per_mg()) begin
            nxt_head = rg_pr_head + 1;
        end else begin
            nxt_head = 0;
            // A sub-block just completed. Decide between replaying the current
            // repeat section and advancing to the next sub-block.
            StopToken sect_st = sectionSt(rg_pr_mgroup, rg_pr_chunk_col);
            Bool is_section_end = (sect_st >= rg_repeat_rank);
            Bool repeats_remain = (rg_internal_repeat_max > 0
                && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max);
            Bool last_cc = (rg_pr_chunk_col + 1 >= n_chunks());

            if (is_section_end && repeats_remain) begin
                nxt_rep_ctr = rg_internal_repeat_ctr + 1;
                nxt_cc = rg_sect_start_chunk_col;
                nxt_mg = rg_sect_start_mgroup;
            end else begin
                if (is_section_end) begin
                    nxt_rep_ctr = 0;
                    nxt_sect_cc = last_cc ? 0 : (rg_pr_chunk_col + 1);
                    nxt_sect_mg = last_cc ? (rg_pr_mgroup + 1) : rg_pr_mgroup;
                end
                if (!last_cc) begin
                    nxt_cc = rg_pr_chunk_col + 1;
                end else begin
                    nxt_cc = 0;
                    if (rg_pr_mgroup + 1 < rg_parallel_m) begin
                        nxt_mg = rg_pr_mgroup + 1;
                    end else begin
                        // Matrix fully drained: release the store-side
                        // backpressure so the next matrix can land, and rebase
                        // the matrix origin on the current write cursor (stores
                        // were held off for the whole read, so it has not moved).
                        nxt_mg = 0;
                        nxt_active = False;
                        nxt_buffered = False;
                        nxt_head_st = 0;
                        nxt_matrix_start = rg_store_next;
                        nxt_sect_cc = 0;
                        nxt_sect_mg = 0;
                    end
                end
            end
        end

        rg_pr_tile <= nxt_tile;
        rg_pr_head <= nxt_head;
        rg_pr_chunk_col <= nxt_cc;
        rg_pr_mgroup <= nxt_mg;
        rg_sect_start_chunk_col <= nxt_sect_cc;
        rg_sect_start_mgroup <= nxt_sect_mg;
        rg_internal_repeat_ctr <= nxt_rep_ctr;
        rg_pr_active <= nxt_active;
        rg_par_matrix_buffered <= nxt_buffered;
        rg_par_matrix_head_st <= nxt_head_st;
        rg_par_matrix_start <= nxt_matrix_start;
    endrule

    // ==================================================================
    // READ RESPONSE -- shared by both read paths
    // ==================================================================

    // Accumulation's read-modify-write completion: add the pending addend and
    // write it straight back, leaving the stored levels alone. Mirrors
    // BSV_PMU.bsv:1621.
    rule accum_rmw_rsp (rg_accum_pending && rd_meta.notEmpty
                        && rd_meta.first.kind == Rd_AccumRmw);
        let ct <- cache.read.response.get();
        rd_meta.deq;
        cache.write.put(L1WriteReq {
            addr: addrOf(rg_accum_addr),
            data: CacheTile { t: add_tile(ct.t, rg_accum_incoming),
                              st: ct.st, t_st: ct.t_st } });
        rg_accum_pending <= False;
        w_accum_wb.send();
    endrule

    // Drain completion: fold in the final addend (or, on a forced close, nothing
    // at all), stamp the reduced terminator onto the group's last tile, and
    // publish the region as one chunk. Mirrors BSV_PMU.bsv:1703.
    rule accum_drain_rsp (rg_accum_pending && rd_meta.notEmpty
                          && rd_meta.first.kind == Rd_AccumDrain
                          && !isValid(rg_pending_token));
        let ct <- cache.read.response.get();
        rd_meta.deq;

        Bool is_close = rg_accum_is_close;
        // A forced close has no incoming tile, so it also has to source its t_st
        // from the stored frame rather than from a trigger.
        Tile new_t = is_close ? ct.t : add_tile(ct.t, rg_accum_incoming);
        TileSt trigger_t_st = is_close ? ct.t_st : rg_accum_saved_t_st;

        // The non-parallel accumulator collapses exactly the reduced level and
        // passes everything above it through (out_st = in_st - 1).
        StopToken np_emit_st = (rg_accum_saved_st >= 1) ? (rg_accum_saved_st - 1) : 0;
        TileSt drain_t_st = rg_accum_reduces_t_st ? satSubTileSt(trigger_t_st, 1)
                                                  : trigger_t_st;

        // A parallel drain keeps the stored blocked stop token so the strided read
        // sees the same layout a non-accum store would have left; the read engine
        // derives its output levels from position. Only the non-parallel path
        // collapses the reduced level into the stored tile
        // (BSV_PMU.bsv:1723-1727).
        StopToken store_back_st = rg_parallel_active ? ct.st : np_emit_st;

        cache.write.put(L1WriteReq {
            addr: addrOf(rg_accum_addr),
            data: CacheTile { t: new_t, st: store_back_st, t_st: drain_t_st } });

        if (rg_parallel_active) begin
            // The reduce axis has now closed, so the accumulated matrix finally
            // becomes readable. The terminator follows the same head-relative
            // convention the non-accum parallel store uses, except that the
            // matrix close seen by the retile is the accumulator's output
            // terminator np_emit_st rather than the raw input level
            // (BSV_PMU.bsv:1759-1790).
            StopToken par_eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
            rg_par_matrix_buffered <= True;
            rg_par_matrix_head_st <= (np_emit_st >= par_eff_rank)
                                         ? (np_emit_st - par_eff_rank) : 0;
            rg_pending_token <= tagged Valid mkRefMsg(
                CacheRefBody {
                    stream:     myStream(),
                    start_tile: rg_accum_base,
                    num_tiles:  truncate(rg_accum_len),
                    st_rank:    (np_emit_st >= par_eff_rank)
                                    ? (np_emit_st - par_eff_rank) : 0 },
                0, 0);
        end else begin
            rg_pending_token <= tagged Valid mkRefMsg(
                CacheRefBody {
                    stream:     myStream(),
                    start_tile: rg_accum_base,
                    num_tiles:  truncate(rg_accum_len),
                    st_rank:    np_emit_st },
                np_emit_st, drain_t_st);
        end

        // Forced by end of stream, so queue the trailing marker behind this real
        // ref; token_out always prefers the ref (BSV_PMU.bsv:1802).
        if (is_close)
            rg_pending_end_token_out <= True;

        rg_accum_pending <= False;
        w_accum_wb.send();
    endrule

    // Mirrors BSV_PMU.bsv:2150-2166.
    rule read_response (data_out_q.notFull && rd_meta.notEmpty
                        && rd_meta.first.kind == Rd_Output);
        let ct <- cache.read.response.get();
        let meta = rd_meta.first;
        rd_meta.deq;

        StopToken out_st;
        TileSt out_t_st;
        if (meta.is_parallel) begin
            out_st = meta.st;
            out_t_st = ct.t_st;
        end else begin
            // Only the terminator is rebuilt; interior tiles keep the level they
            // were stored with. release_on_et stores natural levels throughout,
            // so it needs no reconstruction at all, and a non-parallel
            // accumulator's drain ref already carries the final reduced level
            // (which can sit below the bufferize rank), so it is emitted
            // directly rather than having the rank re-added.
            if (meta.is_last && !rg_release_on_et)
                out_st = (isValid(rg_accum_rank) && !rg_parallel_active)
                             ? meta.st
                             : rg_rank + meta.st;
            else
                out_st = ct.st;
            out_t_st = drainTileSt(rg_token_promotes_t_st, meta.dealloc,
                                   rg_rank, meta.st, ct.t_st);
        end

        data_out_q.enq(mkTileMsg(ct.t, out_st, out_t_st));
        if (rg_passthrough)
            rg_pt_retired[0] <= rg_pt_retired[0] + 1;
    endrule

    // ==================================================================
    // ACCUMULATION -- read-modify-write and drain (non-parallel)
    // ==================================================================

    // Later groups sum onto the filled region, one position at a time. The
    // cursor rewinds at each sub-piece boundary so every group lands on the same
    // positions. Mirrors BSV_PMU.bsv:1555.
    rule accum_rmw_req (configured == CONFIGURED
                        && !rg_passthrough
                        && rg_accum_filled
                        && !rg_accum_pending
                        && !w_accum_wb
                        && rd_meta.notFull
                        && !w_reconfiguring
                        &&& rg_accum_rank matches tagged Valid .ar
                        &&& w_data_in_msg matches tagged Valid .cm
                        &&& cm.body matches tagged Tag_Data {.d, .st, .t_st}
                        &&& d matches tagged Tag_Tile .t
                        &&& st < accumDrainLevel(rg_parallel_active, ar));
        TileIdx addr = rg_accum_base + zeroExtend(rg_accum_pos);
        cache.read.request.put(L1ReadReq { addr: addrOf(addr), markDead: False });
        rd_meta.enq(RdMeta { kind: Rd_AccumRmw, is_last: False,
                             is_parallel: False, st: 0, dealloc: False });

        rg_accum_addr <= addr;
        rg_accum_incoming <= t;
        rg_accum_pending <= True;
        rg_accum_is_close <= False;

        // Non-parallel groups rewind at each sub-piece boundary; a parallel copy
        // is one whole matrix, so it rewinds only at the matrix terminator.
        StopEval se = processStopToken(st, npSub(ar));
        Bool rewind = rg_parallel_active ? (st + 1 >= ar) : se.emit;
        rg_accum_pos <= rewind ? 0 : rg_accum_pos + 1;
        w_data_in_accept.send();
    endrule

    // A tile clearing the drain threshold is the group's last addend: fold it in
    // and publish the region as one chunk. Mirrors BSV_PMU.bsv:1643.
    rule accum_drain_req (configured == CONFIGURED
                          && !rg_passthrough
                          && rg_accum_filled
                          && !rg_accum_pending
                          && !w_accum_wb
                          && !isValid(rg_pending_token)
                          && rd_meta.notFull
                          && !w_reconfiguring
                          &&& rg_accum_rank matches tagged Valid .ar
                          &&& w_data_in_msg matches tagged Valid .cm
                          &&& cm.body matches tagged Tag_Data {.d, .st, .t_st}
                          &&& d matches tagged Tag_Tile .t
                          &&& st >= accumDrainLevel(rg_parallel_active, ar));
        TileIdx addr = rg_accum_base + zeroExtend(rg_accum_pos);
        cache.read.request.put(L1ReadReq { addr: addrOf(addr), markDead: False });
        rd_meta.enq(RdMeta { kind: Rd_AccumDrain, is_last: False,
                             is_parallel: False, st: 0, dealloc: False });

        rg_accum_addr <= addr;
        rg_accum_incoming <= t;
        rg_accum_saved_st <= st;
        rg_accum_saved_t_st <= t_st;
        rg_accum_pending <= True;
        rg_accum_is_close <= False;

        rg_accum_filled <= False;
        rg_accum_pos <= 0;
        w_data_in_accept.send();
    endrule

    // ==================================================================
    // PASSTHROUGH READ
    //
    // Self-triggered: no external read token is involved, so the reader simply
    // follows the writer. Deallocating as it goes recycles capacity behind
    // itself, which is what keeps the buffer unbounded. Reads stop at the store
    // cursor and resume when more arrives; the stream ends once the cursor has
    // caught up and the end token has been seen.
    // ==================================================================

    rule passthrough_self_read (configured == CONFIGURED
                                && rg_passthrough
                                && rg_pt_read_next < rg_store_next
                                && rd_meta.notFull
                                && !w_reconfiguring);
        // The tail is only identifiable once the end token has landed, which is
        // exactly BSV_PMU's condition for treating a NEXT_NONE link as the true
        // end rather than a still-growing one.
        Bool is_tail = rg_pt_end_stored[1]
                       && (rg_pt_read_next + 1 == rg_store_next);
        cache.read.request.put(L1ReadReq {
            addr: addrOf(rg_pt_read_next),
            markDead: True });
        rd_meta.enq(RdMeta {
            kind: Rd_Output,
            is_last: is_tail,
            is_parallel: False,
            st: 0,
            dealloc: True });
        rg_pt_read_next <= rg_pt_read_next + 1;
    endrule

    // ==================================================================
    // END OF STREAM
    //
    // A standalone Tag_EndToken arrives on data_in (store side) and, for a
    // token-driven read, again on token_in (read side). Each maps to a marker on
    // the corresponding output port. Exactly one of the three data_in rules
    // below fires per message: release_on_et, passthrough and the generic case
    // are mutually exclusive config modes, and the generic rule explicitly
    // excludes the other two rather than relying on a preempts pragma.
    // ==================================================================

    // Release-on-end-token (sentinel rank): the chunk never closed on a
    // stop-token threshold, so finalize it now. The terminator carries the last
    // stored tile's own unreduced st / t_st, because this mode deliberately
    // preserves every tile's natural level -- there is nothing to recompute.
    // Mirrors BSV_PMU.bsv:1452.
    rule end_token_release_on_et (configured == CONFIGURED
                                  && rg_release_on_et
                                  && rg_chunk_open
                                  && !rg_passthrough
                                  && !isValid(rg_pending_token)
                                  // An accum drain publishes its ref into the
                                  // same slot, so keep the two provably apart.
                                  && !rg_accum_pending
                                  && !w_reconfiguring
                                  &&& w_data_in_msg matches tagged Valid .cm
                                  &&& cm.body matches tagged Tag_EndToken);
        rg_pending_token <= tagged Valid mkRefMsg(
            CacheRefBody {
                stream:     myStream(),
                start_tile: rg_chunk_start,
                num_tiles:  truncate(rg_store_next - rg_chunk_start),
                st_rank:    rg_last_stored_st },
            rg_last_stored_st, rg_last_stored_t_st);
        rg_pending_end_token_out <= True;
        rg_chunk_open <= False;
        rg_chunk_start <= rg_store_next;
        rg_chunk_len <= 0;
        w_data_in_accept.send();
    endrule

    // Passthrough never tokenizes, so there is no ref to finalize here -- just
    // record that the stream ended. Because the reader trails the writer, a
    // read cursor that has caught up is only the true end of stream once this
    // latch is set; before that it is just a momentarily starved reader.
    // Mirrors BSV_PMU.bsv:1490.
    rule end_token_passthrough (configured == CONFIGURED
                                && rg_passthrough
                                && !rg_pt_end_stored[0]
                                && !w_reconfiguring
                                &&& w_data_in_msg matches tagged Valid .cm
                                &&& cm.body matches tagged Tag_EndToken);
        rg_pt_end_stored[0] <= True;
        w_data_in_accept.send();
    endrule

    // Passthrough's trailing marker on data_out: the whole buffered stream has
    // now been read back and handed off. Mirrors BSV_PMU.bsv:2365.
    rule passthrough_end_token_out (configured == CONFIGURED
                                    && rg_passthrough
                                    && rg_pt_end_stored[1]
                                    && rg_pt_read_next >= rg_store_next
                                    && !rd_meta.notEmpty
                                    && !data_out_q.notEmpty
                                    && !rg_pending_end_token_data_out
                                    && !w_reconfiguring);
        rg_pending_end_token_data_out <= True;
        rg_pt_end_stored[1] <= False;
    endrule

    // A full ring is legal and backpressures stores. Response retirement,
    // rather than read issuance, establishes that a slot can be reused.
    (* fire_when_enabled, no_implicit_conditions *)
    rule passthrough_cursor_overrun;
        TileIdx span = rg_store_next - rg_pt_retired[0];
        TileIdx limit = fromInteger(valueOf(CACHE_ADDRESSABLE_TILES));
        if (configured == CONFIGURED && rg_passthrough &&
            (rg_pt_retired[0] > rg_pt_read_next || rg_pt_read_next > rg_store_next ||
             span > limit))
            $fatal(1, "CachePMU[%0d,%0d]: passthrough reader is %0d tiles behind the writer, exceeding the %0d addressable per stream",
                   px, py, span, limit);
    endrule

    // Generic case: forward end-of-stream onto token_out.
    //
    // The parallel gate is the load-bearing one. A parallel matrix is drained by
    // a chain of self-issued reads, so there are multi-cycle windows where no
    // ref is pending even though sub-blocks remain. Without the
    // rg_par_matrix_buffered gate the marker would be served during such a
    // window, and HandshakeOutput's mkOutputHandshake latches the port "done" on
    // the first marker it sees, silently dropping every later continuation ref
    // and truncating the matrix (the bug fixed in 954adb3). Priority in
    // token_out.dataout() is not sufficient on its own, because it only applies
    // when a real ref and the marker are pending *simultaneously*.
    //
    // Deliberately not gated on !isValid(rg_pending_token), matching
    // BSV_PMU.bsv:1506-1513: that would force a schedule-time ordering against
    // the read-side rules that generate refs, which is a real BSC scheduling
    // cycle. Ordering is enforced in token_out instead.
    rule end_token_forward (configured == CONFIGURED
                            && !rg_passthrough
                            && !(rg_release_on_et && rg_chunk_open)
                            && !(isValid(rg_accum_rank) && rg_accum_filled
                                 && !rg_parallel_active)
                            && !(rg_parallel_active && rg_par_matrix_buffered)
                            && !rg_pending_end_token_out
                            && !w_reconfiguring
                            &&& w_data_in_msg matches tagged Valid .cm
                            &&& cm.body matches tagged Tag_EndToken);
        rg_pending_end_token_out <= True;
        w_data_in_accept.send();
    endrule

    // A complete accumulation group is emitted on its natural stop-token
    // threshold, which for the FINAL group of a stream never arrives -- there is
    // no following tile to carry it. Without this the fully reduced result would
    // sit in memory forever, so this is the normal termination path for the last
    // group, not a malformed-input rescue. Mirrors BSV_PMU.bsv:1826.
    rule end_token_accum_force_drain (configured == CONFIGURED
                                      && !rg_release_on_et
                                      && !rg_passthrough
                                      && !rg_parallel_active
                                      && rg_accum_filled
                                      && !rg_accum_pending
                                      && !w_accum_wb
                                      && !isValid(rg_pending_token)
                                      && rd_meta.notFull
                                      && !w_reconfiguring
                                      &&& rg_accum_rank matches tagged Valid .ar
                                      &&& w_data_in_msg matches tagged Valid .cm
                                      &&& cm.body matches tagged Tag_EndToken);
        // Address the group's LAST tile rather than rg_accum_pos. On the
        // threshold-drain path the cursor happens to sit on the last position
        // because the triggering tile is the group's final addend, but a complete
        // RMW pass rewinds the cursor to 0, so a forced close would otherwise
        // stamp the terminator onto the group's FIRST tile -- and since the read
        // path replays interior stop tokens verbatim, that stale terminator leaks
        // into the output. BSV_PMU.bsv:1841 uses rg_accum_pos here and does
        // exhibit that leak (see PMUAccumB2L_twoStageTest, tile 0).
        TileIdx addr = rg_accum_base
                       + zeroExtend(rg_accum_len - 1);
        cache.read.request.put(L1ReadReq { addr: addrOf(addr), markDead: False });
        rd_meta.enq(RdMeta { kind: Rd_AccumDrain, is_last: False,
                             is_parallel: False, st: 0, dealloc: False });

        rg_accum_addr <= addr;
        rg_accum_incoming <= unpack(0);
        // Synthesize the same "one above the drain threshold" value a real
        // triggering tile would have carried, so the group closes at exactly the
        // threshold (BSV_PMU.bsv:1851).
        rg_accum_saved_st <= npDrain(ar) + 1;
        rg_accum_pending <= True;
        rg_accum_is_close <= True;

        rg_accum_filled <= False;
        rg_accum_pos <= 0;
        w_data_in_accept.send();
    endrule

    // Read side: the end of the ref stream on token_in becomes the trailing
    // marker on data_out, but only once the whole read pipeline is idle, so it
    // cannot overtake tiles still in flight. Mirrors BSV_PMU.bsv:2325.
    rule end_token_data_out_forward (configured == CONFIGURED
                                     && !rg_passthrough
                                     && !rg_rd_active
                                     && !rg_pr_active
                                     && !rd_meta.notEmpty
                                     && !data_out_q.notEmpty
                                     && !rg_pending_end_token_data_out
                                     && !w_reconfiguring
                                     &&& w_token_in_msg matches tagged Valid .cm
                                     &&& cm.body matches tagged Tag_EndToken);
        rg_pending_end_token_data_out <= True;
        w_token_in_accept.send();
    endrule

    // ==================================================================
    // OFF-CHIP CREDITS
    //
    // The L1 never talks to DRAM directly: misses go to the shared L2, which is
    // the credit client. These stay False so the per-PMU credit slots in
    // ModernHeteroSystem remain harmless under either backend.
    // ==================================================================

    // ------------------------------------------------------------------
    // Tied-off inter-PMU mesh. These FIFOs are never enqueued, so every Get is
    // permanently not-ready; the Puts discard.
    // ------------------------------------------------------------------
    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) tie_req_space <- replicateM(mkFIFOF);
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) tie_rsp_space <- replicateM(mkFIFOF);
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  tie_dealloc   <- replicateM(mkFIFOF);
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      tie_upd       <- replicateM(mkFIFOF);
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  tie_req_data  <- replicateM(mkFIFOF);
    FIFOF#(PMUNocBits) tie_noc <- mkFIFOF;

    // ==================================================================
    // INTERFACES
    // ==================================================================

    interface BSV_PMU_IFC pmu;
        interface RecvCommit data_in;
            method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
                w_data_in_msg <= tagged Valid unpack(bits);
            endmethod
            method Bool accept() = w_data_in_accept;
        endinterface

        interface RecvCommit token_in;
            method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
                w_token_in_msg <= tagged Valid unpack(bits);
            endmethod
            method Bool accept() = w_token_in_accept;
        endinterface

        // Real tiles always win over the end marker, so the marker can only be
        // served once the queue has genuinely drained (BSV_PMU.bsv:3450, where
        // `attach` preempts `attach_end_token`).
        interface SendCommit data_out;
            method Maybe#(ChannelMessageBits) dataout();
                if (data_out_q.notEmpty)
                    return tagged Valid data_out_q.first;
                else if (rg_pending_end_token_data_out)
                    return tagged Valid pack(ChannelMessage {
                        body: tagged Tag_EndToken, id: outId() });
                else
                    return tagged Invalid;
            endmethod
            method Action ack();
                ack_data_out.send();
                // Route the ack to whichever of the two the dataout above
                // actually presented; they have independent completion state.
                if (data_out_q.notEmpty)
                    data_out_q.deq;
                else
                    rg_pending_end_token_data_out <= False;
            endmethod
        endinterface

        // Same priority on the token side (BSV_PMU.bsv:3873): a pending real ref
        // is always published before the standalone marker. This is what makes
        // end_token_forward safe to fire without checking rg_pending_token --
        // though only when both are pending at once, which is why that rule
        // still needs its own parallel-read gate.
        interface SendCommit token_out;
            method Maybe#(ChannelMessageBits) dataout();
                if (rg_pending_token matches tagged Valid .t)
                    return tagged Valid t;
                else if (rg_pending_end_token_out)
                    return tagged Valid pack(ChannelMessage {
                        body: tagged Tag_EndToken, id: outId() });
                else
                    return tagged Invalid;
            endmethod
            method Action ack();
                ack_token_out.send();
                if (isValid(rg_pending_token))
                    rg_pending_token <= tagged Invalid;
                else
                    rg_pending_end_token_out <= False;
            endmethod
        endinterface

        interface out_req_space = map(toGet, tie_req_space);
        interface out_rsp_space = map(toGet, tie_rsp_space);
        interface out_dealloc   = map(toGet, tie_dealloc);
        interface out_upd       = map(toGet, tie_upd);
        interface out_req_data  = map(toGet, tie_req_data);

        interface in_req_space = replicate(discardPut());
        interface in_rsp_space = replicate(discardPut());
        interface in_dealloc   = replicate(discardPut());
        interface in_upd       = replicate(discardPut());
        interface in_req_data  = replicate(discardPut());

        interface noc_out = toGet(tie_noc);
        interface noc_in  = discardPut();
        // The cache backend never spills, so it has no neighbor coordinates.
        method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = noAction;

        method Action reconfigure(Maybe#(StopToken) new_rank,
                                  Maybe#(UInt#(8)) new_evict_priority,
                                  Maybe#(StopToken) new_accum_rank,
                                  UInt#(16) internal_repeat,
                                  StopToken repeat_rank_in,
                                  Bool repeat_promotes_in,
                                  Maybe#(ParallelConfig) parallel_cfg,
                                  Bool accum_reduces_t_st_level,
                                  Bool token_promotes_t_st_level,
                                  Bool passthrough_in) if (!rd_meta.notEmpty);
            w_reconfiguring.send();

            rg_internal_repeat_max <= internal_repeat;
            rg_repeat_rank <= repeat_rank_in;
            rg_repeat_promotes <= repeat_promotes_in;
            rg_accum_reduces_t_st <= accum_reduces_t_st_level;
            rg_token_promotes_t_st <= token_promotes_t_st_level;
            rg_passthrough <= passthrough_in;

            if (new_rank matches tagged Valid .rr &&& isReleaseOnEndTokenRank(rr))
                rg_release_on_et <= True;
            else
                rg_release_on_et <= False;

            if (parallel_cfg matches tagged Valid .pcfg) begin
                rg_parallel_active <= True;
                rg_parallel_n <= pcfg.n;
                rg_parallel_m <= pcfg.m;
                rg_par_rows_per_mgroup <= pcfg.rows_per_mgroup;
                rg_par_cols_per_chunk <= pcfg.cols_per_chunk;
                rg_parallel_linear_to_blocked <= (pcfg.mode == Linear_To_Blocked);
            end else begin
                rg_parallel_active <= False;
                rg_parallel_n <= 1;
                rg_parallel_m <= 1;
                rg_par_rows_per_mgroup <= 1;
                rg_par_cols_per_chunk <= 1;
            end

            if (new_rank matches tagged Valid .r) begin
                configured <= CONFIGURED;
                rg_rank <= r;
                rg_priority <= new_evict_priority;
            end else begin
                configured <= NOT_SELECTED;
            end

            rg_accum_rank <= new_accum_rank;

            // Address space restarts; see the module header on why the L1 is
            // deliberately not invalidated here.
            rg_store_next <= 0;
            rg_chunk_start <= 0;
            rg_chunk_len <= 0;
            rg_par_matrix_start <= 0;
            rg_par_matrix_buffered <= False;
            rg_par_matrix_head_st <= 0;

            rg_rd_active <= False;
            rg_rd_issued <= 0;
            rg_rd_total <= 0;
            rg_pr_active <= False;
            rg_pr_mgroup <= 0;
            rg_pr_chunk_col <= 0;
            rg_pr_head <= 0;
            rg_pr_tile <= 0;
            rg_sect_start_chunk_col <= 0;
            rg_sect_start_mgroup <= 0;
            rg_internal_repeat_ctr <= 0;
            rg_pending_token <= tagged Invalid;

            rg_pending_end_token_out <= False;
            rg_pending_end_token_data_out <= False;
            rg_last_stored_st <= 0;
            rg_last_stored_t_st <= 0;
            rg_chunk_open <= False;
            rg_pt_read_next <= 0;
            rg_pt_retired[0] <= 0;
            rg_pt_end_stored[0] <= False;
            rg_accum_filled <= False;
            rg_accum_pos <= 0;
            rg_accum_len <= 0;
            rg_accum_base <= 0;
            rg_accum_pending <= False;
            rg_accum_is_close <= False;
        endmethod

        method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset);
            $fatal(1, "shuffle requires the linked-storage PMU backend");
        endmethod

        // Pooling is an allocation optimization of the linked-storage backend.
        // CachePMU retains its ordinary allocation and repeat behavior.
        method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length);
            noAction;
        endmethod

        method Action set_default();
            configured <= NOT_SELECTED;
        endmethod

        // Matches BSV_PMU.bsv:4014 exactly: this reports whether a handshake
        // moved this cycle, not whether work is outstanding. It must stay purely
        // combinational on wires -- deriving it from queue state instead creates
        // a scheduling path through the rules that enqueue, which BSV rejects
        // (G0095) because the parent may call the method conditionally.
        method Bool is_active() = w_data_in_accept || w_token_in_accept
                                  || ack_data_out || ack_token_out;

        // Single caller: displayStats is a one-port method, so the L1 stats can
        // only be dumped from here. The id is the flattened PMU index, so the
        // per-PMU lines are distinguishable in a whole-system dump.
        method Action print_stats();
            cache.displayStats(truncate(myStream().id));
        endmethod

        method Bool offchip_read_credit_wanted() = False;
        method Bool offchip_write_credit_wanted() = False;
        method Action offchip_read_credit_grant(Bool g);
            oc_rd_grant_w <= g;
        endmethod
        method Action offchip_write_credit_grant(Bool g);
            oc_wr_grant_w <= g;
        endmethod
    endinterface

    interface toL2 = cache.toL2;
endmodule

endpackage
