package VirtualSpillClient;

// ============================================================================
// mkVirtualSpillClient -- Module 5 of the Modular Multi-Hop PMU Architecture
//
// 100% stream/context/list-agnostic virtual PageSlotId storage proxy operating
// directly on self-describing PageHandle = VPReference { x, y, vp }:
//   - Zero 896-page remote_vpt cap: supports unbounded remote donor pages
//     across arbitrary multi-hop radius BFS_DEPTH = 1..64.
//   - mode_ready_q[8] (64-tile multi-hop lease cushion) with idle warm-page
//     hysteresis (donates 100% 128/128 local SRAM sets when idle, wakes
//     instantly on Mode stream demand, and coordinates with speculative OoO
//     tail-drop before touching LOC_OFFCHIP).
//   - Demand-exact IO lease channel feeding mkOoOPrefetchAG's 16-page cushion
//     (zero stranded 17th page -> exact Total / Total - K tile quotas).
//   - Strict FIFO per-channel write + link/seal ordering (zero close-before-
//     payload race) + 16-slot duplicate-free remote accumulation window.
//   - 32-slot O(1) RobTag dual-channel ROB (CH_MODE[0..15] + CH_IO[16..31]),
//     issue CF ack, 1-for-1 GH #75 remote/OC refund counters, and 0-cc
//     mode_vtm_inflight_zero cut-through.
//
// Pure ASCII comments only. Zero manual urgency pragmas.
// ============================================================================

import Vector::*;
import RegFile::*;
import FIFOF::*;
import ConfigReg::*;
import GetPut::*;

import Parameters::*;
import PMUTypes::*;
import PMUModularIfcs::*;

function Get#(t) vscFifofToGet(FIFOF#(t) f) provisos (Bits#(t, wt));
    return interface Get;
        method ActionValue#(t) get() if (f.notEmpty);
            f.deq;
            return f.first;
        endmethod
    endinterface;
endfunction

