package PMUOoOPrefetchAG;

// ============================================================================
// mkOoOPrefetchAG -- Module 9 of the Modular Multi-Hop PMU Architecture
// (Reset Domain B: Persistent Across Mode Reconfigurations)
//
// Responsibilities:
//   1. Persistent 16-context unbounded out-of-order IO prefetch & FIFO context
//      manager implementing PMUFifoContextIfc, replay signaling, and occ_tier
//      (0 artificial 8,192-tile FIFO_MAX_ENTRIES clamp; flow-controlled purely
//      by physical local + multi-hop neighbor SRAM pages).
//   2. 16-entry ready_pages ring (128-tile multi-hop lease cushion) counted
//      monotonically in pages_allocated() for exact Total (K=0) & Total - K
//      tile quotas with Reconfigurable_IO_3META_PMU.
//   3. Fixed O(1) 1,024-Node Tagless Doubly-Linked "Barbell Deque" shared
//      dynamically across all 16 contexts (0 hash functions, 0 tags, 0 cache
//      ways, 0 conflict misses, 0 boot init cycles):
//        [Head Window (h nodes)] .. (Donor Footers: mid_cnt) .. [Tail Window (t nodes)]
//      - Streams <= 896 pages reside 100% in Head Window (0 Donor footer reqs).
//      - Unbounded mega-streams (> 1,024 pages) pin early pages in Head Window,
//        slide Tail Window in-place in O(1), piggyback prev_ref in-band on
//        Tile 0 (0 extra NoC bits/packets), refill Head Window in background via
//        4-page Client->Donor->Client forward batches (Drain-II ~ 1.01..1.03),
//        splice Tail Window onto Head Window in O(1) when mid_cnt == 0, and
//        support unbounded reactive OoO tail-drop rewind via 4-page backward
//        Client->Donor->Client bank_prev_rf batches (0 d2d relay).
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
typedef Bit#(10) BarbellNodeId;

