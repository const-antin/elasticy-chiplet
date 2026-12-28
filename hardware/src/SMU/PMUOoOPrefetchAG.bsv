package PMUOoOPrefetchAG;

// ============================================================================
// mkOoOPrefetchAG -- Module 9 of the Modular Multi-Hop PMU Architecture
// (Reset Domain B: Persistent Across Mode Reconfigurations)
//
// Responsibilities:
//   1. Persistent 16-context out-of-order IO prefetch & FIFO context manager
//      implementing PMUFifoContextIfc, replay signaling, and occ_tier.
//   2. 16-entry ready_pages ring (128-tile multi-hop lease cushion) counted
//      monotonically in pages_allocated() for exact Total (K=0) & Total - K
//      tile quotas with Reconfigurable_IO_3META_PMU.
//   3. Tagless 64-Slab x 16-Page (1,024-Page = 8,192-Tile) Shared Multi-Deque
//      with 0 hash functions, 0 tags, 0 cache ways, and 0 conflict misses,
//      dynamically shared across active contexts and backed by BankPageFooter
//      prefetch + donor-side chained burst reads for streams > 1,024 pages.
//   4. Deterministic Dynamic OoO Removal (do_ooo_tail_drop + fifo_ooo_dropped
//      rewind) directly popping the tail of the tagless per-context deque
//      (plus ooo_prev_sram & tagless ctx_spill_undo_rf beyond 1,024 pages).
//
// Pure ASCII comments only. Zero manual urgency pragmas.
// ============================================================================

import Vector::*;
import RegFile::*;
import FIFOF::*;
import ConfigReg::*;
import GetPut::*;

import Parameters::*;
import Types::*;
import PMUTypes::*;
import MemoryBackendIfc::*;
import PMUModularIfcs::*;

typedef Bit#(4)  FifoCtxIdx;
typedef Bit#(6)  IoSlabId;
typedef Bit#(10) IoSlabSlot;

function Get#(t) oooFifofToGet(FIFOF#(t) f) provisos (Bits#(t, wt));
    return interface Get;
        method ActionValue#(t) get() if (f.notEmpty);
            f.deq;
            return f.first;
        endmethod
    endinterface;
endfunction