(* noinline *)
function Bool testVscHandleBit(Bit#(LOCAL_BANK_HANDLES) bmap, BankHandle bh);
    return (bh < fromInteger(valueOf(LOCAL_BANK_HANDLES))) && (bmap[bh] == 1'b1);
endfunction

(* noinline *)
function Bit#(LOCAL_BANK_HANDLES) updVscHandleBit(Bit#(LOCAL_BANK_HANDLES) bmap, BankHandle bh, Bool val);
    Bit#(LOCAL_BANK_HANDLES) res = bmap;
    if (bh < fromInteger(valueOf(LOCAL_BANK_HANDLES))) begin
        Bit#(LOCAL_BANK_HANDLES) m = (Bit#(LOCAL_BANK_HANDLES)'(1) << bh);
        res = val ? (bmap | m) : (bmap & ~m);
    end
    return res;
endfunction

function Put#(t) vscFifofToPut(FIFOF#(t) f) provisos (Bits#(t, wt));
    return interface Put;
        method Action put(t x) if (f.notFull);
            f.enq(x);
        endmethod
    endinterface;
endfunction

function UInt#(8) vscManhattanDist(PMUCoord x1, PMUCoord y1, PMUCoord x2, PMUCoord y2);
    PMUCoord dx = (x1 > x2) ? (x1 - x2) : (x2 - x1);
    PMUCoord dy = (y1 > y2) ? (y1 - y2) : (y2 - y1);
    return extend(dx) + extend(dy);
endfunction

function UInt#(3) popCount4(Bit#(4) m);
    UInt#(3) c0 = (m[0] == 1'b1) ? 1 : 0;
    UInt#(3) c1 = (m[1] == 1'b1) ? 1 : 0;
    UInt#(3) c2 = (m[2] == 1'b1) ? 1 : 0;
    UInt#(3) c3 = (m[3] == 1'b1) ? 1 : 0;
    return c0 + c1 + c2 + c3;
endfunction

function PMUNocOperation encodeNocRmwKind(VTMRmwKind k);
    return case (k)
        RMW_ADD_UPDATE:       NocAccumUpdate;
        RMW_ADD_DRAIN:        NocAccumDrain;
        RMW_ADD_FORCE:        NocAccumForce;
        RMW_ADD_RETILE_DRAIN: NocAccumRetileDrain;
        RMW_ADD_RETILE_FORCE: NocAccumRetileForce;
        default:              NocData;
    endcase;
endfunction

typedef enum {
    LEASE_IDLE       = 2'd0,
    LEASE_WAIT_LOCAL = 2'd1,
    LEASE_WAIT_MESH  = 2'd2
} VscLeaseState deriving (Bits, Eq, FShow);

typedef struct {
    Bool               is_link_seal;
    PageSlotId         slot;
    PMUTaggedTile      tile;
    VTMRmwOp           rmw_op;
    Bool               page_complete;
    Bool               terminal_none;
    Maybe#(PageHandle) next_page;
    Bool               seal_evict;
    EvictPri           evict_pri;
} VscMutWork deriving (Bits, Eq, FShow);

(* noinline *)
function Bool hasMutBufHazard(Vector#(8, VscMutWork) buf_v,
                              UInt#(3) head, UInt#(4) cnt,
                              PageHandle target_pg, Bool check_link_seal_too);
    Bool hit = False;
    for (Integer k = 0; k < 8; k = k + 1) begin
        if (fromInteger(k) < cnt) begin
            UInt#(3) idx = head + fromInteger(k);
            VscMutWork w = buf_v[idx];
            if ((check_link_seal_too || !w.is_link_seal) && (w.slot.page == target_pg))
                hit = True;
        end
    end
    return hit;
endfunction

(* noinline *)
function Bool hasRemoteAccumHazard(Bit#(16) valid_mask,
                                   Vector#(16, VPStorageLoc) locs,
                                   PageHandle target_pg);
    Bool hit = False;
    for (Integer i = 0; i < 16; i = i + 1) begin
        if ((valid_mask[i] == 1'b1)
            && (locs[i].x == target_pg.x)
            && (locs[i].y == target_pg.y)
            && (locs[i].vp == target_pg.vp))
            hit = True;
    end
    return hit;
endfunction

function Bool sameRemoteNocPage(PMUNocMsg nm, PageHandle target_pg);
    return (nm.body.loc.x == target_pg.x)
        && (nm.body.loc.y == target_pg.y)
        && (nm.body.loc.vp == target_pg.vp);
endfunction

(* synthesize *)
module mkVirtualSpillClient#(PMUCoord px_loc, PMUCoord py_loc, Bit#(NUM_DIRS) nbr_loc)(VirtualSpillClientIfc);

    Reg#(PMUCoord)       rg_ox         <- mkConfigReg(0);
    Reg#(PMUCoord)       rg_oy         <- mkConfigReg(0);
    Reg#(Bit#(NUM_DIRS)) rg_cross_dirs <- mkConfigReg(0);

    PMUCoord       px  = px_loc + rg_ox;
    PMUCoord       py  = py_loc + rg_oy;
    Bit#(NUM_DIRS) nbr = nbr_loc | rg_cross_dirs;

    // ------------------------------------------------------------------------
    // Local SRAM residency mirror (1,152-bit 0-cycle ConfigReg bitmap) & status snapshots
    // ------------------------------------------------------------------------
    Reg#(Bit#(LOCAL_BANK_HANDLES)) rg_local_sram_bmap <- mkConfigReg(0);
    Bool rg_inited = True;

    FIFOF#(BankHandle)         evict_upd_q     <- mkUGSizedFIFOF(4);
    FIFOF#(BankHandle)         free_sram_clr_q <- mkUGSizedFIFOF(8);
    RWire#(Tuple2#(BankHandle, Bool)) rw_sram_alloc_upd <- mkRWire;

    Wire#(Maybe#(PageHandle))  w_evicted_vp <- mkDWire(tagged Invalid);

    Reg#(LocalBankStatusSnap)  rg_bank_snap <- mkConfigReg(LocalBankStatusSnap {
        bank_ready: False,
        free_sram_sets: 0, sram_capacity_sets: fromInteger(valueOf(SETS)), free_oc_sets: 0,
        can_alloc_elastic: False, can_alloc_no_oc: False, can_alloc_pin: False,
        can_alloc_loc_oc: False, can_alloc_spec_ooo: False, rmw_busy: False
    });

    Reg#(VSCIOControlSnap)     rg_io_ctrl <- mkConfigReg(VSCIOControlSnap {
        reserve_cfg: PrefetchReserveCfg { override_en: False, reserve_k_tiles: 0, local_sram_reserve_sets: 0 },
        reservation_demand: False, in_order_demand: False, speculative_ooo_active: False
    });

    Reg#(UInt#(32)) rg_borrowed_remote_pages <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_io_live_pages[3]      <- mkCReg(3, 0);

    function Bool isPageLocal(PageHandle pg);
        return isLocalPageHandle(pg, px, py);
    endfunction

    function Bool isPageOnchipSram(PageHandle pg);
        BankHandle bh = pageHandleToBank(pg);
        return isLocalPageHandle(pg, px, py) && testVscHandleBit(rg_local_sram_bmap, bh);
    endfunction

    function Bool entryMatchesPolicy(PageHandle pg, Bool is_sram, Bool is_oc, VTMAllocPolicy pol);
        Bool loc = isPageLocal(pg);
        return case (pol)
            ALLOC_PIN_LOCAL:     (loc && is_sram && !is_oc);
            ALLOC_LOCAL_PLUS_OC: loc;
            ALLOC_NO_OFFCHIP:    !is_oc;
            default:             True; // ALLOC_ELASTIC_3TIER
        endcase;
    endfunction

    // ------------------------------------------------------------------------
    // Sub-port staging queues to LocalBank & SpillMeshRouter
    // ------------------------------------------------------------------------
    Reg#(Maybe#(Tuple3#(VTMAllocPolicy, EvictPri, Bool))) rg_bank_alloc_req[2] <- mkCReg(2, tagged Invalid);
    FIFOF#(Maybe#(Tuple2#(BankHandle, Bool)))             bank_alloc_rsp_q     <- mkUGSizedFIFOF(2);
    FIFOF#(BankHandle)                                    bank_free_q          <- mkUGSizedFIFOF(8);
    FIFOF#(LocalBankWriteReqBits)                         bank_wr_q            <- mkUGSizedFIFOF(4);
    FIFOF#(Bool)                                          bank_wr_is_mode_q    <- mkUGSizedFIFOF(4);
    Reg#(UInt#(3))                                        rg_mode_bank_wr_cnt  <- mkConfigReg(0);
    Reg#(Bool)                                            rg_local_wr_pipe     <- mkConfigReg(False);
    PulseWire                                             pw_mode_bwr_enq      <- mkPulseWire;
    PulseWire                                             pw_bank_wr_acked     <- mkPulseWire;
    FIFOF#(LocalBankFooterUpdBits)                        bank_fupd_q          <- mkUGSizedFIFOF(4);
    FIFOF#(Bool)                                          bank_fupd_is_mode_q  <- mkUGSizedFIFOF(4);
    Reg#(UInt#(3))                                        rg_mode_fupd_cnt     <- mkConfigReg(0);
    Reg#(Bool)                                            rg_local_fupd_pipe   <- mkConfigReg(False);
    PulseWire                                             pw_mode_fupd_enq     <- mkPulseWire;
    PulseWire                                             pw_mode_fupd_acked   <- mkPulseWire;
    FIFOF#(Tuple3#(BankHandle, FrameOffset, RobTag))      bank_rd_q            <- mkUGSizedFIFOF(4);
    FIFOF#(LocalBankReadRspBits)                          bank_rd_rsp_q        <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple2#(BankHandle, Bool))                     bank_ftr_req_q       <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple3#(BankHandle, Bool, BankPageFooterBits)) bank_ftr_rsp_q       <- mkUGSizedFIFOF(4);
    FIFOF#(IoFooterBatchReqBits)                          bank_fb_req_q        <- mkUGSizedFIFOF(2);
    FIFOF#(IoFooterBatchRspBits)                          bank_fb_rsp_q        <- mkUGSizedFIFOF(2);

    Reg#(Maybe#(Tuple2#(Bit#(NUM_DIRS), PMUReqSpaceBits))) rg_mesh_sreq[2]     <- mkCReg(2, tagged Invalid);
    FIFOF#(Tuple2#(Bit#(2), PMURspSpaceBits))              mesh_srsp_q         <- mkUGSizedFIFOF(8);
    FIFOF#(PMUDeallocBits)                                 mesh_dealloc_q      <- mkUGSizedFIFOF(8);
    FIFOF#(PMUReqDataBits)                                 mesh_req_data_q     <- mkUGSizedFIFOF(8);
    FIFOF#(PMUNocBits)                                     mesh_noc_out_q      <- mkUGSizedFIFOF(8);
    FIFOF#(PMUNocBits)                                     mesh_load_rsp_q     <- mkUGSizedFIFOF(8);
    FIFOF#(PMUAccumCompletionBits)                         mesh_accum_ack_q    <- mkUGSizedFIFOF(8);

    // ------------------------------------------------------------------------
    // Mode & IO Cushions, Lease State, and Release Queues
    // ------------------------------------------------------------------------
    // mode_ready_q stores { page, is_sram, is_offchip }
    FIFOF#(Tuple3#(PageHandle, Bool, Bool)) mode_ready_q       <- mkUGSizedFIFOF(16);
    Reg#(UInt#(5))                          rg_mode_rdy_cnt[2] <- mkCReg(2, 0);
    FIFOF#(Tuple2#(PageHandle, Bool))       io_ready_q         <- mkUGSizedFIFOF(2);

    Reg#(Bool)           rg_mode_streaming    <- mkConfigReg(False);
    Reg#(VTMAllocPolicy) rg_mode_pol          <- mkConfigReg(ALLOC_ELASTIC_3TIER);
    Reg#(EvictPri)       rg_mode_pri          <- mkConfigReg(4);
    Reg#(Bool)           rg_drain_mode_spares <- mkConfigReg(False);
    PulseWire            pw_mode_alloc_called <- mkPulseWire;
    PulseWire            pw_mode_reset_called <- mkPulseWire;
    RWire#(Tuple2#(VTMAllocPolicy, EvictPri)) rw_mode_alloc_cfg <- mkRWire;
    RWire#(EvictPri)                          rw_mode_write_pri <- mkRWire;

    Reg#(VscLeaseState)      rg_lease_state     <- mkReg(LEASE_IDLE);
    Reg#(Bool)               rg_lease_for_io    <- mkReg(False);
    Reg#(Bool)               rg_lease_rr        <- mkReg(False);
    Reg#(UInt#(3))           rg_mesh_pend_cnt   <- mkReg(0);
    Reg#(Maybe#(PageHandle)) rg_mesh_best_yes   <- mkReg(tagged Invalid);
    Reg#(UInt#(8))           rg_mesh_best_dist  <- mkReg(255);
    Reg#(Bit#(2))            rg_mesh_best_dir   <- mkReg(0);
    Reg#(Maybe#(Bit#(2)))    rg_io_sticky_dir   <- mkConfigReg(tagged Invalid);
    Reg#(Bool)               rg_io_used_sticky  <- mkConfigReg(False);
    Reg#(Bool)               rg_nbr_exhausted   <- mkConfigReg(False);
    Reg#(UInt#(7))           rg_ooo_wait_cnt    <- mkConfigReg(0);

    FIFOF#(PageHandle)                 lease_surplus_free_q <- mkUGSizedFIFOF(8);
    FIFOF#(PageHandle)                 mode_free_q          <- mkUGSizedFIFOF(8);
    FIFOF#(PageHandle)                 io_free_q            <- mkUGSizedFIFOF(8);
    FIFOF#(PageHandle)                 mode_retire_free_q   <- mkUGSizedFIFOF(16);
    FIFOF#(PageHandle)                 io_retire_free_q     <- mkUGSizedFIFOF(8);

    // ------------------------------------------------------------------------
    // Ordered 2-Write Mutation Rings (Write CF Link/Seal!) & 16-Slot Remote Accum
    // ------------------------------------------------------------------------
    Vector#(8, Reg#(VscMutWork)) mode_mut_buf     <- replicateM(mkRegU);
    Reg#(UInt#(3))               rg_mode_mut_head <- mkConfigReg(0);
    Reg#(UInt#(3))               rg_mode_mut_tail <- mkConfigReg(0);
    Reg#(UInt#(4))               rg_mode_mut_cnt  <- mkConfigReg(0);
    RWire#(VscMutWork)           rw_mode_lseal    <- mkRWire;
    RWire#(VscMutWork)           rw_mode_write    <- mkRWire;
    PulseWire                    pw_mode_mut_pop  <- mkPulseWire;
    PulseWire                    pw_mode_mut_pop2 <- mkPulseWire;

    Vector#(8, Reg#(VscMutWork)) io_mut_buf       <- replicateM(mkRegU);
    Reg#(UInt#(3))               rg_io_mut_head   <- mkConfigReg(0);
    Reg#(UInt#(3))               rg_io_mut_tail   <- mkConfigReg(0);
    Reg#(UInt#(4))               rg_io_mut_cnt    <- mkConfigReg(0);
    RWire#(VscMutWork)           rw_io_lseal      <- mkRWire;
    RWire#(VscMutWork)           rw_io_write      <- mkRWire;
    PulseWire                    pw_io_mut_pop    <- mkPulseWire;
    PulseWire                    pw_io_mut_pop2   <- mkPulseWire;

    Reg#(Bool)                   rg_mut_rr        <- mkReg(False);

    Vector#(16, Array#(Reg#(Bool))) rem_accum_valid         <- replicateM(mkCReg(2, False));
    Vector#(16, Reg#(VPStorageLoc)) rem_accum_loc           <- replicateM(mkRegU);
    Reg#(UInt#(5))                  rg_rem_accum_inflight[3] <- mkCReg(3, 0);

    // ------------------------------------------------------------------------
    // Read & Footer Prefetch Queues + 64-Slot Dual-Channel RobTag ROB (32 Mode + 32 IO)
    // ------------------------------------------------------------------------
    FIFOF#(Tuple2#(PageSlotId, RobTag)) mode_rd_q      <- mkUGSizedFIFOF(8);
    FIFOF#(Tuple2#(PageSlotId, RobTag)) io_rd_q        <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple3#(PageHandle, UInt#(5), UInt#(2))) io_chain_rd_q <- mkUGSizedFIFOF(2);
    FIFOF#(Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle))) io_chain_done_q <- mkUGSizedFIFOF(2);
    FIFOF#(PageHandle)                  mode_ftr_req_q <- mkUGSizedFIFOF(8);
    FIFOF#(PageHandle)                  io_ftr_req_q   <- mkUGSizedFIFOF(4);
    FIFOF#(PageFooterRspBits)           mode_ftr_rsp_q <- mkUGSizedFIFOF(8);
    FIFOF#(PageFooterRspBits)           io_ftr_rsp_q   <- mkUGSizedFIFOF(4);
    FIFOF#(IoFooterBatchReqBits)        io_fb_req_q    <- mkUGSizedFIFOF(2);
    FIFOF#(IoFooterBatchRspBits)        io_fb_rsp_q    <- mkUGSizedFIFOF(2);
    Reg#(Bool)                          rg_rd_rr       <- mkReg(False);

    RegFile#(RobTag, PMUTaggedTileBits) rob_data_rf <- mkRegFileFull;

    // CH_MODE ROB slots 0..31 (out-of-order fill, caller-indexed head_tag retirement)
    Reg#(Bit#(32))              rg_mode_rob_busy[2]     <- mkCReg(2, 0);
    Reg#(Bit#(32))              rg_mode_rob_rdy[2]      <- mkCReg(2, 0);
    Vector#(32, Reg#(PageHandle)) mode_rob_page         <- replicateM(mkConfigRegU);
    Vector#(32, Reg#(Bool))     mode_rob_free_on_ret    <- replicateM(mkConfigReg(False));
    Vector#(32, Reg#(Bool))     mode_rob_need_chunk_ref <- replicateM(mkConfigReg(False));
    Vector#(32, Reg#(Bool))     mode_rob_need_tile_ref  <- replicateM(mkConfigReg(False));

    // GH #75 Remote/OC Refund Counters (clear on [0], capture increment on [1])
    Reg#(UInt#(2))              rg_chunk_refunds[2]     <- mkCReg(2, 0);
    Reg#(UInt#(2))              rg_tile_refunds[2]      <- mkCReg(2, 0);

    // CH_IO ROB slots 32..63 (ordered 32-slot ring + donor-side chained burst tracker)
    Reg#(Bit#(32))              rg_io_rob_rdy[2]        <- mkCReg(2, 0);
    Reg#(UInt#(5))              rg_io_rob_head          <- mkReg(0);
    Reg#(UInt#(5))              rg_io_rob_tail[2]       <- mkCReg(2, 0);
    Reg#(UInt#(6))              rg_io_rob_occ[3]        <- mkCReg(3, 0);
    Vector#(32, Reg#(PageHandle)) io_rob_page           <- replicateM(mkConfigRegU);
    Vector#(32, Reg#(Bool))     io_rob_free_on_ret      <- replicateM(mkConfigReg(False));
    Reg#(Bool)                  rg_io_ch_inflight[2]    <- mkCReg(2, False);
    Reg#(UInt#(5))              rg_io_ch_base           <- mkConfigReg(0);
    Reg#(UInt#(6))              rg_io_ch_resv           <- mkConfigReg(0);
    Reg#(Bool)                  rg_io_ch_free_ret       <- mkConfigReg(False);

    // Sideband Mode active demand encoded by mkOoOPrefetchAG in bit 0 of reserve_k_tiles
    Bool sideband_mode_demand = ((rg_io_ctrl.reserve_cfg.reserve_k_tiles & 16'd1) != 0);
    Bool mode_active_demand   = rg_mode_streaming || sideband_mode_demand;
    UInt#(9) eff_sram_res     = zeroExtend(rg_io_ctrl.reserve_cfg.local_sram_reserve_sets);
    Bool suppress_idle_warm   = rg_io_ctrl.reservation_demand
                             || rg_io_ctrl.speculative_ooo_active
                             || (rg_bank_snap.free_sram_sets < (eff_sram_res + 4));
    UInt#(5) mode_rdy_target  = (rg_mode_pol == ALLOC_PIN_LOCAL && !sideband_mode_demand)
                              ? ((rg_mode_streaming && rg_bank_snap.free_sram_sets >= (eff_sram_res + 4)) ? 4 : 1)
                              : 14;

    // ========================================================================
    // Rule 0: Canonical Mode Control & 1-Cycle Local Write Commit Tail
    // ========================================================================
    (* fire_when_enabled, no_implicit_conditions *)
    rule track_local_wr_pipe (pw_mode_bwr_enq || pw_bank_wr_acked || rg_local_wr_pipe
                              || pw_mode_fupd_enq || pw_mode_fupd_acked || rg_local_fupd_pipe
                              || pw_mode_reset_called
                              || isValid(rw_mode_alloc_cfg.wget) || isValid(rw_mode_write_pri.wget)
                              || isValid(rw_mode_lseal.wget) || isValid(rw_mode_write.wget) || pw_mode_mut_pop
                              || isValid(rw_io_lseal.wget) || isValid(rw_io_write.wget) || pw_io_mut_pop);
        rg_local_wr_pipe    <= pw_bank_wr_acked;
        rg_local_fupd_pipe  <= pw_mode_fupd_acked;
        rg_mode_bank_wr_cnt <= rg_mode_bank_wr_cnt + (pw_mode_bwr_enq ? 1 : 0) - (pw_bank_wr_acked ? 1 : 0);
        rg_mode_fupd_cnt    <= rg_mode_fupd_cnt    + (pw_mode_fupd_enq ? 1 : 0) - (pw_mode_fupd_acked ? 1 : 0);
        if (pw_mode_reset_called) begin
            rg_mode_streaming <= False;
            rg_mode_pol       <= ALLOC_ELASTIC_3TIER;
        end else if (rw_mode_alloc_cfg.wget matches tagged Valid {.apol, .apri}) begin
            rg_mode_streaming <= True;
            rg_mode_pol       <= apol;
            rg_mode_pri       <= apri;
        end else if (rw_mode_write_pri.wget matches tagged Valid .wpri) begin
            rg_mode_streaming <= True;
            rg_mode_pri       <= wpri;
        end

        // Reconcile Mode 2-write mutation ring (link_or_seal strictly ordered ahead of write!)
        UInt#(3) mt0 = rg_mode_mut_tail;
        UInt#(3) mt1 = rg_mode_mut_tail + 1;
        UInt#(4) m_add = 0;
        Bool has_ml = isValid(rw_mode_lseal.wget);
        Bool has_mw = isValid(rw_mode_write.wget);
        if (has_ml && has_mw) begin
            VscMutWork ml = fromMaybe(?, rw_mode_lseal.wget);
            VscMutWork mw = fromMaybe(?, rw_mode_write.wget);
            for (Integer i = 0; i < 8; i = i + 1) begin
                if (mt0 == fromInteger(i))      mode_mut_buf[i] <= ml;
                else if (mt1 == fromInteger(i)) mode_mut_buf[i] <= mw;
            end
            rg_mode_mut_tail <= rg_mode_mut_tail + 2;
            m_add = 2;
        end else if (has_ml || has_mw) begin
            VscMutWork m1 = has_ml ? fromMaybe(?, rw_mode_lseal.wget) : fromMaybe(?, rw_mode_write.wget);
            for (Integer i = 0; i < 8; i = i + 1) begin
                if (mt0 == fromInteger(i)) mode_mut_buf[i] <= m1;
            end
            rg_mode_mut_tail <= rg_mode_mut_tail + 1;
            m_add = 1;
        end
        UInt#(4) m_sub = pw_mode_mut_pop2 ? 2 : (pw_mode_mut_pop ? 1 : 0);
        if (m_sub != 0)
            rg_mode_mut_head <= rg_mode_mut_head + truncate(m_sub);
        rg_mode_mut_cnt <= rg_mode_mut_cnt + m_add - m_sub;

        // Reconcile IO 2-write mutation ring (link_or_seal strictly ordered ahead of write!)
        UInt#(3) it0 = rg_io_mut_tail;
        UInt#(3) it1 = rg_io_mut_tail + 1;
        UInt#(4) i_add = 0;
        Bool has_il = isValid(rw_io_lseal.wget);
        Bool has_iw = isValid(rw_io_write.wget);
        if (has_il && has_iw) begin
            VscMutWork il = fromMaybe(?, rw_io_lseal.wget);
            VscMutWork iw = fromMaybe(?, rw_io_write.wget);
            for (Integer i = 0; i < 8; i = i + 1) begin
                if (it0 == fromInteger(i))      io_mut_buf[i] <= il;
                else if (it1 == fromInteger(i)) io_mut_buf[i] <= iw;
            end
            rg_io_mut_tail <= rg_io_mut_tail + 2;
            i_add = 2;
        end else if (has_il || has_iw) begin
            VscMutWork i1 = has_il ? fromMaybe(?, rw_io_lseal.wget) : fromMaybe(?, rw_io_write.wget);
            for (Integer i = 0; i < 8; i = i + 1) begin
                if (it0 == fromInteger(i)) io_mut_buf[i] <= i1;
            end
            rg_io_mut_tail <= rg_io_mut_tail + 1;
            i_add = 1;
        end
        UInt#(4) i_sub = pw_io_mut_pop2 ? 2 : (pw_io_mut_pop ? 1 : 0);
        if (i_sub != 0)
            rg_io_mut_head <= rg_io_mut_head + truncate(i_sub);
        rg_io_mut_cnt <= rg_io_mut_cnt + i_add - i_sub;
    endrule

    // ========================================================================
    // Rule 1: Canonical Single-Writer Updater for rg_local_sram_bmap
    // ========================================================================
    rule canon_local_sram_rf (free_sram_clr_q.notEmpty || evict_upd_q.notEmpty || isValid(rw_sram_alloc_upd.wget));
        Bit#(LOCAL_BANK_HANDLES) nb = rg_local_sram_bmap;
        if (free_sram_clr_q.notEmpty) begin
            BankHandle fh = free_sram_clr_q.first;
            free_sram_clr_q.deq;
            nb = updVscHandleBit(nb, fh, False);
        end
        if (evict_upd_q.notEmpty) begin
            BankHandle eh = evict_upd_q.first;
            evict_upd_q.deq;
            nb = updVscHandleBit(nb, eh, False);
        end
        if (rw_sram_alloc_upd.wget matches tagged Valid {.bh, .is_sram}) begin
            nb = updVscHandleBit(nb, bh, is_sram);
        end
        rg_local_sram_bmap <= nb;
    endrule

    // ========================================================================
    // Rule 2: Multi-Hop Lease Engine (mode_ready_q[8] + demand-exact io_ready_q)
    // ========================================================================
    Bool lease_want_mode = mode_active_demand
        ? (rg_mode_rdy_cnt[1] < mode_rdy_target)
        : (!suppress_idle_warm && rg_mode_rdy_cnt[1] == 0 && rg_bank_snap.can_alloc_pin);
    Bool lease_want_io = rg_io_ctrl.reservation_demand && !io_ready_q.notEmpty;

    rule step_lease_engine (pw_mode_reset_called
                            || (rg_lease_state != LEASE_IDLE)
                            || (!rg_drain_mode_spares && (lease_want_mode || lease_want_io)));
        Bool do_surplus_enq = False;
        PageHandle surplus_pg = ?;

        if (pw_mode_reset_called) begin
            rg_nbr_exhausted <= False;
            rg_ooo_wait_cnt  <= 0;
        end else if (rg_lease_state == LEASE_IDLE) begin
            if (rg_bank_snap.bank_ready && !rg_drain_mode_spares && !(!mode_active_demand && suppress_idle_warm && rg_mode_rdy_cnt[1] > 0)) begin
                Bool want_mode = mode_active_demand
                    ? (rg_mode_rdy_cnt[1] < mode_rdy_target)
                    : (!suppress_idle_warm && rg_mode_rdy_cnt[1] == 0 && rg_bank_snap.can_alloc_pin);
                Bool want_io   = rg_io_ctrl.reservation_demand && !io_ready_q.notEmpty;

                Bool pick_io = False;
                if (want_io && !want_mode)
                    pick_io = True;
                else if (want_io && want_mode) begin
                    if (rg_mode_rdy_cnt[1] == 0 && mode_active_demand)
                        pick_io = False;
                    else if (rg_io_ctrl.in_order_demand)
                        pick_io = True;
                    else
                        pick_io = !rg_lease_rr;
                end

                if (want_io && pick_io) begin
                    Bool is_spec = rg_io_ctrl.speculative_ooo_active && !rg_io_ctrl.in_order_demand;
                    Bool can_loc = is_spec ? rg_bank_snap.can_alloc_spec_ooo : rg_bank_snap.can_alloc_pin;
                    UInt#(9) io_sram_thresh = is_spec
                        ? (rg_io_ctrl.reserve_cfg.override_en ? eff_sram_res : (rg_bank_snap.sram_capacity_sets >> 2))
                        : 0;
                    VTMAllocPolicy io_pol = is_spec ? ALLOC_NO_OFFCHIP : ALLOC_PIN_LOCAL;
                    if (can_loc && !isValid(rg_bank_alloc_req[0])) begin
                        rg_bank_alloc_req[0] <= tagged Valid tuple3(io_pol, 7, is_spec);
                        rg_lease_for_io      <= True;
                        rg_lease_rr          <= True;
                        rg_lease_state       <= LEASE_WAIT_LOCAL;
                    end else if (!can_loc && (rg_bank_snap.free_sram_sets <= io_sram_thresh)
                                 && valueOf(BFS_DEPTH) > 0 && nbr != 0 && !isValid(rg_mesh_sreq[0])) begin
                        Bit#(NUM_DIRS) sdir_mask = 0;
                        if (rg_io_sticky_dir matches tagged Valid .sd)
                            sdir_mask = (4'b0001 << sd) & nbr;
                        Bool use_sticky = (sdir_mask != 0);
                        Bit#(NUM_DIRS) req_dirs = use_sticky ? sdir_mask : nbr;
                        rg_mesh_sreq[0]    <= tagged Valid tuple2(req_dirs, pack(msgReqSpace(px, py)));
                        rg_mesh_pend_cnt   <= popCount4(req_dirs);
                        rg_mesh_best_yes   <= tagged Invalid;
                        rg_mesh_best_dist  <= 255;
                        rg_io_used_sticky  <= use_sticky;
                        rg_lease_for_io    <= True;
                        rg_lease_rr        <= True;
                        rg_lease_state     <= LEASE_WAIT_MESH;
                    end
                end else if (want_mode && !pick_io) begin
                    VTMAllocPolicy mpol = mode_active_demand ? rg_mode_pol : ALLOC_PIN_LOCAL;
                    EvictPri       mpri = mode_active_demand ? rg_mode_pri : 7;
                    UInt#(9) mode_sram_thresh = rg_io_ctrl.reserve_cfg.override_en ? 0 : eff_sram_res;
                    if (mpol == ALLOC_PIN_LOCAL) begin
                        if (rg_bank_snap.can_alloc_pin && !isValid(rg_bank_alloc_req[0])) begin
                            rg_bank_alloc_req[0] <= tagged Valid tuple3(ALLOC_PIN_LOCAL, mpri, False);
                            rg_lease_for_io      <= False;
                            rg_lease_rr          <= False;
                            rg_lease_state       <= LEASE_WAIT_LOCAL;
                        end
                    end else if (mpol == ALLOC_LOCAL_PLUS_OC) begin
                        if (rg_bank_snap.can_alloc_loc_oc && !isValid(rg_bank_alloc_req[0])) begin
                            rg_bank_alloc_req[0] <= tagged Valid tuple3(ALLOC_LOCAL_PLUS_OC, mpri, False);
                            rg_lease_for_io      <= False;
                            rg_lease_rr          <= False;
                            rg_lease_state       <= LEASE_WAIT_LOCAL;
                        end
                    end else if (mpol == ALLOC_NO_OFFCHIP) begin
                        if (rg_bank_snap.can_alloc_no_oc && !isValid(rg_bank_alloc_req[0])) begin
                            rg_bank_alloc_req[0] <= tagged Valid tuple3(ALLOC_NO_OFFCHIP, mpri, False);
                            rg_lease_for_io      <= False;
                            rg_lease_rr          <= False;
                            rg_lease_state       <= LEASE_WAIT_LOCAL;
                        end else if ((rg_bank_snap.free_sram_sets <= mode_sram_thresh)
                                     && valueOf(BFS_DEPTH) > 0 && nbr != 0 && !isValid(rg_mesh_sreq[0])) begin
                            rg_mesh_sreq[0]    <= tagged Valid tuple2(nbr, pack(msgReqSpace(px, py)));
                            rg_mesh_pend_cnt   <= popCount4(nbr);
                            rg_mesh_best_yes   <= tagged Invalid;
                            rg_mesh_best_dist  <= 255;
                            rg_lease_for_io    <= False;
                            rg_lease_rr        <= False;
                            rg_lease_state     <= LEASE_WAIT_MESH;
                        end
                    end else begin
                        // ALLOC_ELASTIC_3TIER: Local SRAM -> Multi-Hop Neighbor -> (OoO wait) -> Pre-Credited Evict / Local OC
                        if (rg_bank_snap.can_alloc_no_oc && !isValid(rg_bank_alloc_req[0])) begin
                            rg_bank_alloc_req[0] <= tagged Valid tuple3(ALLOC_NO_OFFCHIP, mpri, False);
                            rg_lease_for_io      <= False;
                            rg_lease_rr          <= False;
                            rg_lease_state       <= LEASE_WAIT_LOCAL;
                            rg_ooo_wait_cnt      <= 0;
                        end else if ((rg_bank_snap.free_sram_sets <= mode_sram_thresh)
                                     && valueOf(BFS_DEPTH) > 0 && nbr != 0 && !rg_nbr_exhausted && !isValid(rg_mesh_sreq[0])) begin
                            rg_mesh_sreq[0]    <= tagged Valid tuple2(nbr, pack(msgReqSpace(px, py)));
                            rg_mesh_pend_cnt   <= popCount4(nbr);
                            rg_mesh_best_yes   <= tagged Invalid;
                            rg_mesh_best_dist  <= 255;
                            rg_lease_for_io    <= False;
                            rg_lease_rr        <= False;
                            rg_lease_state     <= LEASE_WAIT_MESH;
                        end else if (rg_io_ctrl.speculative_ooo_active && rg_ooo_wait_cnt < 64) begin
                            UInt#(7) nxt_w = rg_ooo_wait_cnt + 1;
                            rg_ooo_wait_cnt <= nxt_w;
                            if ((pack(nxt_w)[2:0] == 3'b000) && valueOf(BFS_DEPTH) > 0 && nbr != 0)
                                rg_nbr_exhausted <= False;
                        end else if (rg_bank_snap.can_alloc_elastic && !isValid(rg_bank_alloc_req[0])) begin
                            rg_bank_alloc_req[0] <= tagged Valid tuple3(ALLOC_ELASTIC_3TIER, mpri, False);
                            rg_lease_for_io      <= False;
                            rg_lease_rr          <= False;
                            rg_lease_state       <= LEASE_WAIT_LOCAL;
                            rg_nbr_exhausted     <= False;
                            rg_ooo_wait_cnt      <= 0;
                        end
                    end
                end
            end
        end else if (rg_lease_state == LEASE_WAIT_LOCAL) begin
            if (bank_alloc_rsp_q.notEmpty) begin
                let mrsp = bank_alloc_rsp_q.first;
                if (mrsp matches tagged Valid {.bh, .is_sram}) begin
                    PageHandle pg = bankToPageHandle(px, py, bh);
                    if (rg_lease_for_io) begin
                        if (io_ready_q.notFull) begin
                            bank_alloc_rsp_q.deq;
                            rw_sram_alloc_upd.wset(tuple2(bh, is_sram));
                            io_ready_q.enq(tuple2(pg, is_sram));
                            rg_io_live_pages[2] <= rg_io_live_pages[2] + 1;
                            rg_lease_state      <= LEASE_IDLE;
                        end
                    end else if (!rg_drain_mode_spares && mode_ready_q.notFull) begin
                        bank_alloc_rsp_q.deq;
                        rw_sram_alloc_upd.wset(tuple2(bh, is_sram));
                        mode_ready_q.enq(tuple3(pg, is_sram, !is_sram));
                        UInt#(5) nxt_rdy = rg_mode_rdy_cnt[1] + 1;
                        rg_mode_rdy_cnt[1] <= nxt_rdy;
                        Bool want_io_now = rg_io_ctrl.reservation_demand && !io_ready_q.notEmpty;
                        Bool can_pipe_pin = (rg_mode_pol == ALLOC_PIN_LOCAL) && rg_bank_snap.can_alloc_pin && (rg_bank_snap.free_sram_sets > 1);
                        Bool can_pipe_sram = (rg_mode_pol != ALLOC_PIN_LOCAL) && rg_bank_snap.can_alloc_no_oc && (rg_bank_snap.free_sram_sets > (eff_sram_res + 1));
                        if (mode_active_demand && !want_io_now && (nxt_rdy < mode_rdy_target) && !isValid(rg_bank_alloc_req[0])
                            && (can_pipe_pin || can_pipe_sram)) begin
                            VTMAllocPolicy ppol = (rg_mode_pol == ALLOC_PIN_LOCAL) ? ALLOC_PIN_LOCAL : ALLOC_NO_OFFCHIP;
                            rg_bank_alloc_req[0] <= tagged Valid tuple3(ppol, rg_mode_pri, False);
                            rg_lease_state       <= LEASE_WAIT_LOCAL;
                        end else begin
                            rg_lease_state <= LEASE_IDLE;
                        end
                    end else if (rg_drain_mode_spares && lease_surplus_free_q.notFull) begin
                        bank_alloc_rsp_q.deq;
                        rw_sram_alloc_upd.wset(tuple2(bh, is_sram));
                        do_surplus_enq = True;
                        surplus_pg     = pg;
                        rg_lease_state <= LEASE_IDLE;
                    end
                end else begin
                    // Pre-credited eviction started in bank server; retry once SRAM frees
                    bank_alloc_rsp_q.deq;
                    rg_lease_state <= LEASE_IDLE;
                end
            end
        end else begin
            // LEASE_WAIT_MESH: collect all expected RspSpace replies
            if (rg_mesh_pend_cnt > 0 && mesh_srsp_q.notEmpty && lease_surplus_free_q.notFull) begin
                let {rdir, rbits} = mesh_srsp_q.first;
                PMURspSpaceMsg rmsg = unpack(rbits);
                mesh_srsp_q.deq;
                rg_mesh_pend_cnt <= rg_mesh_pend_cnt - 1;
                if (rmsg.body matches tagged Valid .sp) begin
                    UInt#(8) mdist = vscManhattanDist(sp.loc.x, sp.loc.y, px, py);
                    if (rg_mesh_best_yes matches tagged Valid .cur_best) begin
                        PageHandle extra_pg = sp.loc;
                        if (mdist < rg_mesh_best_dist) begin
                            extra_pg          = cur_best;
                            rg_mesh_best_yes  <= tagged Valid sp.loc;
                            rg_mesh_best_dist <= mdist;
                            rg_mesh_best_dir  <= rdir;
                        end
                        if (!rg_lease_for_io && !rg_drain_mode_spares
                            && mode_ready_q.notFull && (rg_mode_rdy_cnt[1] + 1 < 16)) begin
                            mode_ready_q.enq(tuple3(extra_pg, False, False));
                            rg_mode_rdy_cnt[1]       <= rg_mode_rdy_cnt[1] + 1;
                            rg_borrowed_remote_pages <= rg_borrowed_remote_pages + 1;
                            rg_nbr_exhausted         <= False;
                            rg_ooo_wait_cnt          <= 0;
                        end else begin
                            do_surplus_enq = True;
                            surplus_pg     = extra_pg;
                        end
                    end else begin
                        rg_mesh_best_yes  <= tagged Valid sp.loc;
                        rg_mesh_best_dist <= mdist;
                        rg_mesh_best_dir  <= rdir;
                    end
                end
            end else if (rg_mesh_pend_cnt == 0) begin
                if (rg_mesh_best_yes matches tagged Valid .best_pg) begin
                    if (rg_lease_for_io) begin
                        if (io_ready_q.notFull) begin
                            io_ready_q.enq(tuple2(best_pg, False));
                            rg_io_live_pages[2]      <= rg_io_live_pages[2] + 1;
                            rg_borrowed_remote_pages <= rg_borrowed_remote_pages + 1;
                            rg_io_sticky_dir         <= tagged Valid rg_mesh_best_dir;
                            rg_mesh_best_yes         <= tagged Invalid;
                            rg_lease_state           <= LEASE_IDLE;
                        end
                    end else if (!rg_drain_mode_spares && mode_ready_q.notFull) begin
                        mode_ready_q.enq(tuple3(best_pg, False, False));
                        rg_mode_rdy_cnt[1]       <= rg_mode_rdy_cnt[1] + 1;
                        rg_borrowed_remote_pages <= rg_borrowed_remote_pages + 1;
                        rg_nbr_exhausted         <= False;
                        rg_ooo_wait_cnt          <= 0;
                        rg_mesh_best_yes         <= tagged Invalid;
                        rg_lease_state           <= LEASE_IDLE;
                    end else if (rg_drain_mode_spares && lease_surplus_free_q.notFull) begin
                        do_surplus_enq   = True;
                        surplus_pg       = best_pg;
                        rg_mesh_best_yes <= tagged Invalid;
                        rg_lease_state   <= LEASE_IDLE;
                    end
                end else begin
                    if (rg_lease_for_io) begin
                        if (rg_io_used_sticky)
                            rg_io_sticky_dir <= tagged Invalid;
                    end else begin
                        rg_nbr_exhausted <= True;
                    end
                    rg_lease_state <= LEASE_IDLE;
                end
            end
        end

        if (do_surplus_enq)
            lease_surplus_free_q.enq(surplus_pg);
    endrule

    // ========================================================================
    // Rule 3: Unified Page Deallocation & Mode Spare Drain
    // ========================================================================
    rule step_frees (!pw_mode_alloc_called
                     && (pw_mode_reset_called
                         || lease_surplus_free_q.notEmpty
                         || mode_retire_free_q.notEmpty
                         || io_retire_free_q.notEmpty
                         || mode_free_q.notEmpty
                         || io_free_q.notEmpty
                         || rg_drain_mode_spares
                         || (!mode_active_demand && suppress_idle_warm && rg_mode_rdy_cnt[0] > 0)
                         || (mode_active_demand && mode_ready_q.notEmpty
                             && !entryMatchesPolicy(tpl_1(mode_ready_q.first), tpl_2(mode_ready_q.first),
                                                    tpl_3(mode_ready_q.first), rg_mode_pol))));
        Bool have_free = False;
        Bit#(3) fsrc   = 0; // 1=surplus, 2=mode_ret, 3=io_ret, 4=mode_free, 5=io_free, 6=drain_spare
        PageHandle fpg = ?;
        Bool dec_io    = False;

        if (pw_mode_reset_called) begin
            if (mode_ready_q.notEmpty)
                rg_drain_mode_spares <= True;
        end else if (lease_surplus_free_q.notEmpty) begin
            have_free = True;
            fsrc      = 3'd1;
            fpg       = lease_surplus_free_q.first;
        end else if (mode_retire_free_q.notEmpty) begin
            have_free = True;
            fsrc      = 3'd2;
            fpg       = mode_retire_free_q.first;
        end else if (io_retire_free_q.notEmpty) begin
            have_free = True;
            fsrc      = 3'd3;
            fpg       = io_retire_free_q.first;
            dec_io    = True;
        end else if (mode_free_q.notEmpty) begin
            have_free = True;
            fsrc      = 3'd4;
            fpg       = mode_free_q.first;
        end else if (io_free_q.notEmpty) begin
            have_free = True;
            fsrc      = 3'd5;
            fpg       = io_free_q.first;
            dec_io    = True;
        end else if (rg_drain_mode_spares) begin
            if (!mode_ready_q.notEmpty) begin
                rg_drain_mode_spares <= False;
            end else begin
                let {spg, ssram, soc} = mode_ready_q.first;
                Bool keep_warm = !mode_active_demand && !suppress_idle_warm
                              && (rg_mode_rdy_cnt[0] == 1)
                              && isPageLocal(spg) && ssram && !soc;
                Bool match_now = mode_active_demand && entryMatchesPolicy(spg, ssram, soc, rg_mode_pol);
                if (keep_warm || match_now) begin
                    rg_drain_mode_spares <= False;
                end else begin
                    have_free = True;
                    fsrc      = 3'd6;
                    fpg       = spg;
                end
            end
        end else if (!mode_active_demand && suppress_idle_warm && rg_mode_rdy_cnt[0] > 0) begin
            rg_drain_mode_spares <= True;
        end else if (mode_active_demand && mode_ready_q.notEmpty) begin
            let {hpg, hsram, hoc} = mode_ready_q.first;
            if (!entryMatchesPolicy(hpg, hsram, hoc, rg_mode_pol)) begin
                have_free = True;
                fsrc      = 3'd6;
                fpg       = hpg;
            end
        end

        if (have_free) begin
            Bool can_commit = False;
            if (isPageLocal(fpg)) begin
                if (bank_free_q.notFull && free_sram_clr_q.notFull) begin
                    BankHandle bh = pageHandleToBank(fpg);
                    bank_free_q.enq(bh);
                    free_sram_clr_q.enq(bh);
                    can_commit = True;
                end
            end else begin
                if (mesh_dealloc_q.notFull) begin
                    mesh_dealloc_q.enq(pack(msgDealloc(px, py, fpg, fpg.x, fpg.y)));
                    can_commit = True;
                end
            end

            if (can_commit) begin
                if (dec_io)
                    rg_io_live_pages[1] <= rg_io_live_pages[1] - 1;
                if (fsrc == 3'd1)      lease_surplus_free_q.deq;
                else if (fsrc == 3'd2) mode_retire_free_q.deq;
                else if (fsrc == 3'd3) io_retire_free_q.deq;
                else if (fsrc == 3'd4) mode_free_q.deq;
                else if (fsrc == 3'd5) io_free_q.deq;
                else begin
                    mode_ready_q.deq;
                    rg_mode_rdy_cnt[0] <= rg_mode_rdy_cnt[0] - 1;
                end
            end
        end
    endrule

    // ========================================================================
    // Rule 4: Ordered Writes, RMWs, and Link/Seal Updates (Mode <-> IO RR)
    // ========================================================================
    rule step_writes_and_seals (rg_inited && (rg_mode_mut_cnt != 0 || rg_io_mut_cnt != 0));
        Bool mode_ne = (rg_mode_mut_cnt != 0);
        Bool io_ne   = (rg_io_mut_cnt != 0);
        Bool pick_mode = mode_ne && (!io_ne || !rg_mut_rr);
        UInt#(3) h0 = pick_mode ? rg_mode_mut_head : rg_io_mut_head;
        UInt#(3) h1 = h0 + 1;
        UInt#(4) c_cnt = pick_mode ? rg_mode_mut_cnt : rg_io_mut_cnt;
        VscMutWork w  = pick_mode ? mode_mut_buf[h0] : io_mut_buf[h0];
        VscMutWork w2 = pick_mode ? mode_mut_buf[h1] : io_mut_buf[h1];
        PageHandle pg  = w.slot.page;
        PageHandle pg2 = w2.slot.page;
        Bool loc  = isPageLocal(pg);
        Bool loc2 = isPageLocal(pg2);

        Bool do_fupd = False;
        LocalBankFooterUpdBits fupd_bits = ?;
        Bool do_bwr  = False;
        LocalBankWriteReqBits  bwr_bits  = ?;
        Bool do_noc  = False;
        PMUNocBits             noc_bits  = ?;
        UInt#(2) pop_n = 0;

        if (w.is_link_seal) begin
            if (loc) begin
                if (bank_fupd_q.notFull && bank_fupd_is_mode_q.notFull) begin
                    do_fupd = True;
                    fupd_bits = pack(LocalBankFooterUpd {
                        handle:        pageHandleToBank(pg),
                        idx:           w.slot.offset,
                        next_page:     w.next_page,
                        terminal_none: w.terminal_none,
                        seal_evict:    w.seal_evict,
                        evict_pri:     w.evict_pri
                    });
                    pop_n = 1;
                end
            end else begin
                if (mesh_noc_out_q.notFull) begin
                    PMUNocMsg cmsg = encodeRemoteLinkOrCloseMsg(
                        px, py, pg, w.slot.offset, w.next_page, w.terminal_none, w.evict_pri
                    );
                    do_noc   = True;
                    noc_bits = pack(cmsg);
                    pop_n    = 1;
                end
            end

            // Dual-pop page-boundary link_or_seal(prev_pg) + write(new_pg@0) in 1 cycle across CF ports!
            if (pop_n == 1 && (c_cnt >= 2) && !w2.is_link_seal && (pg2 != pg)) begin
                if (loc2) begin
                    if (bank_wr_q.notFull && bank_wr_is_mode_q.notFull) begin
                        do_bwr = True;
                        bwr_bits = pack(LocalBankWriteReq {
                            handle:        pageHandleToBank(pg2),
                            offset:        w2.slot.offset,
                            tile:          w2.tile,
                            rmw_op:        w2.rmw_op,
                            page_complete: w2.page_complete,
                            terminal_none: w2.terminal_none,
                            next_page:     w2.next_page,
                            evict_pri:     w2.evict_pri
                        });
                        pop_n = 2;
                    end
                end else if (!do_noc && w2.rmw_op.kind == RMW_OVERWRITE && mesh_noc_out_q.notFull) begin
                    VPStorageLoc sloc2 = VPStorageLoc {
                        x: pg2.x, y: pg2.y, vp: pg2.vp, idx: unpack(w2.slot.offset)
                    };
                    Maybe#(VPStorageLoc) snxt2 = tagged Invalid;
                    if (w2.next_page matches tagged Valid .np2)
                        snxt2 = tagged Valid VPStorageLoc { x: np2.x, y: np2.y, vp: np2.vp, idx: 7 };
                    PMUNocMsg smsg2 = msgStore(
                        px, py, sloc2, w2.tile, snxt2, pg2.x, pg2.y,
                        w2.terminal_none, unpack(zeroExtend(w2.evict_pri))
                    );
                    do_noc   = True;
                    noc_bits = pack(smsg2);
                    pop_n    = 2;
                end
            end
        end else begin
            // Write or RMW
            if (loc) begin
                if (bank_wr_q.notFull && bank_wr_is_mode_q.notFull) begin
                    do_bwr = True;
                    bwr_bits = pack(LocalBankWriteReq {
                        handle:        pageHandleToBank(pg),
                        offset:        w.slot.offset,
                        tile:          w.tile,
                        rmw_op:        w.rmw_op,
                        page_complete: w.page_complete,
                        terminal_none: w.terminal_none,
                        next_page:     w.next_page,
                        evict_pri:     w.evict_pri
                    });
                    pop_n = 1;
                end
            end else if (w.rmw_op.kind == RMW_OVERWRITE) begin
                if (mesh_noc_out_q.notFull) begin
                    VPStorageLoc sloc = VPStorageLoc {
                        x: pg.x, y: pg.y, vp: pg.vp, idx: unpack(w.slot.offset)
                    };
                    Maybe#(VPStorageLoc) snxt = tagged Invalid;
                    if (w.next_page matches tagged Valid .np)
                        snxt = tagged Valid VPStorageLoc { x: np.x, y: np.y, vp: np.vp, idx: 7 };
                    PMUNocMsg smsg = msgStore(
                        px, py, sloc, w.tile, snxt, pg.x, pg.y,
                        w.terminal_none, unpack(zeroExtend(w.evict_pri))
                    );
                    do_noc   = True;
                    noc_bits = pack(smsg);
                    pop_n    = 1;
                end
            end else begin
                // Remote atomic accumulation RMW (16-slot duplicate-free window)
                VPStorageLoc rloc = VPStorageLoc {
                    x: pg.x, y: pg.y, vp: pg.vp, idx: unpack(w.slot.offset)
                };
                Bool dup_live  = False;
                Bool have_free = False;
                Bit#(4) fslot  = 0;
                for (Integer i = 0; i < 16; i = i + 1) begin
                    if (rem_accum_valid[i][1]) begin
                        if (rem_accum_loc[i] == rloc)
                            dup_live = True;
                    end else if (!have_free) begin
                        have_free = True;
                        fslot     = fromInteger(i);
                    end
                end
                if (!dup_live && have_free && mesh_noc_out_q.notFull) begin
                    for (Integer i = 0; i < 16; i = i + 1) begin
                        if (fslot == fromInteger(i)) begin
                            rem_accum_valid[i][1] <= True;
                            rem_accum_loc[i]      <= rloc;
                        end
                    end
                    rg_rem_accum_inflight[2] <= rg_rem_accum_inflight[2] + 1;
                    PMUNocMsg amsg = PMUNocMsg {
                        hdr:             mkHdr(px, py, pg.x, pg.y),
                        operation:       encodeNocRmwKind(w.rmw_op.kind),
                        needs_successor: !w.terminal_none,
                        is_load:         False,
                        body: MsgStoreLoad {
                            data:       w.tile,
                            loc:        rloc,
                            next:       tagged Invalid,
                            eos:        w.terminal_none,
                            store_rank: unpack(zeroExtend(w.evict_pri))
                        }
                    };
                    do_noc   = True;
                    noc_bits = pack(amsg);
                    pop_n    = 1;
                end
            end
        end

        if (do_fupd) begin
            bank_fupd_q.enq(fupd_bits);
            bank_fupd_is_mode_q.enq(pick_mode);
            if (pick_mode)
                pw_mode_fupd_enq.send();
        end
        if (do_bwr) begin
            bank_wr_q.enq(bwr_bits);
            bank_wr_is_mode_q.enq(pick_mode);
            if (pick_mode)
                pw_mode_bwr_enq.send();
        end
        if (do_noc)
            mesh_noc_out_q.enq(noc_bits);

        if (pop_n != 0) begin
            if (pick_mode) begin
                pw_mode_mut_pop.send();
                if (pop_n == 2)
                    pw_mode_mut_pop2.send();
                rg_mut_rr <= True;
            end else begin
                pw_io_mut_pop.send();
                if (pop_n == 2)
                    pw_io_mut_pop2.send();
                rg_mut_rr <= False;
            end
        end
    endrule

    // ========================================================================
    // Rule 5: Read & Footer-Prefetch Dispatch (Local Bank vs Remote ReqData)
    // ========================================================================
    rule step_reads_and_footers (rg_inited && (mode_rd_q.notEmpty || io_rd_q.notEmpty
                                               || io_chain_rd_q.notEmpty
                                               || mode_ftr_req_q.notEmpty || io_ftr_req_q.notEmpty
                                               || io_fb_req_q.notEmpty));
        Bool has_mesh_req = False;
        PMUReqDataBits mesh_req_bits = ?;

        // 1. Prioritize BankPageFooter Link-TLB / Barbell batch prefetch requests over data reads on mesh_req_data_q
        //    so proactive chain-ahead prefetches launch immediately without waiting for data reads to stall!
        LocalBankWriteReq pend_bwr = unpack(bank_wr_q.first);
        PMUNocMsg pend_noc = unpack(mesh_noc_out_q.first);
        Bit#(16) rem_acc_mask = 0;
        for (Integer i = 0; i < 16; i = i + 1)
            rem_acc_mask[i] = pack(rem_accum_valid[i][0]);
        Vector#(16, VPStorageLoc) rem_acc_locs = readVReg(rem_accum_loc);

        PageHandle m_ftr_pg = mode_ftr_req_q.first;
        PageHandle i_ftr_pg = io_ftr_req_q.first;
        IoFooterBatchReq i_fb_req = unpack(io_fb_req_q.first);
        Bool m_ftr_rdy = mode_ftr_req_q.notEmpty
            && !hasMutBufHazard(readVReg(mode_mut_buf), rg_mode_mut_head, rg_mode_mut_cnt, m_ftr_pg, True)
            && !(!isPageLocal(m_ftr_pg) && (hasRemoteAccumHazard(rem_acc_mask, rem_acc_locs, m_ftr_pg)
                                            || (mesh_noc_out_q.notEmpty && sameRemoteNocPage(pend_noc, m_ftr_pg))));
        Bool i_ftr_rdy = io_ftr_req_q.notEmpty
            && !hasMutBufHazard(readVReg(io_mut_buf), rg_io_mut_head, rg_io_mut_cnt, i_ftr_pg, True)
            && !(!isPageLocal(i_ftr_pg) && (hasRemoteAccumHazard(rem_acc_mask, rem_acc_locs, i_ftr_pg)
                                            || (mesh_noc_out_q.notEmpty && sameRemoteNocPage(pend_noc, i_ftr_pg))));
        Bool i_fb_rdy = io_fb_req_q.notEmpty
            && !hasMutBufHazard(readVReg(io_mut_buf), rg_io_mut_head, rg_io_mut_cnt, i_fb_req.start_page, True)
            && !(isPageLocal(i_fb_req.start_page) && bank_wr_q.notEmpty && (pend_bwr.handle == pageHandleToBank(i_fb_req.start_page)))
            && !(!isPageLocal(i_fb_req.start_page) && (hasRemoteAccumHazard(rem_acc_mask, rem_acc_locs, i_fb_req.start_page)
                                                       || (mesh_noc_out_q.notEmpty && sameRemoteNocPage(pend_noc, i_fb_req.start_page))));
        if (m_ftr_rdy || i_ftr_rdy) begin
            Bool ftr_io = !m_ftr_rdy;
            PageHandle fpg = ftr_io ? io_ftr_req_q.first : mode_ftr_req_q.first;
            if (isPageLocal(fpg)) begin
                if (bank_ftr_req_q.notFull) begin
                    bank_ftr_req_q.enq(tuple2(pageHandleToBank(fpg), ftr_io));
                    if (ftr_io) io_ftr_req_q.deq; else mode_ftr_req_q.deq;
                end
            end else begin
                if (mesh_req_data_q.notFull) begin
                    has_mesh_req  = True;
                    mesh_req_bits = pack(encodeRemoteFooterPrefetchReq(px, py, fpg, ftr_io));
                    if (ftr_io) io_ftr_req_q.deq; else mode_ftr_req_q.deq;
                end
            end
        end else if (i_fb_rdy) begin
            if (isPageLocal(i_fb_req.start_page)) begin
                if (bank_fb_req_q.notFull) begin
                    bank_fb_req_q.enq(pack(i_fb_req));
                    io_fb_req_q.deq;
                end
            end else if (mesh_req_data_q.notFull) begin
                has_mesh_req  = True;
                mesh_req_bits = pack(encodeRemoteFooterBatchReq(px, py, i_fb_req));
                io_fb_req_q.deq;
            end
        end

        // 2. Dispatch data read request (fair RR between Mode and IO; local bank_rd_q runs in parallel with remote footer req!)
        PageHandle m_rd_pg = tpl_1(mode_rd_q.first).page;
        PageHandle i_rd_pg = tpl_1(io_rd_q.first).page;
        Bool m_rd_rdy = mode_rd_q.notEmpty
            && !hasMutBufHazard(readVReg(mode_mut_buf), rg_mode_mut_head, rg_mode_mut_cnt, m_rd_pg, False)
            && !(isPageLocal(m_rd_pg) && bank_wr_q.notEmpty && (pend_bwr.handle == pageHandleToBank(m_rd_pg)))
            && !(!isPageLocal(m_rd_pg) && (hasRemoteAccumHazard(rem_acc_mask, rem_acc_locs, m_rd_pg)
                                           || (mesh_noc_out_q.notEmpty && sameRemoteNocPage(pend_noc, m_rd_pg))));
        Bool i_rd_rdy = io_rd_q.notEmpty
            && !hasMutBufHazard(readVReg(io_mut_buf), rg_io_mut_head, rg_io_mut_cnt, i_rd_pg, False)
            && !(isPageLocal(i_rd_pg) && bank_wr_q.notEmpty && (pend_bwr.handle == pageHandleToBank(i_rd_pg)))
            && !(!isPageLocal(i_rd_pg) && (hasRemoteAccumHazard(rem_acc_mask, rem_acc_locs, i_rd_pg)
                                           || (mesh_noc_out_q.notEmpty && sameRemoteNocPage(pend_noc, i_rd_pg))));

        if (m_rd_rdy || i_rd_rdy) begin
            Bool pick_mode = m_rd_rdy && (!i_rd_rdy || !rg_rd_rr);
            let {slot, rtag} = pick_mode ? mode_rd_q.first : io_rd_q.first;
            if (isPageLocal(slot.page)) begin
                if (bank_rd_q.notFull) begin
                    bank_rd_q.enq(tuple3(pageHandleToBank(slot.page), slot.offset, rtag));
                    if (pick_mode) begin mode_rd_q.deq; rg_rd_rr <= True; end
                    else           begin io_rd_q.deq;   rg_rd_rr <= False; end
                end
            end else if (!has_mesh_req) begin
                if (mesh_req_data_q.notFull) begin
                    has_mesh_req  = True;
                    mesh_req_bits = pack(encodeRemoteDataReq(px, py, slot, rtag));
                    if (pick_mode) begin mode_rd_q.deq; rg_rd_rr <= True; end
                    else           begin io_rd_q.deq;   rg_rd_rr <= False; end
                end
            end
        end

        // 3. Dispatch donor-side chained CH_IO burst read once all pending IO writes/NoC stores have launched
        if (!has_mesh_req && io_chain_rd_q.notEmpty && mesh_req_data_q.notFull
            && (rg_io_mut_cnt == 0) && !mesh_noc_out_q.notEmpty && (rg_rem_accum_inflight[0] == 0)) begin
            let {cpg, cslot, cpm1} = io_chain_rd_q.first;
            io_chain_rd_q.deq;
            has_mesh_req  = True;
            mesh_req_bits = pack(encodeRemoteChainReadReq(px, py, cpg, cslot, cpm1));
        end

        if (has_mesh_req)
            mesh_req_data_q.enq(mesh_req_bits);
    endrule

    // ========================================================================
    // Rule 6: Single Canonical Response Capture (ROB + Footers + AccumAcks)
    // ========================================================================
    rule capture_responses (bank_rd_rsp_q.notEmpty || mesh_load_rsp_q.notEmpty
                            || bank_ftr_rsp_q.notEmpty || bank_fb_rsp_q.notEmpty
                            || mesh_accum_ack_q.notEmpty);
        Bool has_rob_wr      = False;
        RobTag rob_wr_tag    = 0;
        PMUTaggedTileBits rob_wr_tile = 0;

        Bool has_mftr_enq    = False;
        PageFooterRspBits mftr_bits = 0;
        Bool has_iftr_enq    = False;
        PageFooterRspBits iftr_bits = 0;
        Bool has_ifb_enq     = False;
        IoFooterBatchRspBits ifb_bits = 0;

        // 1. Capture local bank data read or remote NoC load/footer response
        if (bank_rd_rsp_q.notEmpty) begin
            LocalBankReadRsp lrsp = unpack(bank_rd_rsp_q.first);
            bank_rd_rsp_q.deq;
            has_rob_wr  = True;
            rob_wr_tag  = lrsp.tag;
            rob_wr_tile = pack(lrsp.tile);
        end else if (mesh_load_rsp_q.notEmpty) begin
            PMUNocMsg nm = unpack(mesh_load_rsp_q.first);
            if (isRemoteFooterBatchRsp(nm)) begin
                if (io_fb_rsp_q.notFull) begin
                    mesh_load_rsp_q.deq;
                    has_ifb_enq = True;
                    ifb_bits    = pack(decodeRemoteFooterBatchRsp(nm));
                end
            end else if (isRemoteFooterPrefetchRsp(nm)) begin
                Bool is_io = decodeRemoteFooterRspIsIO(nm);
                PageFooterRsp frsp = decodeRemoteRspFooter(nm);
                if (is_io && io_ftr_rsp_q.notFull) begin
                    mesh_load_rsp_q.deq;
                    has_iftr_enq = True;
                    iftr_bits    = pack(frsp);
                end else if (!is_io && mode_ftr_rsp_q.notFull) begin
                    mesh_load_rsp_q.deq;
                    has_mftr_enq = True;
                    mftr_bits    = pack(frsp);
                end
            end else if (isRemoteChainLoadRsp(nm)) begin
                Bool is_last = isRemoteChainLoadLast(nm);
                if (!is_last || io_chain_done_q.notFull) begin
                    mesh_load_rsp_q.deq;
                    UInt#(5) cslot = decodeRemoteChainRspSlot(nm);
                    PageHandle bpg = decodeRemoteChainRspPage(nm);
                    FrameOffset boff = decodeRemoteChainRspOff(nm);
                    Maybe#(PageHandle) m_nxt = tagged Invalid;
                    if (boff == 7) begin
                        if (nm.body.next matches tagged Valid .nl)
                            m_nxt = tagged Valid (VPReference { x: nl.x, y: nl.y, vp: nl.vp });
                    end
                    // Never free the burst's last page on retire unless its successor is already known;
                    // otherwise PMUOoOPrefetchAG retains last_pg in rg_read_need_next to resolve/free it safely.
                    Bool free_this_pg = rg_io_ch_free_ret && (boff == 7) && (!is_last || isValid(m_nxt));
                    has_rob_wr  = True;
                    rob_wr_tag  = { 1'b1, pack(cslot) };
                    rob_wr_tile = pack(nm.body.data);
                    for (Integer i = 0; i < 32; i = i + 1) begin
                        if (cslot == fromInteger(i)) begin
                            io_rob_page[i]        <= bpg;
                            io_rob_free_on_ret[i] <= free_this_pg;
                        end
                    end
                    if (is_last) begin
                        UInt#(6) served = zeroExtend(cslot - rg_io_ch_base) + 1;
                        UInt#(6) unused = rg_io_ch_resv - served;
                        rg_io_rob_tail[0] <= rg_io_ch_base + truncate(served);
                        rg_io_rob_occ[1]  <= rg_io_rob_occ[1] - unused;
                        io_chain_done_q.enq(tuple3(served, bpg, m_nxt));
                        rg_io_ch_inflight[0] <= False;
                    end
                end
            end else begin
                mesh_load_rsp_q.deq;
                has_rob_wr  = True;
                rob_wr_tag  = decodeRemoteRspRobTag(nm);
                rob_wr_tile = pack(nm.body.data);
            end
        end

        // 2. Capture local BankPageFooter response if footer queue not used above
        if (bank_ftr_rsp_q.notEmpty) begin
            let {bh, is_io, fbits} = bank_ftr_rsp_q.first;
            PageFooterRsp frsp = PageFooterRsp {
                page:   bankToPageHandle(px, py, bh),
                footer: unpack(fbits)
            };
            if (is_io && !has_iftr_enq && io_ftr_rsp_q.notFull) begin
                bank_ftr_rsp_q.deq;
                has_iftr_enq = True;
                iftr_bits    = pack(frsp);
            end else if (!is_io && !has_mftr_enq && mode_ftr_rsp_q.notFull) begin
                bank_ftr_rsp_q.deq;
                has_mftr_enq = True;
                mftr_bits    = pack(frsp);
            end
        end

        if (!has_ifb_enq && bank_fb_rsp_q.notEmpty && io_fb_rsp_q.notFull) begin
            bank_fb_rsp_q.deq;
            has_ifb_enq = True;
            ifb_bits    = bank_fb_rsp_q.first;
        end

        // 3. Commit single ROB write & GH #75 non-SRAM completion refunds
        if (has_rob_wr) begin
            rob_data_rf.upd(rob_wr_tag, rob_wr_tile);
            if (rob_wr_tag[5] == 1'b0) begin
                Bit#(5) slot5 = rob_wr_tag[4:0];
                rg_mode_rob_rdy[1] <= rg_mode_rob_rdy[1] | (32'd1 << slot5);
                if (mode_rob_need_chunk_ref[slot5])
                    rg_chunk_refunds[1] <= rg_chunk_refunds[1] + 1;
                if (mode_rob_need_tile_ref[slot5])
                    rg_tile_refunds[1] <= rg_tile_refunds[1] + 1;
            end else begin
                Bit#(5) slot5 = rob_wr_tag[4:0];
                rg_io_rob_rdy[1] <= rg_io_rob_rdy[1] | (32'd1 << slot5);
            end
        end

        if (has_mftr_enq) mode_ftr_rsp_q.enq(mftr_bits);
        if (has_iftr_enq) io_ftr_rsp_q.enq(iftr_bits);
        if (has_ifb_enq)  io_fb_rsp_q.enq(ifb_bits);

        // 4. Retire incoming remote accumulation completion acks
        if (mesh_accum_ack_q.notEmpty) begin
            PMUAccumCompletion ac = unpack(mesh_accum_ack_q.first);
            mesh_accum_ack_q.deq;
            Bool matched = False;
            for (Integer i = 0; i < 16; i = i + 1) begin
                if (!matched && rem_accum_valid[i][0] && rem_accum_loc[i] == ac.loc) begin
                    rem_accum_valid[i][0] <= False;
                    matched = True;
                end
            end
            if (matched && rg_rem_accum_inflight[1] > 0)
                rg_rem_accum_inflight[1] <= rg_rem_accum_inflight[1] - 1;
        end
    endrule

    // Helper predicates for Mode cut-through & phase drain (isolated from CH_IO writes)
    function Bool calcModeVtmInflightZero();
        return (rg_mode_mut_cnt == 0)
            && (rg_mode_bank_wr_cnt == 0)
            && (rg_mode_fupd_cnt == 0)
            && !rg_local_wr_pipe
            && !rg_local_fupd_pipe
            && !rg_bank_snap.rmw_busy
            && (rg_rem_accum_inflight[0] == 0);
    endfunction

    // ========================================================================
    // Interface Definitions
    // ========================================================================
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy, Bit#(NUM_DIRS) cross_dirs);
        rg_ox         <= ox;
        rg_oy         <= oy;
        rg_cross_dirs <= cross_dirs;
    endmethod

    method UInt#(32) total_borrowed_remote_pages() = rg_borrowed_remote_pages;

    interface LocalBankClientPortIfc to_local_bank;
        method Action put_status_snap(LocalBankStatusSnapBits snap_bits);
            rg_bank_snap <= unpack(snap_bits);
        endmethod
        method PrefetchReserveCfgBits reserve_cfg_out() = pack(rg_io_ctrl.reserve_cfg);
        method Bool active_store_busy_out() = sideband_mode_demand;
        method Bool has_alloc_req() = isValid(rg_bank_alloc_req[1]);
        method Tuple3#(VTMAllocPolicy, EvictPri, Bool) peek_alloc_req() = fromMaybe(?, rg_bank_alloc_req[1]);
        method Action put_alloc_rsp(Maybe#(Tuple2#(BankHandle, Bool)) rsp) if (isValid(rg_bank_alloc_req[1]) && bank_alloc_rsp_q.notFull);
            rg_bank_alloc_req[1] <= tagged Invalid;
            bank_alloc_rsp_q.enq(rsp);
        endmethod
        interface free_req       = vscFifofToGet(bank_free_q);
        method Bool has_write_req() = bank_wr_q.notEmpty;
        method LocalBankWriteReqBits peek_write_req() = bank_wr_q.first;
        method Action ack_write_req() if (bank_wr_q.notEmpty && bank_wr_is_mode_q.notEmpty);
            Bool was_mode = bank_wr_is_mode_q.first;
            bank_wr_q.deq;
            bank_wr_is_mode_q.deq;
            if (was_mode)
                pw_bank_wr_acked.send();
        endmethod
        interface Get footer_upd_req;
            method ActionValue#(LocalBankFooterUpdBits) get() if (bank_fupd_q.notEmpty && bank_fupd_is_mode_q.notEmpty);
                let v = bank_fupd_q.first;
                Bool was_mode = bank_fupd_is_mode_q.first;
                bank_fupd_q.deq;
                bank_fupd_is_mode_q.deq;
                if (was_mode)
                    pw_mode_fupd_acked.send();
                return v;
            endmethod
        endinterface
        method Bool has_rd_req() = bank_rd_q.notEmpty;
        method Tuple3#(BankHandle, FrameOffset, RobTag) peek_rd_req() = bank_rd_q.first;
        method Action ack_rd_req() if (bank_rd_q.notEmpty);
            bank_rd_q.deq;
        endmethod
        method Bool can_put_rd_rsp() = bank_rd_rsp_q.notFull;
        method Action put_rd_rsp(LocalBankReadRspBits rsp_bits) if (bank_rd_rsp_q.notFull);
            bank_rd_rsp_q.enq(rsp_bits);
        endmethod
        interface footer_rd_req  = vscFifofToGet(bank_ftr_req_q);
        method Bool can_put_footer_rsp() = bank_ftr_rsp_q.notFull;
        method Action put_footer_rsp(Tuple3#(BankHandle, Bool, BankPageFooterBits) rsp) if (bank_ftr_rsp_q.notFull);
            bank_ftr_rsp_q.enq(rsp);
        endmethod
        interface footer_batch_rd_req = vscFifofToGet(bank_fb_req_q);
        method Bool can_put_footer_batch_rsp() = bank_fb_rsp_q.notFull;
        method Action put_footer_batch_rsp(IoFooterBatchRspBits rsp_bits) if (bank_fb_rsp_q.notFull);
            bank_fb_rsp_q.enq(rsp_bits);
        endmethod
        method Action notify_evicted_handle(BankHandle eh);
            w_evicted_vp <= tagged Valid bankToPageHandle(px, py, eh);
            if (evict_upd_q.notFull)
                evict_upd_q.enq(eh);
        endmethod
    endinterface

    interface SpillMeshClientPortIfc to_mesh_router;
        method Bool has_space_req() = isValid(rg_mesh_sreq[1]);
        method Tuple2#(Bit#(NUM_DIRS), PMUReqSpaceBits) peek_space_req() = fromMaybe(?, rg_mesh_sreq[1]);
        method Action ack_space_req() if (isValid(rg_mesh_sreq[1]));
            rg_mesh_sreq[1] <= tagged Invalid;
        endmethod
        method Bool can_put_space_rsp() = mesh_srsp_q.notFull;
        method Action put_space_rsp(Tuple2#(Bit#(2), PMURspSpaceBits) rsp) if (mesh_srsp_q.notFull);
            mesh_srsp_q.enq(rsp);
        endmethod
        interface dealloc_out  = vscFifofToGet(mesh_dealloc_q);
        interface req_data_out = vscFifofToGet(mesh_req_data_q);
        interface noc_out      = vscFifofToGet(mesh_noc_out_q);
        interface load_rsp_in  = vscFifofToPut(mesh_load_rsp_q);
        interface accum_ack_in = vscFifofToPut(mesh_accum_ack_q);
    endinterface

    interface VSCModeServerPortIfc portMode;
        method Bit#(4) can_alloc_mode_mask();
            Bit#(4) m = 0;
            if (rg_inited && !rg_drain_mode_spares && mode_ready_q.notEmpty) begin
                let {pg, sram, oc} = mode_ready_q.first;
                for (Integer i = 0; i < 4; i = i + 1) begin
                    if (entryMatchesPolicy(pg, sram, oc, unpack(fromInteger(i))))
                        m[i] = 1'b1;
                end
            end
            return m;
        endmethod

        method ActionValue#(PageHandle) alloc_mode_page(VTMAllocPolicy pol, EvictPri pri);
            PageHandle pg = unpack(0);
            if (!rg_drain_mode_spares && mode_ready_q.notEmpty) begin
                pw_mode_alloc_called.send();
                rw_mode_alloc_cfg.wset(tuple2(pol, pri));
                pg = tpl_1(mode_ready_q.first);
                mode_ready_q.deq;
                rg_mode_rdy_cnt[0] <= rg_mode_rdy_cnt[0] - 1;
            end
            return pg;
        endmethod

        method Action free_mode_page(PageHandle page) if (mode_free_q.notFull);
            mode_free_q.enq(page);
        endmethod

        method Bool write_ready(PageHandle page, VTMRmwKind kind);
            Bool rem_rmw = !isPageLocal(page) && (kind != RMW_OVERWRITE);
            return rg_inited && (rg_mode_mut_cnt <= 6) && (!rem_rmw || rg_rem_accum_inflight[0] < 15);
        endmethod

        method Action write_slot(PageSlotId slot, PMUTaggedTileBits tile_bits,
                                 VTMRmwOpBits rmw_bits, Bool page_complete,
                                 Bool terminal_none, EvictPri pri);
            if (rg_mode_mut_cnt <= 6) begin
                rw_mode_write_pri.wset(pri);
                rw_mode_write.wset(VscMutWork {
                    is_link_seal:  False,
                    slot:          slot,
                    tile:          unpack(tile_bits),
                    rmw_op:        unpack(rmw_bits),
                    page_complete: page_complete,
                    terminal_none: terminal_none,
                    next_page:     tagged Invalid,
                    seal_evict:    page_complete,
                    evict_pri:     pri
                });
            end
        endmethod

        method Bool can_link_or_seal_mode_page(PageHandle page) = rg_inited && (rg_mode_mut_cnt <= 6);

        method Action link_or_seal_page(PageHandle page, FrameOffset idx,
                                        Maybe#(PageHandle) next_page, Bool terminal_none,
                                        Bool seal_evict, EvictPri pri);
            if (rg_mode_mut_cnt <= 6) begin
                rw_mode_lseal.wset(VscMutWork {
                    is_link_seal:  True,
                    slot:          PageSlotId { page: page, offset: idx },
                    tile:          unpack(0),
                    rmw_op:        rmwOverwrite(),
                    page_complete: False,
                    terminal_none: terminal_none,
                    next_page:     next_page,
                    seal_evict:    seal_evict,
                    evict_pri:     pri
                });
            end
        endmethod

        method Bool is_onchip_sram(PageHandle page) = isPageOnchipSram(page);

        method Bool can_request_mode_footer() = rg_inited && mode_ftr_req_q.notFull;
        method Action request_mode_footer(PageHandle page);
            if (mode_ftr_req_q.notFull)
                mode_ftr_req_q.enq(page);
        endmethod
        method Bool has_mode_footer_rsp() = mode_ftr_rsp_q.notEmpty;
        method PageFooterRspBits peek_mode_footer_rsp() = mode_ftr_rsp_q.first;
        method Action ack_mode_footer_rsp() if (mode_ftr_rsp_q.notEmpty);
            mode_ftr_rsp_q.deq;
        endmethod

        method Bool can_issue_mode_read(PageHandle page) = rg_inited && mode_rd_q.notFull;

        method Action issue_mode_read(PageSlotId slot, ChRobSlot mode_tag,
                                      Bool free_page_on_retire, Bool is_final_chunk_refund,
                                      Bool is_final_par_tile_refund);
            if (mode_rd_q.notFull) begin
                Bool on_sram = isPageOnchipSram(slot.page);
                RobTag rtag = { 1'b0, mode_tag };
                rg_mode_rob_busy[1] <= rg_mode_rob_busy[1] | (32'd1 << mode_tag);
                for (Integer i = 0; i < 32; i = i + 1) begin
                    if (mode_tag == fromInteger(i)) begin
                        mode_rob_page[i]           <= slot.page;
                        mode_rob_free_on_ret[i]    <= free_page_on_retire;
                        mode_rob_need_chunk_ref[i] <= (!on_sram && is_final_chunk_refund);
                        mode_rob_need_tile_ref[i]  <= (!on_sram && is_final_par_tile_refund);
                    end
                end
                mode_rd_q.enq(tuple2(slot, rtag));
            end
        endmethod

        method Bool mode_resp_valid(ChRobSlot head_tag) = (rg_mode_rob_rdy[0][head_tag] == 1'b1);
        method PMUTaggedTileBits mode_resp_peek(ChRobSlot head_tag) = rob_data_rf.sub({ 1'b0, head_tag });
        method Action mode_resp_ack(ChRobSlot head_tag) if (mode_retire_free_q.notFull);
            Bit#(32) clr = ~(32'd1 << head_tag);
            rg_mode_rob_rdy[0]  <= rg_mode_rob_rdy[0]  & clr;
            rg_mode_rob_busy[0] <= rg_mode_rob_busy[0] & clr;
            if (mode_rob_free_on_ret[head_tag])
                mode_retire_free_q.enq(mode_rob_page[head_tag]);
        endmethod

        method UInt#(2) peek_remote_oc_chunk_refunds() = rg_chunk_refunds[0];
        method Action clear_remote_oc_chunk_refunds();
            rg_chunk_refunds[0] <= 0;
        endmethod
        method UInt#(2) peek_remote_oc_par_tile_refunds() = rg_tile_refunds[0];
        method Action clear_remote_oc_par_tile_refunds();
            rg_tile_refunds[0] <= 0;
        endmethod

        method Bool mode_vtm_inflight_zero() = calcModeVtmInflightZero();

        method Bool mode_exec_empty();
            return calcModeVtmInflightZero()
                && !mode_rd_q.notEmpty
                && (rg_mode_rob_busy[0] == 0)
                && !mode_ftr_req_q.notEmpty
                && !mode_ftr_rsp_q.notEmpty
                && !mode_free_q.notEmpty
                && !mode_retire_free_q.notEmpty
                && !rg_drain_mode_spares;
        endmethod

        method Action reset_mode_context();
            pw_mode_reset_called.send();
        endmethod
    endinterface

    interface VSCIOServerPortIfc portIO;
        method VSCIOStatusSnapBits io_status_snap();
            UInt#(9) eff_res = zeroExtend(rg_io_ctrl.reserve_cfg.local_sram_reserve_sets);
            UInt#(9) sram_above = (rg_bank_snap.free_sram_sets > eff_res)
                ? (rg_bank_snap.free_sram_sets - eff_res) : 0;
            UInt#(16) rdy_free = (io_ready_q.notEmpty ? 1 : 0) + zeroExtend(sram_above);
            Bool mode_press = mode_active_demand && (rg_mode_rdy_cnt[0] < 4)
                           && ((rg_bank_snap.free_sram_sets <= eff_res) || rg_nbr_exhausted);
            Bool io_press   = rg_io_ctrl.in_order_demand && (rg_bank_snap.free_sram_sets <= eff_res);
            return pack(VSCIOStatusSnap {
                io_ready_free_pages:      rdy_free,
                total_io_allocated_pages: rg_io_live_pages[0],
                free_sram_sets:           rg_bank_snap.free_sram_sets,
                sram_capacity_sets:       rg_bank_snap.sram_capacity_sets,
                local_sram_below_reserve: (mode_press || io_press)
            });
        endmethod

        method Action put_io_ctrl(VSCIOControlSnapBits ctrl_bits);
            rg_io_ctrl <= unpack(ctrl_bits);
        endmethod

        method Maybe#(PageHandle) evicted_vp_out() = w_evicted_vp;

        method Bool has_leased_io_page() = io_ready_q.notEmpty;
        method Tuple2#(PageHandle, Bool) peek_leased_io_page() = io_ready_q.first;
        method Action ack_leased_io_page() if (io_ready_q.notEmpty);
            io_ready_q.deq;
        endmethod

        method Bool can_free_io_page() = rg_inited && io_free_q.notFull;
        method Action free_io_page(PageHandle page) if (io_free_q.notFull);
            io_free_q.enq(page);
        endmethod

        method Bool can_write_io_slot(PageHandle page) = rg_inited && (rg_io_mut_cnt <= 6);
        method Action write_io_slot(VSCIOWriteReqBits req_bits) if (rg_io_mut_cnt <= 6);
            VSCIOWriteReq r = unpack(req_bits);
            rw_io_write.wset(VscMutWork {
                is_link_seal:  False,
                slot:          r.slot,
                tile:          r.tile,
                rmw_op:        rmwOverwrite(),
                page_complete: r.page_complete,
                terminal_none: r.terminal_none,
                next_page:     r.next_page,
                seal_evict:    r.page_complete,
                evict_pri:     7
            });
        endmethod

        method Bool can_link_or_seal_io_page(PageHandle page) = rg_inited && (rg_io_mut_cnt <= 6);
        method Action link_or_seal_io_page(VSCIOLinkSealReqBits req_bits) if (rg_io_mut_cnt <= 6);
            VSCIOLinkSealReq r = unpack(req_bits);
            rw_io_lseal.wset(VscMutWork {
                is_link_seal:  True,
                slot:          PageSlotId { page: r.page, offset: r.idx },
                tile:          unpack(0),
                rmw_op:        rmwOverwrite(),
                page_complete: False,
                terminal_none: r.terminal_none,
                next_page:     r.next_page,
                seal_evict:    r.seal_evict,
                evict_pri:     7
            });
        endmethod

        method Bool can_request_io_footer() = rg_inited && io_ftr_req_q.notFull;
        method Action request_io_footer(PageHandle page) if (io_ftr_req_q.notFull);
            io_ftr_req_q.enq(page);
        endmethod
        method Bool has_io_footer_rsp() = io_ftr_rsp_q.notEmpty;
        method PageFooterRspBits peek_io_footer_rsp() = io_ftr_rsp_q.first;
        method Action ack_io_footer_rsp() if (io_ftr_rsp_q.notEmpty);
            io_ftr_rsp_q.deq;
        endmethod

        method Bool can_request_io_footer_batch() = rg_inited && io_fb_req_q.notFull;
        method Action request_io_footer_batch(IoFooterBatchReqBits req_bits) if (io_fb_req_q.notFull);
            io_fb_req_q.enq(req_bits);
        endmethod
        method Bool has_io_footer_batch_rsp() = io_fb_rsp_q.notEmpty;
        method IoFooterBatchRspBits peek_io_footer_batch_rsp() = io_fb_rsp_q.first;
        method Action ack_io_footer_batch_rsp() if (io_fb_rsp_q.notEmpty);
            io_fb_rsp_q.deq;
        endmethod

        method Bool can_issue_io_read(PageHandle page) = rg_inited && !rg_io_ch_inflight[1] && (rg_io_rob_occ[2] < 32) && io_rd_q.notFull;
        method Action issue_io_read(PageSlotId slot, Bool free_page_on_retire)
                if (!rg_io_ch_inflight[1] && (rg_io_rob_occ[2] < 32) && io_rd_q.notFull);
            UInt#(5) idx5 = rg_io_rob_tail[1];
            RobTag rtag   = { 1'b1, pack(idx5) };
            for (Integer i = 0; i < 32; i = i + 1) begin
                if (idx5 == fromInteger(i)) begin
                    io_rob_page[i]        <= slot.page;
                    io_rob_free_on_ret[i] <= free_page_on_retire;
                end
            end
            rg_io_rob_tail[1] <= idx5 + 1;
            rg_io_rob_occ[2]  <= rg_io_rob_occ[2] + 1;
            io_rd_q.enq(tuple2(slot, rtag));
        endmethod

        method Bool can_issue_io_chain_read(UInt#(2) pages_m1);
            UInt#(6) max_tiles = (zeroExtend(pages_m1) + 1) << 3;
            return rg_inited && !rg_io_ch_inflight[1] && (rg_io_rob_occ[2] + max_tiles <= 32) && io_chain_rd_q.notFull;
        endmethod
        method Action issue_io_chain_read(PageHandle start_pg, UInt#(2) pages_m1, Bool free_pages_on_retire)
                if (!rg_io_ch_inflight[1] && io_chain_rd_q.notFull);
            UInt#(6) max_tiles = (zeroExtend(pages_m1) + 1) << 3;
            UInt#(5) base5     = rg_io_rob_tail[1];
            rg_io_ch_inflight[1] <= True;
            rg_io_ch_base     <= base5;
            rg_io_ch_resv     <= max_tiles;
            rg_io_ch_free_ret <= free_pages_on_retire;
            rg_io_rob_tail[1] <= base5 + truncate(max_tiles);
            rg_io_rob_occ[2]  <= rg_io_rob_occ[2] + max_tiles;
            io_chain_rd_q.enq(tuple3(start_pg, base5, pages_m1));
        endmethod
        method Bool has_io_chain_done() = io_chain_done_q.notEmpty;
        method Tuple3#(UInt#(6), PageHandle, Maybe#(PageHandle)) peek_io_chain_done() = io_chain_done_q.first;
        method Action ack_io_chain_done() if (io_chain_done_q.notEmpty);
            io_chain_done_q.deq;
        endmethod

        method Bool io_resp_valid();
            return (rg_io_rob_occ[0] > 0) && (rg_io_rob_rdy[0][pack(rg_io_rob_head)] == 1'b1);
        endmethod

        method PMUTaggedTileBits io_resp_peek();
            return rob_data_rf.sub({ 1'b1, pack(rg_io_rob_head) });
        endmethod

        method Action io_resp_ack()
                if ((rg_io_rob_occ[0] > 0) && (rg_io_rob_rdy[0][pack(rg_io_rob_head)] == 1'b1)
                    && (!io_rob_free_on_ret[rg_io_rob_head] || io_retire_free_q.notFull));
            Bit#(5) h = pack(rg_io_rob_head);
            rg_io_rob_rdy[0] <= rg_io_rob_rdy[0] & ~(32'd1 << h);
            rg_io_rob_head   <= rg_io_rob_head + 1;
            rg_io_rob_occ[0] <= rg_io_rob_occ[0] - 1;
            if (io_rob_free_on_ret[rg_io_rob_head])
                io_retire_free_q.enq(io_rob_page[rg_io_rob_head]);
        endmethod
    endinterface

endmodule

endpackage