function Get#(t) oooFifofToGet(FIFOF#(t) f) provisos (Bits#(t, wt));
    return interface Get;
        method ActionValue#(t) get() if (f.notEmpty);
            f.deq;
            return f.first;
        endmethod
    endinterface;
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
function Maybe#(FifoCtxIdx) findSpliceCtxHelper(
        Bit#(MAX_FIFO_CONTEXTS) valid_mask,
        Bit#(MAX_FIFO_CONTEXTS) closed_mask,
        Vector#(MAX_FIFO_CONTEXTS, UInt#(11)) hcnt_v,
        Vector#(MAX_FIFO_CONTEXTS, UInt#(24)) mid_v,
        Vector#(MAX_FIFO_CONTEXTS, UInt#(11)) tcnt_v,
        Bool out_active,
        FifoCtxIdx rctx);
    Bool found    = False;
    FifoCtxIdx sx = 0;
    if (out_active && valid_mask[rctx] == 1'b1
        && (closed_mask[rctx] == 1'b1 || hcnt_v[rctx] < 512)
        && mid_v[rctx] == 0 && tcnt_v[rctx] != 0) begin
        found = True;
        sx    = rctx;
    end else begin
        for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
            if (!found && valid_mask[i] == 1'b1 && closed_mask[i] == 1'b1
                && mid_v[i] == 0 && tcnt_v[i] != 0) begin
                found = True;
                sx    = fromInteger(i);
            end
        end
    end
    return found ? tagged Valid sx : tagged Invalid;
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
    // Fixed O(1) 1,024-Node Tagless Doubly-Linked Barbell Deque Pool
    //   - 0 hash functions, 0 tags, 0 cache ways, 0 boot init cycles!
    //   - Single writer rule `canon_barbell` owns 100% of RegFile .upd ports.
    // ------------------------------------------------------------------------
    RegFile#(BarbellNodeId, PageHandle)    node_data_rf <- mkRegFileFull;
    RegFile#(BarbellNodeId, BarbellNodeId) node_next_rf <- mkRegFileFull;
    RegFile#(BarbellNodeId, BarbellNodeId) node_prev_rf <- mkRegFileFull;
    RegFile#(BarbellNodeId, BarbellNodeId) free_node_rf <- mkRegFileFull;

    Reg#(UInt#(11))              rg_fn_bump    <- mkConfigReg(0); // 0..1024 bump init
    Reg#(BarbellNodeId)          rg_fn_head    <- mkConfigReg(0);
    Reg#(BarbellNodeId)          rg_fn_tail    <- mkConfigReg(0);
    Reg#(UInt#(11))              rg_fn_qcnt    <- mkConfigReg(0); // 0..1024 recycled nodes
    Reg#(Maybe#(BarbellNodeId))  rg_defer_free <- mkConfigReg(tagged Invalid);

    UInt#(11) avail_free_nodes = (1024 - rg_fn_bump) + rg_fn_qcnt;

    // Per-context Barbell Windows: [Head Window (h)] .. mid_cnt .. [Tail Window (t)]
    Vector#(MAX_FIFO_CONTEXTS, Reg#(BarbellNodeId)) ctx_h_front <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(BarbellNodeId)) ctx_h_back  <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(11)))     ctx_h_cnt   <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(24)))     ctx_mid_cnt <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(BarbellNodeId)) ctx_t_front <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(BarbellNodeId)) ctx_t_back  <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(11)))     ctx_t_cnt   <- replicateM(mkConfigReg(0));

    // Background 4-page forward/backward Barbell refill walker & staging buffer
    Reg#(Bool)                   rg_fb_inflight   <- mkConfigReg(False);
    Reg#(FifoCtxIdx)             rg_fb_ctx        <- mkConfigReg(0);
    Reg#(Bool)                   rg_fb_is_bwd     <- mkConfigReg(False);
    Reg#(PageHandle)             rg_fb_anchor     <- mkConfigReg(unpack(0));
    Reg#(Bool)                   rg_fb_rr         <- mkConfigReg(False);

    Reg#(UInt#(3))               rg_fb_pend_cnt   <- mkConfigReg(0);
    Reg#(UInt#(2))               rg_fb_pend_idx   <- mkConfigReg(0);
    Reg#(FifoCtxIdx)             rg_fb_pend_ctx   <- mkConfigReg(0);
    Reg#(Bool)                   rg_fb_pend_bwd   <- mkConfigReg(False);
    Reg#(Vector#(4, PageHandle)) rg_fb_pend_links <- mkConfigReg(replicate(unpack(0)));

    // Disjoint rule -> canon_barbell command wires (100% CF between ingest, walker & read!)
    RWire#(FifoCtxIdx)                          rw_bb_init_ctx   <- mkRWire;
    RWire#(Tuple2#(FifoCtxIdx, PageHandle))     rw_bb_push       <- mkRWire;
    RWire#(Tuple2#(FifoCtxIdx, Bool))           rw_bb_drop_pop   <- mkRWire;
    RWire#(FifoCtxIdx)                          rw_bb_read_pop   <- mkRWire;
    RWire#(FifoCtxIdx)                          rw_bb_read_close <- mkRWire;
    RWire#(Tuple3#(FifoCtxIdx, Bool, IoFooterBatchRsp)) rw_bb_fb_load <- mkRWire;

    // ------------------------------------------------------------------------
    // 16 Persistent OoO Contexts
    // ------------------------------------------------------------------------
    Vector#(MAX_FIFO_CONTEXTS, Array#(Reg#(Bool))) ctx_valid     <- replicateM(mkCReg(3, False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(StreamID))     ctx_sid       <- replicateM(mkConfigReg(unpack(0)));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(PageHandle))   ctx_head_page <- replicateM(mkConfigReg(unpack(0)));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(PageHandle))   ctx_tail_page <- replicateM(mkConfigReg(unpack(0)));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(FrameOffset))  ctx_tail_off  <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(UInt#(32)))    ctx_tiles     <- replicateM(mkConfigReg(0));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))         ctx_has_page  <- replicateM(mkConfigReg(False));
    Vector#(MAX_FIFO_CONTEXTS, Reg#(Bool))         ctx_closed    <- replicateM(mkConfigReg(False));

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

    // Global reservation / write / release counters + unbounded physical-SRAM flow control
    Reg#(UInt#(32))            rg_shared_reserved  <- mkConfigReg(0);
    Reg#(UInt#(32))            rg_shared_write     <- mkConfigReg(0);
    Reg#(UInt#(32))            rg_shared_release   <- mkConfigReg(0);
    Reg#(UInt#(8))             rg_open_tail_slots  <- mkConfigReg(0);
    Reg#(UInt#(24))            rg_backed_rem       <- mkConfigReg(0);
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
    RWire#(GlobalPortID)                rw_cfg_input  <- mkRWire;
    RWire#(Tuple2#(GlobalPortID, Bool)) rw_cfg_output <- mkRWire;

    // Staging FIFOs
    FIFOF#(ChannelMessageBits)             in_beat_q             <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple2#(StreamID, UInt#(16)))   ooo_dropped_q         <- mkUGSizedFIFOF(2);
    FIFOF#(PageHandle)                     drop_free_q           <- mkUGSizedFIFOF(4);
    FIFOF#(PageHandle)                     ret_free_q            <- mkUGSizedFIFOF(8);
    FIFOF#(Tuple2#(UInt#(32), PageHandle)) page_free_after_rel_q <- mkUGSizedFIFOF(8);

    // VSCIOClientPortIfc staging queues
    FIFOF#(PageHandle)                                        vsc_free_q         <- mkUGSizedFIFOF(8);
    FIFOF#(VSCIOWriteReqBits)                                 vsc_wr_q           <- mkUGSizedFIFOF(4);
    FIFOF#(VSCIOLinkSealReqBits)                              vsc_lseal_q        <- mkUGSizedFIFOF(4);
    FIFOF#(PageHandle)                                        vsc_ftr_req_q      <- mkUGSizedFIFOF(4);
    FIFOF#(PageFooterRspBits)                                 vsc_ftr_rsp_q      <- mkUGSizedFIFOF(4);
    FIFOF#(IoFooterBatchReqBits)                              vsc_fb_req_q       <- mkUGSizedFIFOF(2);
    FIFOF#(IoFooterBatchRspBits)                              vsc_fb_rsp_q       <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple2#(PageSlotId, Bool))                         vsc_rd_req_q       <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple3#(PageHandle, UInt#(2), Bool))               vsc_chain_rd_req_q <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle))) vsc_chain_done_q   <- mkUGSizedFIFOF(2);
    FIFOF#(PMUTaggedTileBits)                                 vsc_ord_rsp_q      <- mkUGSizedFIFOF(4);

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
        return zeroExtend(rg_backed_rem);
    endfunction

    Bool fifo_at_end = isValid(rg_output_owner)
                    && !rg_chain_inflight
                    && !vsc_chain_done_q.notEmpty
                    && checkReadCtxAtEnd(readVReg(ctx_closed), readVReg(ctx_tiles), rg_active_read_ctx, rg_read_released[0])
                    && !vsc_ord_rsp_q.notEmpty;

    Bit#(MAX_FIFO_CONTEXTS) ctx_vm_snap = 0;
    Bit#(MAX_FIFO_CONTEXTS) ctx_cl_snap = 0;
    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
        ctx_vm_snap[i] = pack(ctx_valid[i][2]);
        ctx_cl_snap[i] = pack(ctx_closed[i]);
    end
    Maybe#(FifoCtxIdx) m_splice_ctx = findSpliceCtxHelper(
        ctx_vm_snap, ctx_cl_snap, readVReg(ctx_h_cnt),
        readVReg(ctx_mid_cnt), readVReg(ctx_t_cnt),
        isValid(rg_output_owner), rg_active_read_ctx
    );

    // ========================================================================
    // Rule 1: Canonical 1,024-Node Barbell Deque & Freelist Manager
    //   - Strictly 1 .upd call site per RegFile (node_data, node_next,
    //     node_prev, free_node) for O(1) fast BSC compilation & 0 conflicts!
    // ========================================================================
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_barbell (isValid(rw_bb_read_close.wget)
                        || isValid(rw_bb_init_ctx.wget)
                        || isValid(rw_bb_read_pop.wget)
                        || isValid(rw_bb_drop_pop.wget)
                        || isValid(rw_bb_push.wget)
                        || isValid(rw_bb_fb_load.wget)
                        || (rg_fb_pend_cnt != 0)
                        || isValid(rg_defer_free)
                        || (!rg_fb_inflight && isValid(m_splice_ctx)));
        Vector#(MAX_FIFO_CONTEXTS, BarbellNodeId) h_fr  = readVReg(ctx_h_front);
        Vector#(MAX_FIFO_CONTEXTS, BarbellNodeId) h_bk  = readVReg(ctx_h_back);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(11))     h_cnt = readVReg(ctx_h_cnt);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(24))     m_cnt = readVReg(ctx_mid_cnt);
        Vector#(MAX_FIFO_CONTEXTS, BarbellNodeId) t_fr  = readVReg(ctx_t_front);
        Vector#(MAX_FIFO_CONTEXTS, BarbellNodeId) t_bk  = readVReg(ctx_t_back);
        Vector#(MAX_FIFO_CONTEXTS, UInt#(11))     t_cnt = readVReg(ctx_t_cnt);

        UInt#(11)                fn_bump  = rg_fn_bump;
        BarbellNodeId            fn_head  = rg_fn_head;
        BarbellNodeId            fn_tail  = rg_fn_tail;
        UInt#(11)                fn_qcnt  = rg_fn_qcnt;
        Maybe#(BarbellNodeId)    free_0   = rg_defer_free;
        Maybe#(BarbellNodeId)    free_1   = tagged Invalid;

        UInt#(3)                 pend_cnt   = rg_fb_pend_cnt;
        UInt#(2)                 pend_idx   = rg_fb_pend_idx;
        FifoCtxIdx               pend_ctx   = rg_fb_pend_ctx;
        Bool                     pend_bwd   = rg_fb_pend_bwd;
        Vector#(4, PageHandle)   pend_links = rg_fb_pend_links;

        Bool          do_data_upd = False;
        BarbellNodeId upd_data_id = 0;
        PageHandle    upd_data_pg = unpack(0);

        Bool          do_next_upd = False;
        BarbellNodeId upd_next_id = 0;
        BarbellNodeId upd_next_v  = 0;

        Bool          do_prev_upd = False;
        BarbellNodeId upd_prev_id = 0;
        BarbellNodeId upd_prev_v  = 0;

        // 1. Reader EndToken context retirement (all pages already drained/popped)
        if (rw_bb_read_close.wget matches tagged Valid .rctx) begin
            h_cnt[rctx] = 0;
            m_cnt[rctx] = 0;
            t_cnt[rctx] = 0;
            if (pend_cnt != 0 && pend_ctx == rctx)
                pend_cnt = 0;
        end

        // 2. Fresh writer context allocation
        if (rw_bb_init_ctx.wget matches tagged Valid .zx) begin
            h_cnt[zx] = 0;
            m_cnt[zx] = 0;
            t_cnt[zx] = 0;
            if (pend_cnt != 0 && pend_ctx == zx)
                pend_cnt = 0;
        end

        // 3. Reader FIFO pop_front from Head Window (0 node_{data,next,prev} .upd!)
        if (rw_bb_read_pop.wget matches tagged Valid .pctx) begin
            if (h_cnt[pctx] != 0) begin
                BarbellNodeId old_hf = h_fr[pctx];
                BarbellNodeId nxt_hf = node_next_rf.sub(old_hf);
                h_fr[pctx]  = nxt_hf;
                h_cnt[pctx] = h_cnt[pctx] - 1;
                if (isValid(free_0)) free_1 = tagged Valid old_hf;
                else                 free_0 = tagged Valid old_hf;
            end
        end

        // 4. OoO tail-drop LIFO pop_back from Tail Window (or Head Window when m==0 && t==0)
        if (rw_bb_drop_pop.wget matches tagged Valid {.vc, .only_pg}) begin
            if (only_pg) begin
                h_cnt[vc] = 0;
                m_cnt[vc] = 0;
                t_cnt[vc] = 0;
            end else if (t_cnt[vc] != 0) begin
                BarbellNodeId old_tb = t_bk[vc];
                BarbellNodeId prv_tb = node_prev_rf.sub(old_tb);
                t_bk[vc]  = prv_tb;
                t_cnt[vc] = t_cnt[vc] - 1;
                if (isValid(free_0)) free_1 = tagged Valid old_tb;
                else                 free_0 = tagged Valid old_tb;
            end else if (m_cnt[vc] == 0 && h_cnt[vc] != 0) begin
                BarbellNodeId old_hb = h_bk[vc];
                BarbellNodeId prv_hb = node_prev_rf.sub(old_hb);
                h_bk[vc]  = prv_hb;
                h_cnt[vc] = h_cnt[vc] - 1;
                if (isValid(free_0)) free_1 = tagged Valid old_hb;
                else                 free_0 = tagged Valid old_hb;
            end
        end

        // 5. Commit at most 1 freed node to free_node_rf this cycle; defer 2nd if any
        if (free_0 matches tagged Valid .fid) begin
            free_node_rf.upd(fn_tail, fid);
            fn_tail = fn_tail + 1;
            fn_qcnt = fn_qcnt + 1;
        end
        Maybe#(BarbellNodeId) nxt_defer = isValid(free_0) ? free_1 : tagged Invalid;

        // 6. Load newly arrived 4-page footer batch into staging buffer (when pend_cnt == 0)
        if (pend_cnt == 0 &&& rw_bb_fb_load.wget matches tagged Valid {.fctx, .fbwd, .brsp}) begin
            if (brsp.count != 0) begin
                pend_cnt   = brsp.count;
                pend_idx   = 0;
                pend_ctx   = fctx;
                pend_bwd   = fbwd;
                pend_links = brsp.links;
            end
        end

        // Available free nodes after frees above
        UInt#(11) cur_avail = (1024 - fn_bump) + fn_qcnt;
        Bool can_alloc_nn   = (cur_avail != 0);
        BarbellNodeId cand_nn = (fn_bump < 1024)
            ? truncate(pack(fn_bump))
            : free_node_rf.sub(fn_head);

        // 7. Single structural insertion / in-place Tail slide / O(1) Splice
        if (rw_bb_push.wget matches tagged Valid {.wctx, .wpage}) begin
            Bool push_head = (m_cnt[wctx] == 0) && (t_cnt[wctx] == 0) && (cur_avail > 128);
            UInt#(11) t_cap = (cur_avail > 80) ? 64 : ((cur_avail > 32) ? 8 : 2);

            if (push_head && can_alloc_nn) begin
                if (fn_bump < 1024) fn_bump = fn_bump + 1;
                else begin fn_head = fn_head + 1; fn_qcnt = fn_qcnt - 1; end
                do_data_upd = True;
                upd_data_id = cand_nn;
                upd_data_pg = wpage;
                if (h_cnt[wctx] == 0) begin
                    h_fr[wctx]  = cand_nn;
                    h_bk[wctx]  = cand_nn;
                    h_cnt[wctx] = 1;
                end else begin
                    BarbellNodeId old_hb = h_bk[wctx];
                    do_next_upd = True; upd_next_id = old_hb;  upd_next_v = cand_nn;
                    do_prev_upd = True; upd_prev_id = cand_nn; upd_prev_v = old_hb;
                    h_bk[wctx]  = cand_nn;
                    h_cnt[wctx] = h_cnt[wctx] + 1;
                end
            end else if ((t_cnt[wctx] < t_cap) && can_alloc_nn) begin
                if (fn_bump < 1024) fn_bump = fn_bump + 1;
                else begin fn_head = fn_head + 1; fn_qcnt = fn_qcnt - 1; end
                do_data_upd = True;
                upd_data_id = cand_nn;
                upd_data_pg = wpage;
                if (t_cnt[wctx] == 0) begin
                    t_fr[wctx]  = cand_nn;
                    t_bk[wctx]  = cand_nn;
                    t_cnt[wctx] = 1;
                end else begin
                    BarbellNodeId old_tb = t_bk[wctx];
                    do_next_upd = True; upd_next_id = old_tb;  upd_next_v = cand_nn;
                    do_prev_upd = True; upd_prev_id = cand_nn; upd_prev_v = old_tb;
                    t_bk[wctx]  = cand_nn;
                    t_cnt[wctx] = t_cnt[wctx] + 1;
                end
            end else if (t_cnt[wctx] >= 2) begin
                // O(1) in-place Tail-Window slide: recycle oldest tail node t_fr[wctx] -> new t_bk[wctx]!
                BarbellNodeId old_tf = t_fr[wctx];
                BarbellNodeId new_tf = node_next_rf.sub(old_tf);
                BarbellNodeId old_tb = t_bk[wctx];
                do_data_upd = True; upd_data_id = old_tf; upd_data_pg = wpage;
                do_next_upd = True; upd_next_id = old_tb; upd_next_v  = old_tf;
                do_prev_upd = True; upd_prev_id = old_tf; upd_prev_v  = old_tb;
                t_fr[wctx]  = new_tf;
                t_bk[wctx]  = old_tf;
                m_cnt[wctx] = m_cnt[wctx] + 1;
            end else if (t_cnt[wctx] == 1) begin
                BarbellNodeId only_tf = t_fr[wctx];
                do_data_upd = True; upd_data_id = only_tf; upd_data_pg = wpage;
                m_cnt[wctx] = m_cnt[wctx] + 1;
            end
        end else if (pend_cnt != 0 && can_alloc_nn) begin
            if (!ctx_valid[pend_ctx][2] || m_cnt[pend_ctx] == 0
                || (pend_bwd && t_cnt[pend_ctx] == 0)) begin
                pend_cnt = 0;
            end else begin
                if (fn_bump < 1024) fn_bump = fn_bump + 1;
                else begin fn_head = fn_head + 1; fn_qcnt = fn_qcnt - 1; end
                PageHandle lpg = pend_links[pend_idx];
                do_data_upd = True;
                upd_data_id = cand_nn;
                upd_data_pg = lpg;
                if (!pend_bwd) begin
                    // Forward refill: append lpg to Head Window h_bk[pend_ctx]
                    if (h_cnt[pend_ctx] == 0) begin
                        h_fr[pend_ctx]  = cand_nn;
                        h_bk[pend_ctx]  = cand_nn;
                        h_cnt[pend_ctx] = 1;
                    end else begin
                        BarbellNodeId old_hb = h_bk[pend_ctx];
                        do_next_upd = True; upd_next_id = old_hb;  upd_next_v = cand_nn;
                        do_prev_upd = True; upd_prev_id = cand_nn; upd_prev_v = old_hb;
                        h_bk[pend_ctx]  = cand_nn;
                        h_cnt[pend_ctx] = h_cnt[pend_ctx] + 1;
                    end
                end else begin
                    // Backward refill: prepend lpg to Tail Window t_fr[pend_ctx]
                    if (t_cnt[pend_ctx] == 0) begin
                        t_fr[pend_ctx]  = cand_nn;
                        t_bk[pend_ctx]  = cand_nn;
                        t_cnt[pend_ctx] = 1;
                    end else begin
                        BarbellNodeId old_tf = t_fr[pend_ctx];
                        do_next_upd = True; upd_next_id = cand_nn; upd_next_v = old_tf;
                        do_prev_upd = True; upd_prev_id = old_tf;  upd_prev_v = cand_nn;
                        t_fr[pend_ctx]  = cand_nn;
                        t_cnt[pend_ctx] = t_cnt[pend_ctx] + 1;
                    end
                end
                m_cnt[pend_ctx] = m_cnt[pend_ctx] - 1;
                if (pend_cnt == 1 || m_cnt[pend_ctx] == 0) begin
                    pend_cnt = 0;
                    pend_idx = 0;
                end else begin
                    pend_cnt = pend_cnt - 1;
                    pend_idx = pend_idx + 1;
                end
            end
        end else if (!rg_fb_inflight && pend_cnt == 0
                     &&& m_splice_ctx matches tagged Valid .sctx) begin
            // O(1) Splice: mid_cnt[sctx] == 0 && t_cnt[sctx] > 0 -> merge Tail onto Head Window!
            if (m_cnt[sctx] == 0 && t_cnt[sctx] != 0) begin
                if (h_cnt[sctx] == 0) begin
                    h_fr[sctx]  = t_fr[sctx];
                    h_bk[sctx]  = t_bk[sctx];
                    h_cnt[sctx] = t_cnt[sctx];
                    t_cnt[sctx] = 0;
                end else begin
                    BarbellNodeId old_hb = h_bk[sctx];
                    BarbellNodeId old_tf = t_fr[sctx];
                    do_next_upd = True; upd_next_id = old_hb; upd_next_v = old_tf;
                    do_prev_upd = True; upd_prev_id = old_tf; upd_prev_v = old_hb;
                    h_bk[sctx]  = t_bk[sctx];
                    h_cnt[sctx] = h_cnt[sctx] + t_cnt[sctx];
                    t_cnt[sctx] = 0;
                end
            end
        end

        if (do_data_upd) node_data_rf.upd(upd_data_id, upd_data_pg);
        if (do_next_upd) node_next_rf.upd(upd_next_id, upd_next_v);
        if (do_prev_upd) node_prev_rf.upd(upd_prev_id, upd_prev_v);

        rg_fn_bump       <= fn_bump;
        rg_fn_head       <= fn_head;
        rg_fn_tail       <= fn_tail;
        rg_fn_qcnt       <= fn_qcnt;
        rg_defer_free    <= nxt_defer;
        rg_fb_pend_cnt   <= pend_cnt;
        rg_fb_pend_idx   <= pend_idx;
        rg_fb_pend_ctx   <= pend_ctx;
        rg_fb_pend_bwd   <= pend_bwd;
        rg_fb_pend_links <= pend_links;

        writeVReg(ctx_h_front, h_fr);
        writeVReg(ctx_h_back,  h_bk);
        writeVReg(ctx_h_cnt,   h_cnt);
        writeVReg(ctx_mid_cnt, m_cnt);
        writeVReg(ctx_t_front, t_fr);
        writeVReg(ctx_t_back,  t_bk);
        writeVReg(ctx_t_cnt,   t_cnt);
    endrule

    // ========================================================================
    // Rule 1b: Background 4-Page Forward & Backward Footer-Batch Walker
    //   - Strictly Client -> Donor -> Client (0 d2d relay!)
    // ========================================================================
    Bool rewind_quiescent = rg_ooo_tail_drop_en && rg_can_rewind
                         && (rg_in_order_demand || rg_reg_mode_pressure)
                         && rg_vsc_status.local_sram_below_reserve
                         && (!rg_fifo_reservations || rg_shared_write == rg_shared_reserved)
                         && !in_beat_q.notEmpty
                         && !vsc_wr_q.notEmpty
                         && !vsc_lseal_q.notEmpty;

    FifoCtxIdx fb_rctx = rg_active_read_ctx;
    FifoCtxIdx fb_vctx = fromMaybe(0, rg_vic_idx);

    Bool want_fwd_fb = isValid(rg_output_owner)
                    && !isValid(rw_cfg_output.wget)
                    && !pw_ack_end_beat
                    && (ctx_mid_cnt[fb_rctx] != 0)
                    && (ctx_h_cnt[fb_rctx] < 512)
                    && (avail_free_nodes >= 8);

    Bool want_bwd_fb = rewind_quiescent
                    && isValid(rg_vic_idx)
                    && ctx_valid[fb_vctx][0]
                    && (ctx_mid_cnt[fb_vctx] != 0)
                    && (ctx_t_cnt[fb_vctx] != 0)
                    && (ctx_t_cnt[fb_vctx] < 32)
                    && (avail_free_nodes >= 8);

    rule step_fb_walker (vsc_fb_rsp_q.notEmpty
                         || (!rg_fb_inflight && rg_fb_pend_cnt == 0 && vsc_fb_req_q.notFull
                             && (want_fwd_fb || want_bwd_fb)));
        if (vsc_fb_rsp_q.notEmpty) begin
            IoFooterBatchRsp brsp = unpack(vsc_fb_rsp_q.first);
            if (!rg_fb_inflight) begin
                vsc_fb_rsp_q.deq;
            end else if (rg_fb_pend_cnt == 0) begin
                vsc_fb_rsp_q.deq;
                rg_fb_inflight <= False;
                if (brsp.start_page == rg_fb_anchor && brsp.is_bwd == rg_fb_is_bwd && brsp.count != 0)
                    rw_bb_fb_load.wset(tuple3(rg_fb_ctx, rg_fb_is_bwd, brsp));
            end
        end else if (!rg_fb_inflight && rg_fb_pend_cnt == 0 && vsc_fb_req_q.notFull) begin
            Bool do_bwd = want_bwd_fb && (!want_fwd_fb || rg_fb_rr);
            if (do_bwd) begin
                PageHandle anc = node_data_rf.sub(ctx_t_front[fb_vctx]);
                UInt#(24) rem_m = ctx_mid_cnt[fb_vctx];
                UInt#(24) h_n   = (rem_m >= 4) ? 4 : rem_m;
                UInt#(2)  hm1   = truncate(h_n - 1);
                vsc_fb_req_q.enq(pack(IoFooterBatchReq {
                    start_page: anc, is_bwd: True, hops_m1: hm1
                }));
                rg_fb_inflight <= True;
                rg_fb_ctx      <= fb_vctx;
                rg_fb_is_bwd   <= True;
                rg_fb_anchor   <= anc;
                rg_fb_rr       <= False;
            end else if (want_fwd_fb) begin
                PageHandle cur_rpg = rg_read_page_loaded ? rg_read_page : selCtxPage(readVReg(ctx_head_page), fb_rctx);
                PageHandle anc = (ctx_h_cnt[fb_rctx] != 0)
                    ? node_data_rf.sub(ctx_h_back[fb_rctx])
                    : cur_rpg;
                UInt#(24) rem_m = ctx_mid_cnt[fb_rctx];
                UInt#(24) h_n   = (rem_m >= 4) ? 4 : rem_m;
                UInt#(2)  hm1   = truncate(h_n - 1);
                vsc_fb_req_q.enq(pack(IoFooterBatchReq {
                    start_page: anc, is_bwd: False, hops_m1: hm1
                }));
                rg_fb_inflight <= True;
                rg_fb_ctx      <= fb_rctx;
                rg_fb_is_bwd   <= False;
                rg_fb_anchor   <= anc;
                rg_fb_rr       <= True;
            end
        end
    endrule

    // ========================================================================
    // Rule 2: Ingest, Context Input Config, In-Band prev_ref & OoO Tail-Drop
    // ========================================================================
    Bool bwd_refill_busy = (rg_fb_inflight && rg_fb_is_bwd) || (rg_fb_pend_cnt != 0 && rg_fb_pend_bwd);

    rule step_ingest_and_drop (isValid(rw_cfg_input.wget)
                               || (!rg_shared_closed && in_beat_q.notEmpty && !bwd_refill_busy)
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
                        ctx_valid[i][1] <= True;
                        ctx_sid[i]      <= owner.sid;
                        ctx_tail_off[i] <= 0;
                        ctx_tiles[i]    <= 0;
                        ctx_has_page[i] <= False;
                        ctx_closed[i]   <= False;
                    end
                end
                rw_bb_init_ctx.wset(zx);
                rg_active_write_ctx <= zx;
            end
            rg_input_owner   <= tagged Valid owner;
            rg_shared_closed <= False;
        end else if (!rg_shared_closed && in_beat_q.notEmpty && !bwd_refill_busy) begin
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
                Bool node_avail  = !need_link || (avail_free_nodes != 0) || (ctx_t_cnt[wctx] != 0);
                Bool q_avail     = vsc_wr_q.notFull && (!need_link || vsc_lseal_q.notFull);

                if (pg_avail && node_avail && q_avail) begin
                    in_beat_q.deq;
                    let {rdy_pg, .*} = ready_pages_buf[rg_ready_head];
                    PageHandle prev_tail_pg = selCtxPage(readVReg(ctx_tail_page), wctx);
                    PageHandle wpage = need_new_pg ? rdy_pg : prev_tail_pg;

                    if (need_new_pg) begin
                        rg_ready_head   <= rg_ready_head + 1;
                        rg_ready_cnt[0] <= rg_ready_cnt[0] - 1;
                        if (need_link) begin
                            rw_bb_push.wset(tuple2(wctx, wpage));
                            do_lseal_enq = True;
                            lseal_bits   = pack(VSCIOLinkSealReq {
                                page:          prev_tail_pg,
                                idx:           7,
                                next_page:     tagged Valid wpage,
                                terminal_none: False,
                                seal_evict:    True
                            });
                        end
                    end

                    // Zero-bit piggyback: on Tile 0 (woff == 0) of a linked page, carry prev_tail_pg
                    // in next_page so Local/Donor PhysicalTileBankServer records bank_prev_rf[wpage]!
                    PMUTaggedTile ptt = PMUTaggedTile { t: t_val, st: st_val, t_st: tst_val, et: 0 };
                    vsc_wr_q.enq(pack(VSCIOWriteReq {
                        slot:          PageSlotId { page: wpage, offset: woff },
                        tile:          ptt,
                        page_complete: (woff == 7),
                        terminal_none: False,
                        next_page:     need_link ? tagged Valid prev_tail_pg : tagged Invalid
                    }));

                    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                        if (wctx == fromInteger(i)) begin
                            if (need_new_pg) begin
                                if (!ctx_has_page[i]) begin
                                    ctx_head_page[i] <= wpage;
                                    ctx_has_page[i]  <= True;
                                end
                                ctx_tail_page[i] <= wpage;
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
                     && !isValid(rg_defer_free)
                     && !(rg_fb_pend_cnt != 0 && rg_fb_pend_bwd)
                     && isValid(rg_vic_idx)) begin
            FifoCtxIdx vc = fromMaybe(0, rg_vic_idx);
            UInt#(32) vc_tiles = selCtxTiles(readVReg(ctx_tiles), vc);
            Bool vic_still_ok = ctx_valid[vc][1]
                && (rg_ooo_victim_sid == tagged Valid ctx_sid[vc])
                && (!isValid(rg_output_owner) || vc != rg_active_read_ctx)
                && ctx_has_page[vc] && (vc_tiles > 0);

            if (vic_still_ok) begin
                PageHandle wpage  = selCtxPage(readVReg(ctx_tail_page), vc);
                UInt#(16)  drop_t = (ctx_tail_off[vc] == 0) ? 8 : unpack(zeroExtend(ctx_tail_off[vc]));
                Bool only_page    = (vc_tiles <= zeroExtend(drop_t));
                UInt#(11) v_tcnt  = ctx_t_cnt[vc];
                UInt#(24) v_mcnt  = ctx_mid_cnt[vc];
                UInt#(11) v_hcnt  = ctx_h_cnt[vc];

                // Single shared LUTRAM read for predecessor PageHandle across Tail / Head Windows
                BarbellNodeId back_id   = (v_tcnt != 0) ? ctx_t_back[vc] : ctx_h_back[vc];
                BarbellNodeId prev_id   = node_prev_rf.sub(back_id);
                BarbellNodeId lookup_id = (v_tcnt == 1) ? ctx_h_back[vc] : prev_id;
                PageHandle cand_prev_pg = node_data_rf.sub(lookup_id);

                // When v_mcnt > 0, keep at least 1 anchor node in Tail Window (v_tcnt >= 2 to pop)
                // so step_fb_walker always has t_front[vc] to fetch 4-page prev_ref batches!
                Bool can_rewind_pg = only_page
                                  || (v_tcnt >= 2)
                                  || (v_tcnt == 1 && v_mcnt == 0)
                                  || (v_tcnt == 0 && v_mcnt == 0 && v_hcnt != 0);

                if (can_rewind_pg) begin
                    if (!ctx_closed[vc] && ctx_tail_off[vc] != 0) begin
                        UInt#(8) rem_ts = 8 - unpack(zeroExtend(ctx_tail_off[vc]));
                        nxt_open_ts = nxt_open_ts - rem_ts;
                        rw_lost_tail_slots.wset(rem_ts);
                    end

                    PageHandle prev_pg = unpack(0);
                    if (!only_page) begin
                        if (v_tcnt >= 2) begin
                            prev_pg = cand_prev_pg;
                        end else if (v_tcnt == 1) begin
                            prev_pg = (v_hcnt != 0) ? cand_prev_pg : selCtxPage(readVReg(ctx_head_page), vc);
                        end else begin
                            prev_pg = (v_hcnt >= 2) ? cand_prev_pg : selCtxPage(readVReg(ctx_head_page), vc);
                        end
                    end

                    rw_bb_drop_pop.wset(tuple2(vc, only_page));
                    drop_free_q.enq(wpage);
                    ooo_dropped_q.enq(tuple2(ctx_sid[vc], drop_t));
                    rw_drop_release.wset(drop_t);
                    for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                        if (vc == fromInteger(i)) begin
                            if (only_page) begin
                                ctx_has_page[i] <= False;
                                ctx_tiles[i]    <= 0;
                            end else begin
                                ctx_tail_page[i] <= prev_pg;
                                ctx_tiles[i]     <= ctx_tiles[i] - zeroExtend(drop_t);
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
    // Rule 3: Output Config, Read Issue (32-Slot ROB + Barbell Head) & Retire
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
                rw_bb_read_close.wset(rctx);
                for (Integer i = 0; i < valueOf(MAX_FIFO_CONTEXTS); i = i + 1) begin
                    if (rctx == fromInteger(i))
                        ctx_valid[i][0] <= False;
                end
                rg_output_owner <= tagged Invalid;
                rg_fifo_replay  <= False;
                eff_fetched_next = tagged Invalid;
                eff_ftr_wait     = False;
            end else if (isValid(rg_output_owner)) begin
                // 3. Issue ordered 32-slot ROB CH_IO reads & pop cross-page transitions from Barbell Head Window
                UInt#(32) rctx_tiles = selCtxTiles(readVReg(ctx_tiles), rctx);
                Bool q_has_next      = (ctx_h_cnt[rctx] != 0);
                PageHandle q_nxt_pg  = node_data_rf.sub(ctx_h_front[rctx]);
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
                    // Waiting for chained burst completion
                end else if (rg_read_need_next) begin
                    if (rg_read_issued < rctx_tiles) begin
                        if (has_nxt_pg && page_free_after_rel_q.notFull) begin
                            do_pfrel_enq      = True;
                            pfrel_val         = tuple2(rg_read_issued, cur_pg);
                            if (q_has_next)
                                rw_bb_read_pop.wset(rctx);
                            rg_read_page      <= nxt_pg;
                            rg_read_off       <= 0;
                            rg_read_need_next <= False;
                            eff_fetched_next   = tagged Invalid;
                            eff_ftr_wait       = False;
                        end else if (!has_nxt_pg && ctx_mid_cnt[rctx] == 0 && ctx_t_cnt[rctx] == 0
                                     && !eff_ftr_wait && vsc_ftr_req_q.notFull) begin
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
                             && ((rg_read_issued - rg_read_released[1]) < 32)
                             && vsc_rd_req_q.notFull) begin
                    vsc_rd_req_q.enq(tuple2(PageSlotId { page: cur_pg, offset: rg_read_off }, False));
                    rg_read_page_loaded <= True;
                    rg_read_issued      <= rg_read_issued + 1;

                    if (rg_read_off == 7) begin
                        if ((rg_read_issued + 1 < rctx_tiles) && has_nxt_pg && page_free_after_rel_q.notFull) begin
                            do_pfrel_enq      = True;
                            pfrel_val         = tuple2(rg_read_issued + 1, cur_pg);
                            if (q_has_next)
                                rw_bb_read_pop.wset(rctx);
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
    // Rule 5: Canonical Unbounded Physical-SRAM Reservation Reconciliation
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

        rg_backed_rem  <= nxt_backed;
        rg_can_reserve <= (nxt_backed != 0);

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
            noAction;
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

        interface footer_batch_req = oooFifofToGet(vsc_fb_req_q);
        method Bool can_put_io_footer_batch_rsp() = vsc_fb_rsp_q.notFull;
        method Action put_io_footer_batch_rsp(IoFooterBatchRspBits rsp_bits) if (vsc_fb_rsp_q.notFull);
            vsc_fb_rsp_q.enq(rsp_bits);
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