(* noinline *)
function Maybe#(IoSlabId) firstFreeSlabHelper(Bit#(64) free_bm);
    Bool found   = False;
    IoSlabId sid = 0;
    for (Integer i = 0; i < 64; i = i + 1) begin
        if (!found && free_bm[i] == 1'b1) begin
            found = True;
            sid   = fromInteger(i);
        end
    end
    return found ? tagged Valid sid : tagged Invalid;
endfunction

(* noinline *)
function Tuple4#(Bool, FifoCtxIdx, Bool, FifoCtxIdx) findCtxAndFreeHelper(
        Bit#(MAX_FIFO_CONTEXTS) valid_mask,
        Vector#(MAX_FIFO_CONTEXTS, StreamID) sids,
        StreamID target_sid);
    Bool found    = False;
    FifoCtxIdx fx = 0;
    Bool has_free = False;
    FifoCtxIdx zx = 0;
    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
        if (!found && valid_mask[i] == 1'b1 && sids[i] == target_sid) begin
            found = True;
            fx    = fromInteger(i);
        end
        if (!has_free && valid_mask[i] == 1'b0) begin
            has_free = True;
            zx       = fromInteger(i);
        end
    end
    return tuple4(found, fx, has_free, zx);
endfunction

(* noinline *)
function Maybe#(FifoCtxIdx) findVictimCtxHelper(
        Bit#(MAX_FIFO_CONTEXTS) valid_mask,
        Bit#(MAX_FIFO_CONTEXTS) has_pg_mask,
        Vector#(MAX_FIFO_CONTEXTS, StreamID) sids,
        Vector#(MAX_FIFO_CONTEXTS, UInt#(32)) tiles_v,
        Maybe#(StreamID) m_vsid,
        Bool out_active,
        FifoCtxIdx rctx);
    Bool found_v  = False;
    FifoCtxIdx vx = 0;
    if (m_vsid matches tagged Valid .vsid) begin
        for (Integer i = valueOf(MAX_FIFO_CONTEXTS) - 1; i >= 0; i = i - 1) begin
            if (!found_v && valid_mask[i] == 1'b1 && has_pg_mask[i] == 1'b1
                && sids[i] == vsid && (!out_active || fromInteger(i) != rctx)
                && tiles_v[i] != 0) begin
                found_v = True;
                vx      = fromInteger(i);
            end
        end
    end
    return found_v ? tagged Valid vx : tagged Invalid;
endfunction

(* noinline *)
function Bool canConfigureInputHelper(Bit#(MAX_FIFO_CONTEXTS) valid_mask,
                                      Vector#(MAX_FIFO_CONTEXTS, StreamID) sids,
                                      StreamID sid);
    Bool exists  = False;
    Bool hasFree = (valid_mask != maxBound);
    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
        if (valid_mask[i] == 1'b1 && sids[i] == sid)
            exists = True;
    end
    return hasFree || exists;
endfunction

(* noinline *)
function Bit#(2) calcOccTierHelper(UInt#(32) occ);
    return (occ < 64) ? 2'd0 : ((occ < 256) ? 2'd1 : ((occ < 512) ? 2'd2 : 2'd3));
endfunction

(* noinline *)
function Bool checkReadCtxAtEnd(Vector#(MAX_FIFO_CONTEXTS, Bool) closed_v,
                                Vector#(MAX_FIFO_CONTEXTS, UInt#(32)) tiles_v,
                                FifoCtxIdx rctx, UInt#(32) rel);
    return closed_v[rctx] && (rel == tiles_v[rctx]);
endfunction

(* noinline *)
function UInt#(32) selCtxTiles(Vector#(MAX_FIFO_CONTEXTS, UInt#(32)) tiles_v, FifoCtxIdx idx);
    return tiles_v[idx];
endfunction

(* noinline *)
function PageHandle selCtxPage(Vector#(MAX_FIFO_CONTEXTS, PageHandle) pg_v, FifoCtxIdx idx);
    return pg_v[idx];
endfunction

(* synthesize *)
module mkOoOPrefetchAG(OoOPrefetchAGIfc);

    // ------------------------------------------------------------------------
    // Coordinates, Reserve Config, and VSC Status / Control
    // ------------------------------------------------------------------------
    Reg#(PMUCoord) rg_ox <- mkConfigReg(0);
    Reg#(PMUCoord) rg_oy <- mkConfigReg(0);

    Reg#(PrefetchReserveCfg) rg_ext_reserve_cfg <- mkConfigReg(PrefetchReserveCfg {
        override_en: False, reserve_k_tiles: 0, local_sram_reserve_sets: 8
    });
    Reg#(Bool)            rg_reg_mode_pressure <- mkConfigReg(False);
    Reg#(VSCIOStatusSnap) rg_vsc_status        <- mkConfigReg(unpack(0));

    Reg#(Bool)            rg_fifo_reservations <- mkConfigReg(False);
    Reg#(Bool)            rg_fifo_res_demand   <- mkConfigReg(False);
    Reg#(Bool)            rg_ooo_tail_drop_en  <- mkConfigReg(False);
    Reg#(Bool)            rg_in_order_demand   <- mkConfigReg(False);
    Reg#(Bool)            rg_can_rewind        <- mkConfigReg(False);
    Reg#(Maybe#(StreamID)) rg_ooo_victim_sid   <- mkConfigReg(tagged Invalid);

    // ------------------------------------------------------------------------
    // 16-Entry Pre-Leased Page Ring (128-Tile Multi-Hop Cushion)
    // ------------------------------------------------------------------------
    Vector#(16, Reg#(Tuple2#(PageHandle, Bool))) ready_pages_buf <- replicateM(mkRegU);
    Reg#(UInt#(4))  rg_ready_head       <- mkReg(0);
    Reg#(UInt#(4))  rg_ready_tail       <- mkReg(0);
    Reg#(UInt#(5))  rg_ready_cnt[2]     <- mkCReg(2, 0);
    Reg#(UInt#(32)) rg_pages_allocated  <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // Tagless 64-Slab x 16-Page (1,024-Page) Multi-Deque + Overflow Rewind
    //   - 0 hash functions, 0 tags, 0 cache ways, 0 boot init cycles!
    // ------------------------------------------------------------------------
    RegFile#(IoSlabSlot, Tuple2#(PageHandle, Bool)) q_data_rf         <- mkRegFileFull;
    RegFile#(Bit#(9),    Tuple2#(PageHandle, Bool)) ctx_spill_undo_rf <- mkRegFileFull;
    RegFile#(Bit#(7),    Tuple2#(PageHandle, Bool)) ooo_prev_sram     <- mkRegFileFull;

    Reg#(Bit#(64))                 rg_slab_free <- mkConfigReg(maxBound);
    Vector#(64, Reg#(IoSlabId))    slab_next    <- replicateM(mkConfigReg(0));
    Vector#(64, Reg#(IoSlabId))    slab_prev    <- replicateM(mkConfigReg(0));

    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))     ctx_has_slab  <- replicateM(mkConfigReg(False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(IoSlabId)) ctx_head_slab <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(4))) ctx_head_idx  <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(IoSlabId)) ctx_tail_slab <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(4))) ctx_tail_idx  <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(11))) ctx_q_cnt    <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(16))) ctx_q_spilled <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(6)))  ctx_undo_cnt  <- replicateM(mkConfigReg(0));

    // Disjoint rule -> canon_slabs command wires (100% CF between ingest & read!)
    RWire#(FifoCtxIdx)                           rw_q_init_ctx   <- mkRWire;
    RWire#(Tuple3#(FifoCtxIdx, Bool, IoSlabId))  rw_q_push       <- mkRWire;
    RWire#(FifoCtxIdx)                           rw_q_spill_push <- mkRWire;
    RWire#(Tuple2#(FifoCtxIdx, Bool))            rw_q_drop_pop   <- mkRWire;
    RWire#(FifoCtxIdx)                           rw_q_read_pop   <- mkRWire;
    RWire#(FifoCtxIdx)                           rw_q_read_close <- mkRWire;

    // ------------------------------------------------------------------------
    // 16 Persistent OoO Contexts
    // ------------------------------------------------------------------------
    Vector#(MAX_FIFO_CONTEXTS, Array#(Reg#(Bool))) ctx_valid        <- replicateM(mkCReg(3, False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(StreamID))     ctx_sid          <- replicateM(mkConfigReg(unpack(0)));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(PageHandle))   ctx_head_page    <- replicateM(mkConfigReg(unpack(0)));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))         ctx_head_is_sram <- replicateM(mkConfigReg(False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(PageHandle))   ctx_tail_page    <- replicateM(mkConfigReg(unpack(0)));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))         ctx_tail_is_sram <- replicateM(mkConfigReg(False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(FrameOffset))  ctx_tail_off     <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(32)))    ctx_tiles        <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))         ctx_has_page     <- replicateM(mkConfigReg(False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))         ctx_closed       <- replicateM(mkConfigReg(False));

    Reg#(FifoCtxIdx)           rg_active_write_ctx <- mkConfigReg(0);
    Reg#(Maybe#(GlobalPortID)) rg_input_owner      <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                 rg_shared_closed    <- mkConfigReg(True);

    Reg#(FifoCtxIdx)           rg_active_read_ctx  <- mkConfigReg(0);
    Reg#(Maybe#(GlobalPortID)) rg_output_owner     <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                 rg_fifo_replay      <- mkConfigReg(False);

    Reg#(PageHandle)           rg_read_page        <- mkConfigReg(unpack(0));
    Reg#(FrameOffset)          rg_read_off         <- mkConfigReg(0);
    Reg#(Bool)                 rg_read_page_loaded <- mkConfigReg(False);
    Reg#(Bool)                 rg_read_need_next   <- mkConfigReg(False);
    Reg#(Maybe#(PageHandle))   rg_fetched_next     <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                 rg_ftr_wait         <- mkConfigReg(False);
    Reg#(Bool)                 rg_chain_inflight   <- mkConfigReg(False);
    Reg#(UInt#(32))            rg_read_issued      <- mkConfigReg(0);
    Reg#(UInt#(32))            rg_read_released[2] <- mkCReg(2, 0);

    // Global reservation / write / release counters + 1-bit precomputed guards
    Reg#(UInt#(32))            rg_shared_reserved  <- mkConfigReg(0);
    Reg#(UInt#(32))            rg_shared_write     <- mkConfigReg(0);
    Reg#(UInt#(32))            rg_shared_release   <- mkConfigReg(0);
    Reg#(UInt#(8))             rg_open_tail_slots  <- mkConfigReg(0);
    Reg#(UInt#(24))            rg_backed_rem       <- mkConfigReg(0);
    Reg#(UInt#(24))            rg_room_rem         <- mkConfigReg(fromInteger(valueOf(FIFO_MAX_ENTRIES)));
    Reg#(Bool)                 rg_can_reserve      <- mkConfigReg(False);
    Reg#(Bool)                 rg_never_reserved   <- mkConfigReg(True);
    Reg#(Maybe#(FifoCtxIdx))   rg_vic_idx          <- mkConfigReg(tagged Invalid);
    PulseWire                  pw_reserve_frame    <- mkPulseWire;
    PulseWire                  pw_page_leased      <- mkPulseWire;
    PulseWire                  pw_ack_data_beat    <- mkPulseWire;
    PulseWire                  pw_ack_end_beat     <- mkPulseWire;
    RWire#(UInt#(16))          rw_drop_release     <- mkRWire;
    RWire#(UInt#(8))           rw_lost_tail_slots  <- mkRWire;

    // Method -> Rule same-cycle command wires
    RWire#(GlobalPortID)               rw_cfg_input  <- mkRWire;
    RWire#(Tuple2#(GlobalPortID, Bool)) rw_cfg_output <- mkRWire;

    // Staging FIFOs
    FIFOF#(ChannelMessageBits)           in_beat_q             <- mkUGSizedFIFOF(2);
    FIFOF#(PageHandle)                   evicted_vp_q          <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple2#(StreamID, UInt#(16))) ooo_dropped_q         <- mkUGSizedFIFOF(2);
    FIFOF#(PageHandle)                   drop_free_q           <- mkUGSizedFIFOF(4);
    FIFOF#(PageHandle)                   ret_free_q            <- mkUGSizedFIFOF(8);
    FIFOF#(Tuple2#(UInt#(32), PageHandle)) page_free_after_rel_q <- mkUGSizedFIFOF(8);

    // VSCIOClientPortIfc staging queues
    FIFOF#(PageHandle)                   vsc_free_q         <- mkUGSizedFIFOF(8);
    FIFOF#(VSCIOWriteReqBits)            vsc_wr_q           <- mkUGSizedFIFOF(4);
    FIFOF#(VSCIOLinkSealReqBits)         vsc_lseal_q        <- mkUGSizedFIFOF(4);
    FIFOF#(PageHandle)                   vsc_ftr_req_q      <- mkUGSizedFIFOF(4);
    FIFOF#(PageFooterRspBits)            vsc_ftr_rsp_q      <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple2#(PageSlotId, Bool))    vsc_rd_req_q       <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple3#(PageHandle, UInt#(2), Bool)) vsc_chain_rd_req_q <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle))) vsc_chain_done_q <- mkUGSizedFIFOF(2);
    FIFOF#(PMUTaggedTileBits)            vsc_ord_rsp_q      <- mkUGSizedFIFOF(4);

    // ------------------------------------------------------------------------
    // Combinational Capacity & Context Predicates
    // ------------------------------------------------------------------------
    function Bool canConfigureInput(StreamID sid);
        Bit#(MAX_FIFO_CONTEXTS) vm = 0;
        for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1)
            vm[i] = pack(ctx_valid[i][0]);
        return canConfigureInputHelper(vm, readVReg(ctx_sid), sid);
    endfunction

    function UInt#(32) calcOccupiedAndReserved();
        UInt#(32) wr_or_res = rg_fifo_reservations ? rg_shared_reserved : rg_shared_write;
        return (wr_or_res >= rg_shared_release) ? (wr_or_res - rg_shared_release) : 0;
    endfunction

    function UInt#(32) calcAvailableSlots();
        return zeroExtend(min(rg_backed_rem, rg_room_rem));
    endfunction

    Bool fifo_at_end = isValid(rg_output_owner)
                    && !rg_chain_inflight
                    && !vsc_chain_done_q.notEmpty
                    && checkReadCtxAtEnd(readVReg(ctx_closed), readVReg(ctx_tiles), rg_active_read_ctx, rg_read_released[0])
                    && !vsc_ord_rsp_q.notEmpty;

    // ========================================================================
    // Rule 1: Canonical Tagless Slab Multi-Deque Pointer & Free-Bitmap Manager
    // ========================================================================
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_slabs (isValid(rw_q_read_close.wget) || isValid(rw_q_init_ctx.wget)
                      || isValid(rw_q_push.wget) || isValid(rw_q_spill_push.wget)
                      || isValid(rw_q_drop_pop.wget) || isValid(rw_q_read_pop.wget));
        Bit#(64)                             free_bm   = rg_slab_free;
        Vector#(64, IoSlabId)                nxt_snext = readVReg(slab_next);
        Vector#(64, IoSlabId)                nxt_sprev = readVReg(slab_prev);
        Vector#(MAX_FIFO_CONTEXTS, Bool)     has_s     = readVReg(ctx_has_slab);
        Vector#(MAX_FIFO_CONTEXTS, IoSlabId) h_slab    = readVReg(ctx_head_slab);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(4)) h_idx     = readVReg(ctx_head_idx);
        Vector#(MAX_FIFO_CONTEXTS, IoSlabId) t_slab    = readVReg(ctx_tail_slab);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(4)) t_idx     = readVReg(ctx_tail_idx);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(11)) q_cnt    = readVReg(ctx_q_cnt);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(16)) q_sp     = readVReg(ctx_q_spilled);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(6))  u_cnt    = readVReg(ctx_undo_cnt);

        // 1. Reader EndToken context retirement (frees any attached final partial slab)
        if (rw_q_read_close.wget matches tagged Valid .rctx) begin
            if (has_s[rctx])
                free_bm = free_bm | (64'd1 << h_slab[rctx]);
            has_s[rctx] = False;
            h_idx[rctx] = 0;
            t_idx[rctx] = 0;
            q_cnt[rctx] = 0;
            q_sp[rctx]  = 0;
            u_cnt[rctx] = 0;
        end

        // 2. Fresh writer context allocation
        if (rw_q_init_ctx.wget matches tagged Valid .zx) begin
            if (has_s[zx])
                free_bm = free_bm | (64'd1 << h_slab[zx]);
            has_s[zx] = False;
            h_idx[zx] = 0;
            t_idx[zx] = 0;
            q_cnt[zx] = 0;
            q_sp[zx]  = 0;
            u_cnt[zx] = 0;
        end

        // 3. Writer FIFO push (processed BEFORE same-cycle reader pop on live contexts!)
        if (rw_q_push.wget matches tagged Valid {.wctx, .alloc_ns, .ns}) begin
            if (alloc_ns) begin
                free_bm = free_bm & ~(64'd1 << ns);
                if (!has_s[wctx]) begin
                    has_s[wctx]  = True;
                    h_slab[wctx] = ns;
                    h_idx[wctx]  = 0;
                    t_slab[wctx] = ns;
                    t_idx[wctx]  = 0;
                end else begin
                    IoSlabId prev_ts   = t_slab[wctx];
                    nxt_snext[prev_ts] = ns;
                    nxt_sprev[ns]      = prev_ts;
                    t_slab[wctx]       = ns;
                    t_idx[wctx]        = 0;
                end
            end else begin
                t_idx[wctx] = t_idx[wctx] + 1;
            end
            q_cnt[wctx] = q_cnt[wctx] + 1;
        end

        // 4. Writer spilled push (beyond 1,024 queued pages)
        if (rw_q_spill_push.wget matches tagged Valid .sctx) begin
            q_sp[sctx] = q_sp[sctx] + 1;
            if (u_cnt[sctx] < 32)
                u_cnt[sctx] = u_cnt[sctx] + 1;
        end

        // 5. OoO tail-drop LIFO pop from tail of non-reading victim context
        if (rw_q_drop_pop.wget matches tagged Valid {.vc, .only_pg}) begin
            if (only_pg) begin
                if (has_s[vc])
                    free_bm = free_bm | (64'd1 << h_slab[vc]);
                has_s[vc] = False;
                h_idx[vc] = 0;
                t_idx[vc] = 0;
                q_cnt[vc] = 0;
                q_sp[vc]  = 0;
                u_cnt[vc] = 0;
            end else if (q_sp[vc] > 0) begin
                q_sp[vc] = q_sp[vc] - 1;
                if (u_cnt[vc] > 0)
                    u_cnt[vc] = u_cnt[vc] - 1;
            end else if (q_cnt[vc] != 0) begin
                if (q_cnt[vc] == 1) begin
                    free_bm   = free_bm | (64'd1 << t_slab[vc]);
                    has_s[vc] = False;
                    h_idx[vc] = 0;
                    t_idx[vc] = 0;
                    q_cnt[vc] = 0;
                end else if (t_idx[vc] > 0) begin
                    t_idx[vc] = t_idx[vc] - 1;
                    q_cnt[vc] = q_cnt[vc] - 1;
                end else begin
                    IoSlabId ps = nxt_sprev[t_slab[vc]];
                    free_bm     = free_bm | (64'd1 << t_slab[vc]);
                    t_slab[vc]  = ps;
                    t_idx[vc]   = 15;
                    q_cnt[vc]   = q_cnt[vc] - 1;
                end
            end
        end

        // 6. Reader FIFO pop from front of active read context
        if (rw_q_read_pop.wget matches tagged Valid .pctx) begin
            if (q_cnt[pctx] != 0) begin
                if (h_idx[pctx] < 15) begin
                    h_idx[pctx] = h_idx[pctx] + 1;
                    q_cnt[pctx] = q_cnt[pctx] - 1;
                end else if (q_cnt[pctx] >= 2) begin
                    IoSlabId cur_hs = h_slab[pctx];
                    IoSlabId nxt_hs = nxt_snext[cur_hs];
                    free_bm         = free_bm | (64'd1 << cur_hs);
                    h_slab[pctx]    = nxt_hs;
                    h_idx[pctx]     = 0;
                    q_cnt[pctx]     = q_cnt[pctx] - 1;
                end else begin
                    free_bm     = free_bm | (64'd1 << h_slab[pctx]);
                    has_s[pctx] = False;
                    h_idx[pctx] = 0;
                    t_idx[pctx] = 0;
                    q_cnt[pctx] = 0;
                end
            end
        end

        rg_slab_free <= free_bm;
        writeVReg(slab_next,     nxt_snext);
        writeVReg(slab_prev,     nxt_sprev);
        writeVReg(ctx_has_slab,  has_s);
        writeVReg(ctx_head_slab, h_slab);
        writeVReg(ctx_head_idx,  h_idx);
        writeVReg(ctx_tail_slab, t_slab);
        writeVReg(ctx_tail_idx,  t_idx);
        writeVReg(ctx_q_cnt,     q_cnt);
        writeVReg(ctx_q_spilled, q_sp);
        writeVReg(ctx_undo_cnt,  u_cnt);
    endrule

    // ========================================================================
    // Rule 2: Ingest, Context Input Config, Eviction Tracking & OoO Tail-Drop
    // ========================================================================
    rule step_ingest_and_drop (isValid(rw_cfg_input.wget)
                               || evicted_vp_q.notEmpty
                               || (!rg_shared_closed && in_beat_q.notEmpty)
                               || (rg_ooo_tail_drop_en && rg_can_rewind && isValid(rg_vic_idx)
                                   && rg_vsc_status.local_sram_below_reserve));
        UInt#(32) inc_write    = 0;
        UInt#(8)  nxt_open_ts  = rg_open_tail_slots;
        Bool do_lseal_enq      = False;
        VSCIOLinkSealReqBits lseal_bits = ?;

        if (rw_cfg_input.wget matches tagged Valid .owner) begin
            Bit#(MAX_FIFO_CONTEXTS) vm1 = 0;
            for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1)
                vm1[i] = pack(ctx_valid[i][1]);
            let {found, fx, has_free, zx} = findCtxAndFreeHelper(vm1, readVReg(ctx_sid), owner.sid);
            if (found) begin
                rg_active_write_ctx <= fx;
            end else if (has_free) begin
                for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                    if (zx == fromInteger(i)) begin
                        ctx_valid[i][1]     <= True;
                        ctx_sid[i]          <= owner.sid;
                        ctx_tail_off[i]     <= 0;
                        ctx_tiles[i]        <= 0;
                        ctx_has_page[i]     <= False;
                        ctx_head_is_sram[i] <= False;
                        ctx_tail_is_sram[i] <= False;
                        ctx_closed[i]       <= False;
                    end
                end
                rw_q_init_ctx.wset(zx);
                rg_active_write_ctx <= zx;
            end
            rg_input_owner   <= tagged Valid owner;
            rg_shared_closed <= False;
        end else if (evicted_vp_q.notEmpty) begin
            PageHandle ev_pg = evicted_vp_q.first;
            evicted_vp_q.deq;
            for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                if (ctx_valid[i][1] && ctx_has_page[i]) begin
                    if (ctx_head_page[i] == ev_pg)
                        ctx_head_is_sram[i] <= False;
                    if (ctx_tail_page[i] == ev_pg)
                        ctx_tail_is_sram[i] <= False;
                end
            end
        end else if (!rg_shared_closed && in_beat_q.notEmpty) begin
            ChannelMessage cm = unpack(in_beat_q.first);
            FifoCtxIdx wctx = rg_active_write_ctx;
            if (cm.body matches tagged Tag_EndToken) begin
                Bool need_seal = ctx_has_page[wctx] && (ctx_tail_off[wctx] != 0);
                if (!need_seal || vsc_lseal_q.notFull) begin
                    in_beat_q.deq;
                    if (need_seal) begin
                        FrameOffset last_idx = ctx_tail_off[wctx] - 1;
                        UInt#(8) rem_ts = 8 - unpack(zeroExtend(ctx_tail_off[wctx]));
                        if (!ctx_closed[wctx]) begin
                            nxt_open_ts = nxt_open_ts - rem_ts;
                            rw_lost_tail_slots.wset(rem_ts);
                        end
                        do_lseal_enq = True;
                        lseal_bits   = pack(VSCIOLinkSealReq {
                            page:          selCtxPage(readVReg(ctx_tail_page), wctx),
                            idx:           last_idx,
                            next_page:     tagged Invalid,
                            terminal_none: True,
                            seal_evict:    True
                        });
                    end
                    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                        if (wctx == fromInteger(i))
                            ctx_closed[i] <= True;
                    end
                    rg_input_owner   <= tagged Invalid;
                    rg_shared_closed <= True;
                end
            end else if (cm.body matches tagged Tag_Data {.inner, .st_val, .tst_val}
                         &&& inner matches tagged Tag_Tile .t_val) begin
                FrameOffset woff = ctx_tail_off[wctx];
                Bool need_new_pg = (woff == 0);
                Bool need_link   = need_new_pg && ctx_has_page[wctx];
                Bool pg_avail    = !need_new_pg || (rg_ready_cnt[0] > 0);
                Bool q_avail     = vsc_wr_q.notFull && (!need_link || vsc_lseal_q.notFull);

                if (pg_avail && q_avail) begin
                    in_beat_q.deq;
                    let {rdy_pg, rdy_sram} = ready_pages_buf[rg_ready_head];
                    PageHandle prev_tail_pg = selCtxPage(readVReg(ctx_tail_page), wctx);
                    PageHandle wpage = need_new_pg ? rdy_pg : prev_tail_pg;
                    Bool wsram       = need_new_pg ? rdy_sram : ctx_tail_is_sram[wctx];

                    if (need_new_pg) begin
                        rg_ready_head   <= rg_ready_head + 1;
                        rg_ready_cnt[0] <= rg_ready_cnt[0] - 1;
                        if (need_link) begin
                            PageHandle prev_pg = prev_tail_pg;
                            Bool prev_sram     = ctx_tail_is_sram[wctx];
                            UInt#(16) w_spilled = ctx_q_spilled[wctx];
                            Bool w_has_slab     = ctx_has_slab[wctx];
                            UInt#(4) w_tidx     = ctx_tail_idx[wctx];
                            Maybe#(IoSlabId) m_free_slab = firstFreeSlabHelper(rg_slab_free);

                            if (w_spilled == 0 && w_has_slab && w_tidx < 15) begin
                                UInt#(4) n_tidx = w_tidx + 1;
                                q_data_rf.upd({ ctx_tail_slab[wctx], pack(n_tidx) }, tuple2(wpage, wsram));
                                rw_q_push.wset(tuple3(wctx, False, 0));
                            end else if (w_spilled == 0 && (!w_has_slab || w_tidx == 15)
                                         &&& m_free_slab matches tagged Valid .ns) begin
                                q_data_rf.upd({ ns, 4'd0 }, tuple2(wpage, wsram));
                                rw_q_push.wset(tuple3(wctx, True, ns));
                            end else begin
                                if (wsram) begin
                                    Bit#(7) s7 = truncate(pack(wpage.vp));
                                    ooo_prev_sram.upd(s7, tuple2(prev_pg, prev_sram));
                                end
                                Bit#(5) uidx = pack(w_spilled)[4:0];
                                ctx_spill_undo_rf.upd({ wctx, uidx }, tuple2(prev_pg, prev_sram));
                                rw_q_spill_push.wset(wctx);
                            end

                            do_lseal_enq = True;
                            lseal_bits   = pack(VSCIOLinkSealReq {
                                page:          prev_pg,
                                idx:           7,
                                next_page:     tagged Valid wpage,
                                terminal_none: False,
                                seal_evict:    True
                            });
                        end
                    end

                    PMUTaggedTile ptt = PMUTaggedTile { t: t_val, st: st_val, t_st: tst_val, et: 0 };
                    vsc_wr_q.enq(pack(VSCIOWriteReq {
                        slot:          PageSlotId { page: wpage, offset: woff },
                        tile:          ptt,
                        page_complete: (woff == 7),
                        terminal_none: False,
                        next_page:     tagged Invalid
                    }));

                    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                        if (wctx == fromInteger(i)) begin
                            if (need_new_pg) begin
                                if (!ctx_has_page[i]) begin
                                    ctx_head_page[i]    <= wpage;
                                    ctx_head_is_sram[i] <= wsram;
                                    ctx_has_page[i]     <= True;
                                end
                                ctx_tail_page[i]    <= wpage;
                                ctx_tail_is_sram[i] <= wsram;
                            end
                            ctx_tail_off[i] <= woff + 1;
                            ctx_tiles[i]    <= ctx_tiles[i] + 1;
                        end
                    end
                    if (need_new_pg)
                        nxt_open_ts = nxt_open_ts + 7;
                    else
                        nxt_open_ts = nxt_open_ts - 1;
                    inc_write = 1;
                end
            end else begin
                in_beat_q.deq;
            end
        end else if (rg_ooo_tail_drop_en && rg_can_rewind
                     && (rg_in_order_demand || rg_reg_mode_pressure)
                     && rg_vsc_status.local_sram_below_reserve
                     && (!rg_fifo_reservations || rg_shared_write == rg_shared_reserved)
                     && !in_beat_q.notEmpty
                     && !ooo_dropped_q.notEmpty
                     && drop_free_q.notFull
                     && isValid(rg_vic_idx)) begin
            FifoCtxIdx vc = fromMaybe(0, rg_vic_idx);
            UInt#(32) vc_tiles = selCtxTiles(readVReg(ctx_tiles), vc);
            Bool vic_still_ok = ctx_valid[vc][1]
                && (rg_ooo_victim_sid == tagged Valid ctx_sid[vc])
                && (!isValid(rg_output_owner) || vc != rg_active_read_ctx)
                && ctx_has_page[vc] && (vc_tiles > 0);

            if (vic_still_ok) begin
                PageHandle wpage    = selCtxPage(readVReg(ctx_tail_page), vc);
                Bool wsram          = ctx_tail_is_sram[vc];
                UInt#(16) drop_t    = (ctx_tail_off[vc] == 0) ? 8 : unpack(zeroExtend(ctx_tail_off[vc]));
                Bool only_page      = (vc_tiles <= zeroExtend(drop_t));
                UInt#(16) v_spilled = ctx_q_spilled[vc];
                UInt#(11) v_qcnt    = ctx_q_cnt[vc];

                IoSlabId cur_ts = ctx_tail_slab[vc];
                UInt#(4) cur_ti = ctx_tail_idx[vc];
                IoSlabSlot prev_q_slot = (cur_ti > 0)
                    ? { cur_ts, pack(cur_ti - 1) }
                    : { slab_prev[cur_ts], 4'd15 };
                let {q_prev_pg,    q_prev_sr}    = q_data_rf.sub(prev_q_slot);
                Bit#(7) s7                       = truncate(pack(wpage.vp));
                let {sram_prev_pg, sram_prev_sr} = ooo_prev_sram.sub(s7);
                Bit#(5) uidx                     = pack(v_spilled - 1)[4:0];
                let {undo_prev_pg, undo_prev_sr} = ctx_spill_undo_rf.sub({ vc, uidx });

                Bool can_rewind_pg = only_page
                                  || (v_spilled == 0 && v_qcnt != 0)
                                  || (v_spilled > 0 && (wsram || ctx_undo_cnt[vc] > 0));

                if (can_rewind_pg) begin
                    if (!ctx_closed[vc] && ctx_tail_off[vc] != 0) begin
                        UInt#(8) rem_ts = 8 - unpack(zeroExtend(ctx_tail_off[vc]));
                        nxt_open_ts = nxt_open_ts - rem_ts;
                        rw_lost_tail_slots.wset(rem_ts);
                    end

                    PageHandle prev_pg = unpack(0);
                    Bool       prev_sr = False;
                    if (!only_page) begin
                        if (v_spilled == 0) begin
                            if (v_qcnt == 1) begin
                                prev_pg = selCtxPage(readVReg(ctx_head_page), vc);
                                prev_sr = ctx_head_is_sram[vc];
                            end else begin
                                prev_pg = q_prev_pg;
                                prev_sr = q_prev_sr;
                            end
                        end else if (wsram) begin
                            prev_pg = sram_prev_pg;
                            prev_sr = sram_prev_sr;
                        end else begin
                            prev_pg = undo_prev_pg;
                            prev_sr = undo_prev_sr;
                        end
                    end

                    rw_q_drop_pop.wset(tuple2(vc, only_page));
                    drop_free_q.enq(wpage);
                    ooo_dropped_q.enq(tuple2(ctx_sid[vc], drop_t));
                    rw_drop_release.wset(drop_t);
                    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                        if (vc == fromInteger(i)) begin
                            if (only_page) begin
                                ctx_has_page[i]     <= False;
                                ctx_tiles[i]        <= 0;
                                ctx_head_is_sram[i] <= False;
                                ctx_tail_is_sram[i] <= False;
                            end else begin
                                ctx_tail_page[i]    <= prev_pg;
                                ctx_tail_is_sram[i] <= prev_sr;
                                ctx_tiles[i]        <= ctx_tiles[i] - zeroExtend(drop_t);
                            end
                            ctx_tail_off[i] <= 0;
                            ctx_closed[i]   <= False;
                        end
                    end
                end
            end
        end

        rg_open_tail_slots <= nxt_open_ts;
        if (do_lseal_enq)
            vsc_lseal_q.enq(lseal_bits);
        if (inc_write != 0)
            rg_shared_write <= rg_shared_write + inc_write;
    endrule

    // ========================================================================
    // Rule 3: Output Config, Read Issue (Tagless Deque + Refill) & Retire
    // ========================================================================
    rule step_read_and_retire (isValid(rw_cfg_output.wget)
                               || page_free_after_rel_q.notEmpty
                               || vsc_ftr_rsp_q.notEmpty
                               || isValid(rg_output_owner));
        Bool do_ret_free  = False;
        PageHandle ret_free_pg = ?;
        Bool do_pfrel_enq = False;
        Tuple2#(UInt#(32), PageHandle) pfrel_val = ?;

        if (rw_cfg_output.wget matches tagged Valid {.owner, .replay}) begin
            if (vsc_ftr_rsp_q.notEmpty)
                vsc_ftr_rsp_q.deq;
            Bit#(MAX_FIFO_CONTEXTS) vm0 = 0;
            for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1)
                vm0[i] = pack(ctx_valid[i][0]);
            let {found, rx, .*, .*} = findCtxAndFreeHelper(vm0, readVReg(ctx_sid), owner.sid);
            if (found) begin
                rg_active_read_ctx  <= rx;
                rg_read_page        <= selCtxPage(readVReg(ctx_head_page), rx);
                rg_read_off         <= 0;
                rg_read_page_loaded <= False;
                rg_read_need_next   <= False;
                rg_fetched_next     <= tagged Invalid;
                rg_ftr_wait         <= False;
                rg_chain_inflight   <= False;
                rg_read_issued      <= 0;
                rg_read_released[1] <= 0;
                rg_output_owner     <= tagged Valid owner;
                rg_fifo_replay      <= replay;
            end
        end else begin
            FifoCtxIdx rctx    = rg_active_read_ctx;
            PageHandle cur_pg  = rg_read_page_loaded ? rg_read_page : selCtxPage(readVReg(ctx_head_page), rctx);
            Maybe#(PageHandle) eff_fetched_next = rg_fetched_next;
            Bool eff_ftr_wait  = rg_ftr_wait;

            if (vsc_ftr_rsp_q.notEmpty) begin
                PageFooterRsp frsp = unpack(vsc_ftr_rsp_q.first);
                vsc_ftr_rsp_q.deq;
                eff_ftr_wait = False;
                if (isValid(rg_output_owner) && !pw_ack_end_beat
                    && frsp.page == cur_pg && frsp.footer.has_link) begin
                    eff_fetched_next = tagged Valid frsp.footer.next_ref;
                end
            end

            // 1. Drain completed full-page frees once their 8th beat has retired
            if (page_free_after_rel_q.notEmpty && ret_free_q.notFull) begin
                let {rel_thresh, old_pg} = page_free_after_rel_q.first;
                if (rg_read_released[1] >= rel_thresh) begin
                    page_free_after_rel_q.deq;
                    do_ret_free = True;
                    ret_free_pg = old_pg;
                end
            end

            // 2. EndToken beat acknowledged -> free partial tail page (if any) & close output
            if (pw_ack_end_beat && isValid(rg_output_owner)) begin
                if (!do_ret_free && ctx_has_page[rctx] && (ctx_tail_off[rctx] != 0)) begin
                    do_ret_free = True;
                    ret_free_pg = selCtxPage(readVReg(ctx_tail_page), rctx);
                end
                rw_q_read_close.wset(rctx);
                for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                    if (rctx == fromInteger(i))
                        ctx_valid[i][0] <= False;
                end
                rg_output_owner <= tagged Invalid;
                rg_fifo_replay  <= False;
                eff_fetched_next = tagged Invalid;
                eff_ftr_wait     = False;
            end else if (isValid(rg_output_owner)) begin
                // 3. Issue ordered CH_IO reads & pop cross-page transitions from tagless deque
                UInt#(32) rctx_tiles = selCtxTiles(readVReg(ctx_tiles), rctx);
                Bool q_has_next      = (ctx_q_cnt[rctx] != 0);
                let {q_nxt_pg, .*}   = q_data_rf.sub({ ctx_head_slab[rctx], pack(ctx_head_idx[rctx]) });
                Bool has_nxt_pg      = q_has_next || isValid(eff_fetched_next);
                PageHandle nxt_pg    = q_has_next ? q_nxt_pg : fromMaybe(unpack(0), eff_fetched_next);

                if (vsc_chain_done_q.notEmpty) begin
                    let {served, last_pg, m_nxt_pg} = vsc_chain_done_q.first;
                    vsc_chain_done_q.deq;
                    UInt#(32) nxt_issued = rg_read_issued + zeroExtend(served);
                    rg_read_issued    <= nxt_issued;
                    rg_chain_inflight <= False;
                    eff_fetched_next   = tagged Invalid;
                    eff_ftr_wait       = False;
                    if (m_nxt_pg matches tagged Valid .np) begin
                        rg_read_page      <= np;
                        rg_read_off       <= 0;
                        rg_read_need_next <= False;
                    end else begin
                        rg_read_page      <= last_pg;
                        rg_read_off       <= 7;
                        rg_read_need_next <= True;
                    end
                end else if (rg_chain_inflight) begin
                    // Waiting for donor-side chained burst final beat
                end else if (rg_read_need_next) begin
                    if (rg_read_issued < rctx_tiles) begin
                        if (has_nxt_pg && page_free_after_rel_q.notFull) begin
                            do_pfrel_enq      = True;
                            pfrel_val         = tuple2(rg_read_issued, cur_pg);
                            if (q_has_next)
                                rw_q_read_pop.wset(rctx);
                            rg_read_page      <= nxt_pg;
                            rg_read_off       <= 0;
                            rg_read_need_next <= False;
                            eff_fetched_next   = tagged Invalid;
                            eff_ftr_wait       = False;
                        end else if (!has_nxt_pg && !eff_ftr_wait && vsc_ftr_req_q.notFull) begin
                            vsc_ftr_req_q.enq(cur_pg);
                            eff_ftr_wait = True;
                        end
                    end else if (ctx_closed[rctx] && page_free_after_rel_q.notFull) begin
                        do_pfrel_enq      = True;
                        pfrel_val         = tuple2(rg_read_issued, cur_pg);
                        rg_read_need_next <= False;
                        eff_fetched_next   = tagged Invalid;
                        eff_ftr_wait       = False;
                    end
                end else if ((rg_read_issued < rctx_tiles)
                             && (rg_read_off == 0)
                             && !isLocalPageHandle(cur_pg, rg_ox, rg_oy)
                             && !has_nxt_pg
                             && (ctx_closed[rctx] ? ((rctx_tiles - rg_read_issued) >= 8)
                                                  : (rctx_tiles >= rg_read_issued + 16))) begin
                    // Spilled remote overflow (> 1,024 queued pages): donor-side chained burst read
                    UInt#(32) safe_rem = ctx_closed[rctx]
                                       ? (rctx_tiles - rg_read_issued)
                                       : (rctx_tiles - rg_read_issued - 8);
                    UInt#(32) in_fl    = rg_read_issued - rg_read_released[1];
                    UInt#(32) free_rob = (in_fl < 32) ? (32 - in_fl) : 0;
                    if (vsc_chain_rd_req_q.notFull
                        && !vsc_rd_req_q.notEmpty
                        && (free_rob >= 24 || (free_rob >= 16 && safe_rem < 24) || (free_rob >= 8 && safe_rem < 16))) begin
                        UInt#(32) pages_n = min(4, min(safe_rem >> 3, free_rob >> 3));
                        UInt#(2)  pm1     = truncate(pages_n - 1);
                        vsc_chain_rd_req_q.enq(tuple3(cur_pg, pm1, True));
                        rg_read_page        <= cur_pg;
                        rg_read_page_loaded <= True;
                        rg_chain_inflight   <= True;
                    end
                end else if ((rg_read_issued < rctx_tiles)
                             && ((rg_read_issued - rg_read_released[1]) < 32)
                             && vsc_rd_req_q.notFull) begin
                    vsc_rd_req_q.enq(tuple2(PageSlotId { page: cur_pg, offset: rg_read_off }, False));
                    rg_read_page_loaded <= True;
                    rg_read_issued      <= rg_read_issued + 1;

                    // Early local footer prefetch when spilled (> 1,024 pages) for 0-bubble page hop
                    if (rg_read_off < 7 && !has_nxt_pg && !eff_ftr_wait
                        && isLocalPageHandle(cur_pg, rg_ox, rg_oy) && vsc_ftr_req_q.notFull) begin
                        UInt#(32) cur_pg_end = (rg_read_issued - zeroExtend(unpack(rg_read_off))) + 8;
                        if (rctx_tiles >= cur_pg_end + 8) begin
                            vsc_ftr_req_q.enq(cur_pg);
                            eff_ftr_wait = True;
                        end
                    end

                    if (rg_read_off == 7) begin
                        if ((rg_read_issued + 1 < rctx_tiles) && has_nxt_pg && page_free_after_rel_q.notFull) begin
                            do_pfrel_enq      = True;
                            pfrel_val         = tuple2(rg_read_issued + 1, cur_pg);
                            if (q_has_next)
                                rw_q_read_pop.wset(rctx);
                            rg_read_page      <= nxt_pg;
                            rg_read_off       <= 0;
                            rg_read_need_next <= False;
                            eff_fetched_next   = tagged Invalid;
                            eff_ftr_wait       = False;
                        end else begin
                            rg_read_page      <= cur_pg;
                            rg_read_need_next <= True;
                        end
                    end else begin
                        rg_read_page <= cur_pg;
                        rg_read_off  <= rg_read_off + 1;
                    end
                end
            end

            rg_fetched_next <= eff_fetched_next;
            rg_ftr_wait     <= eff_ftr_wait;
        end

        if (do_pfrel_enq)
            page_free_after_rel_q.enq(pfrel_val);
        if (do_ret_free)
            ret_free_q.enq(ret_free_pg);
    endrule

    // ========================================================================
    // Rule 4: Unified Page-Free Funnel to VirtualSpillClient
    // ========================================================================
    rule step_page_frees (vsc_free_q.notFull && (drop_free_q.notEmpty || ret_free_q.notEmpty));
        if (drop_free_q.notEmpty) begin
            vsc_free_q.enq(drop_free_q.first);
            drop_free_q.deq;
        end else begin
            vsc_free_q.enq(ret_free_q.first);
            ret_free_q.deq;
        end
    endrule

    // ========================================================================
    // Rule 5: Canonical Reservation & Release Counter Reconciliation
    // ========================================================================
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_counters (pw_reserve_frame || pw_ack_data_beat || pw_page_leased
                         || isValid(rw_drop_release.wget) || isValid(rw_lost_tail_slots.wget)
                         || isValid(rg_ooo_victim_sid) || isValid(rg_vic_idx));
        if (pw_reserve_frame) begin
            rg_shared_reserved <= rg_shared_reserved + 1;
            rg_never_reserved  <= False;
        end

        UInt#(32) rel_inc = (pw_ack_data_beat ? 1 : 0)
                          + zeroExtend(fromMaybe(0, rw_drop_release.wget));
        if (rel_inc != 0)
            rg_shared_release <= rg_shared_release + rel_inc;

        UInt#(24) b_add = pw_page_leased ? 8 : 0;
        UInt#(24) b_sub = (pw_reserve_frame ? 1 : 0)
                        + zeroExtend(fromMaybe(0, rw_lost_tail_slots.wget));
        UInt#(24) b_tmp = rg_backed_rem + b_add;
        UInt#(24) nxt_backed = (b_tmp > b_sub) ? (b_tmp - b_sub) : 0;

        UInt#(24) r_add = truncate(rel_inc);
        UInt#(24) r_sub = pw_reserve_frame ? 1 : 0;
        UInt#(24) max_e = fromInteger(valueOf(FIFO_MAX_ENTRIES));
        UInt#(24) r_tmp = rg_room_rem + r_add;
        UInt#(24) r_dec = (r_tmp > r_sub) ? (r_tmp - r_sub) : 0;
        UInt#(24) nxt_room = (r_dec > max_e) ? max_e : r_dec;

        rg_backed_rem  <= nxt_backed;
        rg_room_rem    <= nxt_room;
        rg_can_reserve <= (nxt_backed != 0) && (nxt_room != 0);

        Bit#(MAX_FIFO_CONTEXTS) vm2 = 0;
        Bit#(MAX_FIFO_CONTEXTS) hpm = 0;
        for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
            vm2[i] = pack(ctx_valid[i][2]);
            hpm[i] = pack(ctx_has_page[i]);
        end
        rg_vic_idx <= findVictimCtxHelper(
            vm2, hpm, readVReg(ctx_sid), readVReg(ctx_tiles),
            rg_ooo_victim_sid, isValid(rg_output_owner), rg_active_read_ctx
        );
    endrule

    // ========================================================================
    // Interface Definitions
    // ========================================================================
    method Action set_prefetch_reserve_cfg(PrefetchReserveCfgBits cfg_bits);
        rg_ext_reserve_cfg <= unpack(cfg_bits);
    endmethod

    method Action set_regular_mode_pressure(Bool active_mode_demand);
        rg_reg_mode_pressure <= active_mode_demand;
    endmethod

    method Action set_spill_origin(PMUCoord ox, PMUCoord oy);
        rg_ox <= ox;
        rg_oy <= oy;
    endmethod

    interface PMUFifoContextIfc fifo_context;
        method Action enable_reservations() if (rg_never_reserved && rg_shared_closed);
            rg_fifo_reservations <= True;
        endmethod

        method Action reservation_demand(Bool needed);
            rg_fifo_res_demand <= needed;
        endmethod

        method UInt#(32) available() = calcAvailableSlots();

        method Action reserve() if (rg_fifo_reservations && rg_can_reserve);
            pw_reserve_frame.send();
        endmethod

        method Action configure_input(GlobalPortID owner)
                if (!in_beat_q.notEmpty);
            rw_cfg_input.wset(owner);
        endmethod

        method Bool can_configure_input(StreamID sid) =
            !in_beat_q.notEmpty && canConfigureInput(sid);

        method Action configure_output(GlobalPortID owner, Bool replay)
                if (!isValid(rg_output_owner));
            rw_cfg_output.wset(tuple2(owner, replay));
        endmethod

        method Bool input_closed() = rg_shared_closed;
        method Bool output_closed() = !isValid(rg_output_owner);
        method Maybe#(StreamID) input_owner() = isValid(rg_input_owner)
            ? tagged Valid fromMaybe(?, rg_input_owner).sid
            : tagged Invalid;

        method UInt#(32) occupied_and_reserved() = calcOccupiedAndReserved();

        method UInt#(32) output_released() = isValid(rg_output_owner) ? rg_read_released[0] : 0;

        method Action set_ooo_tail_drop(Bool en);
            rg_ooo_tail_drop_en <= en;
        endmethod

        method Action in_order_demand(Bool needed);
            rg_in_order_demand <= needed;
        endmethod

        method Action set_can_rewind(Bool ok);
            rg_can_rewind <= ok;
        endmethod

        method Action ooo_victim(Maybe#(StreamID) victim_sid);
            rg_ooo_victim_sid <= victim_sid;
        endmethod

        method ActionValue#(Tuple2#(StreamID, UInt#(16))) drop_ooo_tail_page() if (ooo_dropped_q.notEmpty);
            let d = ooo_dropped_q.first;
            ooo_dropped_q.deq;
            return d;
        endmethod

        method UInt#(32) pages_allocated() = rg_pages_allocated;
        method Bool ooo_drop_pending() = ooo_dropped_q.notEmpty;
    endinterface

    method Bool can_put_fifo_beat() = !rg_shared_closed && in_beat_q.notFull;
    method Action put_fifo_beat(ChannelMessageBits cm_bits)
            if (!rg_shared_closed && in_beat_q.notFull);
        in_beat_q.enq(cm_bits);
    endmethod

    method Bool ch_io_has_beat();
        return isValid(rg_output_owner)
            && (vsc_ord_rsp_q.notEmpty
                || (fifo_at_end && (page_free_after_rel_q.notEmpty == False) && ret_free_q.notFull));
    endmethod

    method Tuple3#(GlobalPortID, Bool, PMUTaggedTileBits) ch_io_peek_beat();
        GlobalPortID owner = fromMaybe(?, rg_output_owner);
        Bool is_end = !vsc_ord_rsp_q.notEmpty;
        PMUTaggedTileBits tbits = vsc_ord_rsp_q.notEmpty ? vsc_ord_rsp_q.first : 0;
        return tuple3(owner, is_end, tbits);
    endmethod

    method Action ch_io_ack_beat();
        if (isValid(rg_output_owner)) begin
            if (vsc_ord_rsp_q.notEmpty) begin
                vsc_ord_rsp_q.deq;
                rg_read_released[0] <= rg_read_released[0] + 1;
                pw_ack_data_beat.send();
            end else if (ret_free_q.notFull) begin
                pw_ack_end_beat.send();
            end
        end
    endmethod

    method Bool fifo_replay_active() = rg_fifo_replay && isValid(rg_output_owner);

    method Bit#(2) offchip_read_occ_tier();
        return calcOccTierHelper(calcOccupiedAndReserved());
    endmethod

    interface VSCIOClientPortIfc to_vsc_io;
        method Action put_io_status(VSCIOStatusSnapBits snap_bits);
            rg_vsc_status <= unpack(snap_bits);
        endmethod

        method VSCIOControlSnapBits io_ctrl_out();
            UInt#(8) eff_res_sets = rg_fifo_reservations
                ? rg_ext_reserve_cfg.local_sram_reserve_sets : 0;
            UInt#(16) k_sideband = (rg_ext_reserve_cfg.reserve_k_tiles & ~16'd1)
                                 | (rg_reg_mode_pressure ? 16'd1 : 16'd0);
            PrefetchReserveCfg out_rcfg = PrefetchReserveCfg {
                override_en:             rg_ext_reserve_cfg.override_en,
                reserve_k_tiles:         k_sideband,
                local_sram_reserve_sets: eff_res_sets
            };
            Bool want_res = rg_fifo_reservations
                ? (rg_fifo_res_demand && (rg_ready_cnt[0] < 16))
                : (!rg_shared_closed && (rg_ready_cnt[0] < 2));
            Bool spec_ooo = !rg_in_order_demand && isValid(rg_ooo_victim_sid);
            return pack(VSCIOControlSnap {
                reserve_cfg:            out_rcfg,
                reservation_demand:     want_res,
                in_order_demand:        rg_in_order_demand,
                speculative_ooo_active: spec_ooo
            });
        endmethod

        method Action notify_evicted_vp(Maybe#(PageHandle) ev_vp);
            if (ev_vp matches tagged Valid .pg) begin
                if (evicted_vp_q.notFull)
                    evicted_vp_q.enq(pg);
            end
        endmethod

        method Bool can_accept_leased_io_page() = (rg_ready_cnt[1] < 16);
        method Action put_leased_io_page(Tuple2#(PageHandle, Bool) leased) if (rg_ready_cnt[1] < 16);
            for (Integer i = 0; i < 16; i = i + 1) begin
                if (rg_ready_tail == fromInteger(i))
                    ready_pages_buf[i] <= leased;
            end
            rg_ready_tail      <= rg_ready_tail + 1;
            rg_ready_cnt[1]    <= rg_ready_cnt[1] + 1;
            rg_pages_allocated <= rg_pages_allocated + 1;
            pw_page_leased.send();
        endmethod

        interface free_vp_req         = oooFifofToGet(vsc_free_q);
        method Bool has_io_write()    = vsc_wr_q.notEmpty;
        method VSCIOWriteReqBits peek_io_write() = vsc_wr_q.first;
        method Action ack_io_write() if (vsc_wr_q.notEmpty);
            vsc_wr_q.deq;
        endmethod

        method Bool has_io_link_seal() = vsc_lseal_q.notEmpty;
        method VSCIOLinkSealReqBits peek_io_link_seal() = vsc_lseal_q.first;
        method Action ack_io_link_seal() if (vsc_lseal_q.notEmpty);
            vsc_lseal_q.deq;
        endmethod

        interface footer_prefetch_req = oooFifofToGet(vsc_ftr_req_q);
        method Bool can_put_io_footer_rsp() = vsc_ftr_rsp_q.notFull;
        method Action put_io_footer_rsp(PageFooterRspBits rsp_bits) if (vsc_ftr_rsp_q.notFull);
            vsc_ftr_rsp_q.enq(rsp_bits);
        endmethod

        method Bool has_io_rd_req() = vsc_rd_req_q.notEmpty;
        method Tuple2#(PageSlotId, Bool) peek_io_rd_req() = vsc_rd_req_q.first;
        method Action ack_io_rd_req() if (vsc_rd_req_q.notEmpty);
            vsc_rd_req_q.deq;
        endmethod

        method Bool has_io_chain_rd_req() = vsc_chain_rd_req_q.notEmpty;
        method Tuple3#(PageHandle, UInt#(2), Bool) peek_io_chain_rd_req() = vsc_chain_rd_req_q.first;
        method Action ack_io_chain_rd_req() if (vsc_chain_rd_req_q.notEmpty);
            vsc_chain_rd_req_q.deq;
        endmethod

        method Bool can_put_io_chain_done() = vsc_chain_done_q.notFull;
        method Action put_io_chain_done(Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle)) done_info) if (vsc_chain_done_q.notFull);
            vsc_chain_done_q.enq(done_info);
        endmethod

        method Bool can_put_ordered_io_resp() = vsc_ord_rsp_q.notFull;
        method Action put_ordered_io_resp(PMUTaggedTileBits tile_bits) if (vsc_ord_rsp_q.notFull);
            vsc_ord_rsp_q.enq(tile_bits);
        endmethod
    endinterface

endmodule

endpackage
