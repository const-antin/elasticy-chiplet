package PhysicalTileBankServer;

// ============================================================================
// mkPhysicalTileBankServer -- Symmetric Dual-Port SRAM/OC & 6-Op RMW Mediator
// (Module 6 of the modular PMU; implements PhysicalTileBankServerIfc)
//
// Hidden secrets (Parnas):
//   1. BRAM_DUAL_PORT mem_bram (portA = 100% writes, portB = 1-cc tagged reads
//      with 1-cc portA->portB same-address write-first bypass) and oc_bram.
//   2. Single bank_map (1,152 entries) + O(1) per-physical-page BankPageFooter
//      split into bank_prog_rf (commit_idx, terminal_none, frame_valid) and
//      bank_link_rf (link_idx, next_ref) with 2-bit anti-match alloc_gen_rf
//      (0 dynamic barrel shifters, concurrent write + prev-page link at II=1).
//   3. Watermarked onchip_fl (DAM_PMU_SETS, Total K=0 vs Total-K reserves) +
//      1-cycle bitmap 8-rank pre-credited lazy eviction (LOC_ONCHIP->OFFCHIP).
//   4. Unified 6-op AtomicRMWUnit serving local Mode, Accum2D MergeRows, and
//      remote neighbor donor RMWs identically across local reconfigures.
//
// Pure ASCII comments only. Zero manual urgency pragmas.
// ============================================================================

import Vector::*;
import RegFile::*;
import FIFOF::*;
import ConfigReg::*;
import BRAMCore::*;

import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUFreeList::*;
import PMUModularIfcs::*;

`ifdef DAM_RUNTIME_KNOBS
import "BDPI" function ActionValue#(Bit#(32)) dam_memory_variant();
`endif

typedef TMul#(SETS, FRAMES_PER_SET)       ON_TOTAL_ENTRIES;
typedef TLog#(ON_TOTAL_ENTRIES)           ON_ADDR_W;
typedef TMul#(OFFCHIP_SETS, OFFCHIP_FRPS) OC_TOTAL_ENTRIES;
typedef TLog#(OC_TOTAL_ENTRIES)           OC_ADDR_W;
typedef TLog#(OFFCHIP_SETS)               BANK_OC_SETS_LOG;

(* noinline *)
function Bool testBankBit(Bit#(LOCAL_BANK_HANDLES) bmap, BankHandle h);
    return (h < fromInteger(valueOf(LOCAL_BANK_HANDLES))) && (bmap[h] == 1'b1);
endfunction

(* noinline *)
function Bit#(LOCAL_BANK_HANDLES) updBankBit(Bit#(LOCAL_BANK_HANDLES) bmap, BankHandle h, Bool val);
    Bit#(LOCAL_BANK_HANDLES) res = bmap;
    if (h < fromInteger(valueOf(LOCAL_BANK_HANDLES))) begin
        Bit#(LOCAL_BANK_HANDLES) m = (Bit#(LOCAL_BANK_HANDLES)'(1) << h);
        res = val ? (bmap | m) : (bmap & ~m);
    end
    return res;
endfunction

function BankHandle clampBankHandle(BankHandle h);
    return (h < fromInteger(valueOf(LOCAL_BANK_HANDLES))) ? h : 0;
endfunction

typedef Bit#(TMul#(TILE_SIZE, SizeOf#(Scalar))) BankRowVec;
typedef Vector#(TILE_SIZE, BankRowVec)          BankRowArray;

typedef struct {
    Bit#(24)    gen;
    FrameOffset commit_idx;
    Bool        terminal_none;
    Bit#(8)     frame_valid;
} BankProgEntry deriving (Bits, Eq, FShow);

typedef struct {
    Bit#(24)    gen;
    FrameOffset link_idx;
    VPReference next_ref;
} BankLinkEntry deriving (Bits, Eq, FShow);

typedef struct {
    Bit#(24)    gen;
    VPReference prev_ref;
} BankPrevEntry deriving (Bits, Eq, FShow);

typedef enum {
    PB_LOCAL_RD  = 2'd0,
    PB_DONOR_RD  = 2'd1,
    PB_RMW_RD    = 2'd2,
    PB_EVICT_RD  = 2'd3
} PortBClientKind deriving (Bits, Eq, FShow);

typedef struct {
    PortBClientKind      kind;
    BankHandle           handle;
    FrameOffset          offset;
    RobTag               rob_tag;
    PMUCoord             cli_x;
    PMUCoord             cli_y;
    Bool                 is_legacy_burst;
    Maybe#(VPStorageLoc) leg_next;
    Bool                 is_chain_burst;
    Bool                 chain_is_last;
} PortBStageMeta deriving (Bits, Eq, FShow);

typedef enum {
    RMW_IDLE      = 2'd0,
    RMW_WAIT_RD   = 2'd1,
    RMW_WAIT_OCWR = 2'd2
} RmwUnitState deriving (Bits, Eq, FShow);

typedef struct {
    Bool            is_remote;
    PMUCoord        origin_x;
    PMUCoord        origin_y;
    BankHandle      handle;
    FrameOffset     offset;
    PMUTaggedTile   in_tile;
    VTMRmwOp        rmw_op;
    Bool            needs_succ;
    Bool            page_complete;
    Bool            terminal_none;
    EvictPri        evict_pri;
} RmwWorkItem deriving (Bits, Eq, FShow);

function Bit#(ON_ADDR_W) calcOnAddr(PMUSetId s, FrameOffset idx);
    Bit#(ON_ADDR_W) s_ext = zeroExtend(pack(s));
    return (s_ext << 3) | zeroExtend(idx);
endfunction

function Bit#(OC_ADDR_W) calcOcAddr(PMUSetId s, FrameOffset idx);
    Bit#(OC_ADDR_W) s_ext = zeroExtend(pack(s));
    return (s_ext << 3) | zeroExtend(idx);
endfunction

// Balanced 128-bit lowest-set-bit priority encoder (7-stage log tree).
(* noinline *)
function Bit#(7) firstBit128(Bit#(128) m);
    Bit#(7) idx = 0;
    Bit#(128) v = m;
    if (v[63:0] == 0) begin idx[6] = 1; v = v >> 64; end
    if (v[31:0] == 0) begin idx[5] = 1; v = v >> 32; end
    if (v[15:0] == 0) begin idx[4] = 1; v = v >> 16; end
    if (v[7:0]  == 0) begin idx[3] = 1; v = v >> 8;  end
    if (v[3:0]  == 0) begin idx[2] = 1; v = v >> 4;  end
    if (v[1:0]  == 0) begin idx[1] = 1; v = v >> 2;  end
    if (v[0]    == 0) begin idx[0] = 1; end
    return idx;
endfunction

(* noinline *)
function PMUTaggedTile applyAtomicRmw(PMUTaggedTile old_tt, PMUTaggedTile in_tt, VTMRmwOp op);
    PMUTaggedTile res = old_tt;
    case (op.kind)
        RMW_OVERWRITE: begin
            res = in_tt;
        end
        RMW_ADD_UPDATE: begin
            res.t = add_tile(old_tt.t, in_tt.t);
        end
        RMW_ADD_DRAIN: begin
            res.t    = add_tile(old_tt.t, in_tt.t);
            res.st   = in_tt.st;
            res.t_st = in_tt.t_st;
            res.et   = in_tt.et;
        end
        RMW_ADD_FORCE: begin
            res.st   = in_tt.st;
            res.t_st = in_tt.t_st;
            res.et   = in_tt.et;
        end
        RMW_ADD_RETILE_DRAIN: begin
            res.t    = add_tile(old_tt.t, in_tt.t);
            res.t_st = in_tt.t_st;
            res.et   = in_tt.et;
        end
        RMW_ADD_RETILE_FORCE: begin
            res.t_st = in_tt.t_st;
            res.et   = in_tt.et;
        end
        RMW_MERGE_ROWS: begin
            BankRowArray old_rows = unpack(old_tt.t);
            BankRowArray in_rows  = unpack(in_tt.t);
            BankRowArray out_rows = newVector;
            for (Integer r = 0; r < valueOf(TILE_SIZE); r = r + 1) begin
                UInt#(5) ru  = fromInteger(r);
                UInt#(5) dst = zeroExtend(op.dst_row);
                UInt#(5) cnt = zeroExtend(op.num_rows_m1) + 1;
                if (ru >= dst && ru < dst + cnt) begin
                    UInt#(4) rel = truncate(ru - dst);
                    out_rows[r] = in_rows[rel];
                end else begin
                    out_rows[r] = old_rows[r];
                end
            end
            res.t    = pack(out_rows);
            res.st   = in_tt.st;
            res.t_st = in_tt.t_st;
            res.et   = in_tt.et;
        end
    endcase
    return res;
endfunction

function VTMRmwOp decodeNocRmwOp(PMUNocOperation noc_op);
    VTMRmwKind k = RMW_ADD_UPDATE;
    case (noc_op)
        NocAccumUpdate:      k = RMW_ADD_UPDATE;
        NocAccumDrain:       k = RMW_ADD_DRAIN;
        NocAccumForce:       k = RMW_ADD_FORCE;
        NocAccumRetileDrain: k = RMW_ADD_RETILE_DRAIN;
        NocAccumRetileForce: k = RMW_ADD_RETILE_FORCE;
        default:             k = RMW_OVERWRITE;
    endcase
    return VTMRmwOp { kind: k, dtype: PMU_DTYPE_BF16, dst_row: 0, num_rows_m1: 0 };
endfunction

(* synthesize *)
module mkPhysicalTileBankServer#(PMUCoord px_loc, PMUCoord py_loc)(PhysicalTileBankServerIfc);

    Clock clk <- exposeCurrentClock;
    Reset rst <- exposeCurrentReset;

    // Dual-port BRAMs: portA (a) = 100% write, portB (b) = 100% 1-cc tagged read
    BRAM_DUAL_PORT#(Bit#(ON_ADDR_W), PMUTaggedTileBits) mem_bram <-
        mkSyncBRAMCore2(valueOf(ON_TOTAL_ENTRIES), False, clk, rst, clk, rst);
    BRAM_DUAL_PORT#(Bit#(OC_ADDR_W), PMUTaggedTileBits) oc_bram <-
        mkSyncBRAMCore2(valueOf(OC_TOTAL_ENTRIES), False, clk, rst, clk, rst);

    // Coordinates & DAM runtime variant flags
    Reg#(PMUCoord)       rg_ox              <- mkConfigReg(0);
    Reg#(PMUCoord)       rg_oy              <- mkConfigReg(0);
    Reg#(Bit#(NUM_DIRS)) rg_cross_dirs      <- mkConfigReg(0);
    Reg#(Bool)           rg_local_only      <- mkConfigReg(False);
    Reg#(Bool)           rg_no_priority     <- mkConfigReg(False);
    PMUCoord px = px_loc + rg_ox;
    PMUCoord py = py_loc + rg_oy;

`ifdef DAM_RUNTIME_KNOBS
    Reg#(Bool) rg_variant_read <- mkReg(False);
    rule read_memory_variant (!rg_variant_read);
        let v <- dam_memory_variant();
        rg_local_only   <= (v[0] == 1'b1);
        rg_no_priority  <= (v[1] == 1'b1);
        rg_variant_read <= True;
    endrule
`endif

    // Physical SRAM freelist (128-cc init; honours runtime DAM_PMU_SETS)
    PMUFreeList#(SETS)          onchip_fl <- mkPMUOnChipFreeList;

    // 0-cycle Bump + LIFO Free-Stack Allocators for BankHandles (1,152) and Off-Chip Sets (1,024)
    Reg#(BankHandle)                   rg_h_bump       <- mkReg(0);
    RegFile#(BankHandle, BankHandle)   h_free_stack    <- mkRegFileFull;
    Reg#(Maybe#(BankHandle))           rg_h_free_head  <- mkReg(tagged Invalid);
    Reg#(UInt#(11))                    rg_h_free_cnt   <- mkReg(0);
    Reg#(UInt#(11))                    rg_h_used_cnt   <- mkReg(0);

    Reg#(PMUSetId)                             rg_oc_bump      <- mkReg(0);
    RegFile#(Bit#(BANK_OC_SETS_LOG), PMUSetId) oc_free_stack   <- mkRegFileFull;
    Reg#(Maybe#(PMUSetId))                     rg_oc_free_head <- mkReg(tagged Invalid);
    Reg#(UInt#(11))                            rg_oc_free_cnt  <- mkReg(0);
    Reg#(UInt#(11))                            rg_oc_used_cnt  <- mkReg(0);

    // Single Source of Truth mapping & O(1) per-physical-page footer tables (1,152 handles, 0-cc bitmaps)
    RegFile#(BankHandle, VPMapping)     bank_map             <- mkRegFileFull;
    Reg#(Bit#(LOCAL_BANK_HANDLES))      rg_handle_valid_bmap <- mkConfigReg(0);
    Reg#(Bit#(LOCAL_BANK_HANDLES))      rg_handle_sram_bmap  <- mkConfigReg(0);
    Reg#(Bit#(LOCAL_BANK_HANDLES))      rg_handle_is_oc_bmap <- mkConfigReg(0);
    Reg#(Bit#(LOCAL_BANK_HANDLES))      rg_prog_init_bmap    <- mkConfigReg(0);
    Reg#(Bit#(LOCAL_BANK_HANDLES))      rg_link_init_bmap    <- mkConfigReg(0);
    RegFile#(BankHandle, Bit#(24))      alloc_gen_rf         <- mkRegFileFull;
    RegFile#(BankHandle, BankProgEntry) bank_prog_rf         <- mkRegFileFull;
    RegFile#(BankHandle, BankLinkEntry) bank_link_rf         <- mkRegFileFull;
    Reg#(Bit#(SETS))                    rg_prev_init_bmap    <- mkConfigReg(0);
    RegFile#(Bit#(SETS_LOG), BankPrevEntry) bank_prev_rf     <- mkRegFileFull;
    Reg#(Bit#(24))                      rg_alloc_epoch       <- mkReg(24'd1);

    // O(1) 8-rank bitmap eviction directory over 128 on-chip SRAM sets (0 multi-cycle patches!)
    Vector#(NUM_EVICT_RANKS, Reg#(Bit#(SETS))) rg_evict_bmap <- replicateM(mkReg(0));
    RegFile#(Bit#(SETS_LOG), BankHandle)       set_owner_rf  <- mkRegFileFull;

    Bool rg_inited = True;

    // Reserve configuration & active store status
    Reg#(PrefetchReserveCfg) rg_reserve_cfg       <- mkConfigReg(PrefetchReserveCfg {
        override_en: False, reserve_k_tiles: 0, local_sram_reserve_sets: 0
    });
    Reg#(Bool)               rg_active_store_busy <- mkConfigReg(False);

    // Off-chip credit wires & counters
    Wire#(Bool) w_oc_rd_grant <- mkDWire(False);
    Wire#(Bool) w_oc_wr_grant <- mkDWire(False);
    Reg#(Bool)  rg_oc_rd_want <- mkConfigReg(False);
    Reg#(Bool)  rg_oc_wr_want <- mkConfigReg(False);

    // Lazy pre-credited eviction state (Rank Phi = 1b)
    Reg#(Bool)        rg_evicting           <- mkConfigReg(False);
    Reg#(PMUSetId)    rg_evict_src_set      <- mkReg(0);
    Reg#(PMUSetId)    rg_evict_dst_set      <- mkReg(0);
    Reg#(BankHandle)  rg_evict_handle       <- mkReg(0);
    Reg#(FrameOffset) rg_evict_idx[2]       <- mkCReg(2, 0);
    Reg#(Bool)        rg_evict_wr_cred[2]   <- mkCReg(2, False);
    Reg#(Bool)        rg_evict_rd_Flight[2] <- mkCReg(2, False);
    Reg#(Bool)        rg_evict_done_pend[2] <- mkCReg(2, False);

    // Decoupled input/output queues (all unguarded with explicit single-bit guards -> tiny CAN_FIRE)
    // PortL stages
    Reg#(Maybe#(LocalBankWriteReq))                    rg_l_wr_q[2]      <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(LocalBankFooterUpd))                   rg_l_fupd_q[2]    <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(Tuple3#(BankHandle, FrameOffset, RobTag))) rg_l_rd_q[2]  <- mkCReg(2, tagged Invalid);
    FIFOF#(BankHandle)                                 l_free_q          <- mkUGSizedFIFOF(8);
    FIFOF#(LocalBankReadRspBits)                       l_rd_rsp_q        <- mkUGSizedFIFOF(4);
    Reg#(UInt#(3))                                     rg_l_rsp_cnt[2]   <- mkCReg(2, 0);
    FIFOF#(Tuple2#(BankHandle, Bool))                  l_ftr_req_q       <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple3#(BankHandle, Bool, BankPageFooterBits)) l_ftr_rsp_q    <- mkUGSizedFIFOF(4);
    FIFOF#(IoFooterBatchReqBits)                       l_fb_req_q        <- mkUGSizedFIFOF(2);
    FIFOF#(IoFooterBatchRspBits)                       l_fb_rsp_q        <- mkUGSizedFIFOF(2);
    FIFOF#(BankHandle)                                 evicted_h_q       <- mkUGSizedFIFOF(4);

    // PortN (Donor) stages -- demuxed at put_noc_msg so Store / Close / Accum never contend
    FIFOF#(Tuple2#(Bit#(2), PMUReqSpaceBits))          n_sreq_q          <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple2#(Bit#(2), PMURspSpaceBits))          n_srsp_q          <- mkUGSizedFIFOF(4);
    FIFOF#(VirtualPointer)                             n_dealloc_q       <- mkUGSizedFIFOF(8);
    FIFOF#(PMUReqDataBits)                             n_req_data_q      <- mkUGSizedFIFOF(8);
    FIFOF#(PMUNocBits)                                 n_store_q         <- mkUGSizedFIFOF(4);
    FIFOF#(PMUNocBits)                                 n_close_q         <- mkUGSizedFIFOF(4);
    FIFOF#(PMUNocBits)                                 n_reply_q         <- mkUGSizedFIFOF(4);
    Reg#(UInt#(3))                                     rg_n_rep_cnt[2]   <- mkCReg(2, 0);
    FIFOF#(PMUAccumCompletionBits)                     n_accum_ack_q     <- mkUGSizedFIFOF(8);
    FIFOF#(PMUNocBits)                                 donor_ftr_rep_q   <- mkUGSizedFIFOF(2);
    FIFOF#(PMUNocBits)                                 donor_fb_rep_q    <- mkUGSizedFIFOF(2);
    RWire#(Tuple5#(PMUCoord, PMUCoord, PageHandle, Bool, UInt#(3))) rw_start_rem_fb <- mkRWire;
    Reg#(Bool)                                         rg_fb_active      <- mkConfigReg(False);
    Reg#(Bool)                                         rg_fb_is_local    <- mkReg(False);
    Reg#(Bool)                                         rg_fb_is_bwd      <- mkReg(False);
    Reg#(PMUCoord)                                     rg_fb_cli_x       <- mkReg(0);
    Reg#(PMUCoord)                                     rg_fb_cli_y       <- mkReg(0);
    Reg#(PageHandle)                                   rg_fb_start_pg    <- mkRegU;
    Reg#(BankHandle)                                   rg_fb_cur_h       <- mkReg(0);
    Reg#(UInt#(3))                                     rg_fb_rem         <- mkReg(0);
    Reg#(UInt#(3))                                     rg_fb_cnt         <- mkReg(0);
    Reg#(Vector#(4, PageHandle))                       rg_fb_links       <- mkReg(replicate(VPReference { x: 0, y: 0, vp: 0 }));
    Reg#(Bool)                                         rg_leg_active     <- mkReg(False);
    Reg#(FrameOffset)                                  rg_leg_idx        <- mkReg(0);
    Reg#(UInt#(8))                                     rg_leg_left       <- mkReg(0);
    // Donor-side chained CH_IO stream-read FSM (autonomously chases local next_ref)
    Reg#(Bool)                                         rg_ch_active      <- mkReg(False);
    Reg#(BankHandle)                                   rg_ch_handle      <- mkReg(0);
    Reg#(FrameOffset)                                  rg_ch_off         <- mkReg(0);
    Reg#(UInt#(6))                                     rg_ch_left        <- mkReg(0);
    Reg#(UInt#(5))                                     rg_ch_slot        <- mkReg(0);

    // Deferred terminal_none seal queue for standalone close updates (0 tile write)
    FIFOF#(Tuple2#(BankHandle, FrameOffset))           prog_seal_q       <- mkUGSizedFIFOF(8);
    // Deferred ec_A bitmap mutation events from write/seal rules -> single writer rule
    RWire#(Tuple3#(Bit#(SETS_LOG), EvictPri, BankHandle)) rw_ec_insert_wr   <- mkRWire;
    RWire#(Tuple3#(Bit#(SETS_LOG), EvictPri, BankHandle)) rw_ec_insert_seal <- mkRWire;
    RWire#(Bit#(SETS_LOG))                                rw_ec_remove      <- mkRWire;

    // 1-cc SRAM portB pipeline & portA->portB write-first collision bypass
    RWire#(Tuple2#(Bit#(ON_ADDR_W), PMUTaggedTileBits)) rw_sram_pa_wr    <- mkRWire;
    RWire#(Tuple2#(Bit#(ON_ADDR_W), PortBStageMeta))    rw_sram_pb_rd    <- mkRWire;
    Reg#(Maybe#(PortBStageMeta))                        rg_sram_pb_stage <- mkReg(tagged Invalid);
    Reg#(Maybe#(PMUTaggedTileBits))                     rg_sram_pb_fwd   <- mkReg(tagged Invalid);

    // Off-chip read pipeline (OFFCHIP_LATENCY cycles) & portA->portB write-first bypass
    RWire#(Tuple2#(Bit#(OC_ADDR_W), PMUTaggedTileBits)) rw_oc_pa_wr         <- mkRWire;
    RWire#(Tuple2#(Bit#(OC_ADDR_W), PortBStageMeta))    rw_oc_pb_rd         <- mkRWire;
    Reg#(Maybe#(PortBStageMeta))                        rg_oc_pb_stage      <- mkReg(tagged Invalid);
    Reg#(Maybe#(PMUTaggedTileBits))                     rg_oc_pb_fwd        <- mkReg(tagged Invalid);
    Reg#(Maybe#(Tuple2#(PortBStageMeta, PMUTaggedTileBits))) rg_oc_lat_hold[2] <- mkCReg(2, tagged Invalid);
    Reg#(UInt#(4))                                      rg_oc_lat_rem       <- mkReg(0);

    // Unified 6-op AtomicRMWUnit state
    FIFOF#(RmwWorkItem)                                 rmw_local_q         <- mkUGSizedFIFOF(2);
    FIFOF#(RmwWorkItem)                                 rmw_remote_q        <- mkUGSizedFIFOF(2);
    Reg#(RmwUnitState)                                  rg_rmw_state[3]     <- mkCReg(3, RMW_IDLE);
    Reg#(RmwWorkItem)                                   rg_rmw_cur[3]       <- mkCRegU(3);
    Reg#(PMUTaggedTile)                                 rg_rmw_merged       <- mkRegU;
    Reg#(Maybe#(VPStorageLoc))                          rg_rmw_succ         <- mkReg(tagged Invalid);
    Reg#(Bool)                                          rg_rmw_rr           <- mkReg(False);
    RWire#(Tuple4#(BankHandle, FrameOffset, PMUTaggedTile, Bool)) rw_rmw_sram_commit <- mkRWire;
    RWire#(Tuple4#(BankHandle, FrameOffset, PMUTaggedTile, Bool)) rw_rmw_oc_commit   <- mkRWire;

    // Telemetry counters (matching MEMORY_TRAFFIC JSON)
    Reg#(UInt#(64)) cnt_local_store_tiles    <- mkReg(0);
    Reg#(UInt#(64)) cnt_neighbor_hosted      <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_store_tiles       <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_reload_tiles      <- mkReg(0);
    Reg#(UInt#(64)) cnt_evictions            <- mkReg(0);
    Reg#(UInt#(64)) cnt_evicted_tiles        <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_rd_grants         <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_wr_grants         <- mkReg(0);
    Reg#(UInt#(16)) rg_peak_sets_used        <- mkReg(0);

    function ActionValue#(BankHandle) allocBankHandle();
        actionvalue
            BankHandle h = rg_h_bump;
            if (rg_h_free_head matches tagged Valid .fh) begin
                h = fh;
                if (rg_h_free_cnt > 1)
                    rg_h_free_head <= tagged Valid h_free_stack.sub(clampBankHandle(fh));
                else
                    rg_h_free_head <= tagged Invalid;
                rg_h_free_cnt <= rg_h_free_cnt - 1;
            end else begin
                rg_h_bump <= rg_h_bump + 1;
            end
            rg_h_used_cnt <= rg_h_used_cnt + 1;
            return h;
        endactionvalue
    endfunction

    function Action freeBankHandle(BankHandle h);
        action
            BankHandle sh = clampBankHandle(h);
            if (rg_h_free_head matches tagged Valid .fh)
                h_free_stack.upd(sh, fh);
            rg_h_free_head <= tagged Valid sh;
            rg_h_free_cnt  <= rg_h_free_cnt + 1;
            rg_h_used_cnt  <= rg_h_used_cnt - 1;
        endaction
    endfunction

    function ActionValue#(PMUSetId) allocOcSet();
        actionvalue
            PMUSetId ocs = rg_oc_bump;
            if (rg_oc_free_head matches tagged Valid .foh) begin
                ocs = foh;
                Bit#(BANK_OC_SETS_LOG) fidx = truncate(pack(foh));
                if (rg_oc_free_cnt > 1)
                    rg_oc_free_head <= tagged Valid oc_free_stack.sub(fidx);
                else
                    rg_oc_free_head <= tagged Invalid;
                rg_oc_free_cnt <= rg_oc_free_cnt - 1;
            end else begin
                rg_oc_bump <= rg_oc_bump + 1;
            end
            rg_oc_used_cnt <= rg_oc_used_cnt + 1;
            return ocs;
        endactionvalue
    endfunction

    function Action freeOcSet(PMUSetId ocs);
        action
            Bit#(BANK_OC_SETS_LOG) idx = truncate(pack(ocs));
            if (rg_oc_free_head matches tagged Valid .foh)
                oc_free_stack.upd(idx, foh);
            rg_oc_free_head <= tagged Valid ocs;
            rg_oc_free_cnt  <= rg_oc_free_cnt + 1;
            rg_oc_used_cnt  <= rg_oc_used_cnt - 1;
        endaction
    endfunction

    // ------------------------------------------------------------------------
    // Effective footer combinational reconstruction (0-cycle anti-match gen)
    // ------------------------------------------------------------------------
    function BankPageFooter readEffectiveFooter(BankHandle h);
        BankHandle sh = clampBankHandle(h);
        Bool hval = testBankBit(rg_handle_valid_bmap, h);
        Bit#(24) exp_g = alloc_gen_rf.sub(sh);
        BankProgEntry pe = bank_prog_rf.sub(sh);
        BankLinkEntry le = bank_link_rf.sub(sh);
        Bool prog_ok = hval && testBankBit(rg_prog_init_bmap, h) && (pe.gen == exp_g);
        Bool link_ok = hval && testBankBit(rg_link_init_bmap, h) && (le.gen == exp_g);
        return BankPageFooter {
            has_link:      link_ok,
            next_ref:      link_ok ? le.next_ref : VPReference { x: 0, y: 0, vp: 0 },
            link_idx:      link_ok ? le.link_idx : 0,
            commit_idx:    prog_ok ? pe.commit_idx : 0,
            terminal_none: prog_ok ? pe.terminal_none : False
        };
    endfunction

    function Tuple2#(Bool, VPReference) readEffectivePrev(BankHandle h);
        BankHandle sh = clampBankHandle(h);
        Bool hval = testBankBit(rg_handle_valid_bmap, h);
        VPMapping m = bank_map.sub(sh);
        Bit#(24) exp_g = alloc_gen_rf.sub(sh);
        Bit#(SETS_LOG) s7 = truncate(pack(m.set));
        BankPrevEntry pe = bank_prev_rf.sub(s7);
        Bool ok = hval && (m.kind == LOC_ONCHIP) && (rg_prev_init_bmap[s7] == 1'b1) && (pe.gen == exp_g);
        return tuple2(ok, ok ? pe.prev_ref : VPReference { x: 0, y: 0, vp: 0 });
    endfunction

    function Bit#(8) readEffectiveFrameValid(BankHandle h);
        BankHandle sh = clampBankHandle(h);
        Bool hval = testBankBit(rg_handle_valid_bmap, h);
        Bit#(24) exp_g = alloc_gen_rf.sub(sh);
        BankProgEntry pe = bank_prog_rf.sub(sh);
        Bool prog_ok = hval && testBankBit(rg_prog_init_bmap, h) && (pe.gen == exp_g);
        return prog_ok ? pe.frame_valid : 8'd0;
    endfunction

    // ------------------------------------------------------------------------
    // Watermark & eviction candidate helpers (+ ConfigReg shadows so can_alloc_handle CF alloc_handle!)
    // ------------------------------------------------------------------------
    UInt#(9)  free_sram = truncate(onchip_fl.num_free());
    UInt#(9)  cap_sram  = truncate(onchip_fl.capacity());
    UInt#(11) free_oc   = fromInteger(valueOf(OFFCHIP_SETS)) - rg_oc_used_cnt;
    Bool      fl_ready  = onchip_fl.initialized();
    UInt#(11) free_vp   = fl_ready ? (fromInteger(valueOf(LOCAL_BANK_HANDLES)) - rg_h_used_cnt) : 0;
    Bool      has_vp    = fl_ready && (rg_h_used_cnt < fromInteger(valueOf(LOCAL_BANK_HANDLES)));

    Reg#(UInt#(9))  rg_free_sram_snap  <- mkConfigReg(0);
    Reg#(UInt#(9))  rg_cap_sram_snap   <- mkConfigReg(fromInteger(valueOf(SETS)));
    Reg#(UInt#(11)) rg_free_oc_snap    <- mkConfigReg(0);
    Reg#(Bool)      rg_fl_ready_snap   <- mkConfigReg(False);
    Reg#(UInt#(11)) rg_free_vp_snap    <- mkConfigReg(0);
    Reg#(Bool)      rg_evict_pend_snap <- mkConfigReg(False);
    Reg#(Bool)      rg_snap_sram_dec   <- mkConfigReg(False);
    Reg#(Bool)      rg_snap_oc_dec     <- mkConfigReg(False);
    Reg#(Bool)      rg_snap_vp_dec     <- mkConfigReg(False);

    UInt#(9) spec_sram_reserve = rg_reserve_cfg.override_en
        ? zeroExtend(rg_reserve_cfg.local_sram_reserve_sets)
        : (cap_sram >> 2);
    UInt#(9) mode_sram_reserve = rg_reserve_cfg.override_en
        ? 0
        : zeroExtend(rg_reserve_cfg.local_sram_reserve_sets);

    UInt#(9) spec_sram_reserve_snap = rg_reserve_cfg.override_en
        ? zeroExtend(rg_reserve_cfg.local_sram_reserve_sets)
        : (rg_cap_sram_snap >> 2);
    UInt#(9) mode_sram_reserve_snap = rg_reserve_cfg.override_en
        ? 0
        : zeroExtend(rg_reserve_cfg.local_sram_reserve_sets);

    function Maybe#(Tuple2#(EvictPri, PMUSetId)) findEvictVictim(EvictPri req_pri);
        Maybe#(Tuple2#(EvictPri, PMUSetId)) res = tagged Invalid;
`ifndef DISABLE_PMU_EVICTION
        if (!rg_no_priority) begin
            for (Integer r = valueOf(NUM_EVICT_RANKS) - 1; r >= 0; r = r - 1) begin
                EvictPri rp = fromInteger(r);
                if (!isValid(res) && rp > req_pri && rg_evict_bmap[r] != 0) begin
                    Bit#(7) s7 = firstBit128(zeroExtend(rg_evict_bmap[r]));
                    res = tagged Valid tuple2(rp, unpack(zeroExtend(s7)));
                end
            end
        end
`endif
        return res;
    endfunction

    Bool can_sram_pin    = has_vp && (free_sram > 0);
    Bool can_sram_mode   = has_vp && (free_sram > mode_sram_reserve);
    Bool can_sram_spec   = has_vp && (free_sram > spec_sram_reserve);
    Bool can_oc_any      = has_vp && (free_oc > 0);

    UInt#(9)  eff_free_sram_snap = (rg_snap_sram_dec && rg_free_sram_snap > 0) ? (rg_free_sram_snap - 1) : rg_free_sram_snap;
    UInt#(11) eff_free_oc_snap   = (rg_snap_oc_dec   && rg_free_oc_snap   > 0) ? (rg_free_oc_snap   - 1) : rg_free_oc_snap;
    UInt#(11) eff_free_vp_snap   = (rg_snap_vp_dec   && rg_free_vp_snap   > 0) ? (rg_free_vp_snap   - 1) : rg_free_vp_snap;
    Bool      eff_has_vp_snap    = rg_fl_ready_snap && (eff_free_vp_snap > 0);

    Bool can_sram_pin_snap  = eff_has_vp_snap && (eff_free_sram_snap > 0);
    Bool can_sram_mode_snap = eff_has_vp_snap && (eff_free_sram_snap > mode_sram_reserve_snap);
    Bool can_sram_spec_snap = eff_has_vp_snap && (eff_free_sram_snap > spec_sram_reserve_snap);
    Bool can_oc_any_snap    = eff_has_vp_snap && (eff_free_oc_snap > 0);

    function Bool checkCanAllocSnap(VTMAllocPolicy pol, Bool is_spec);
        Bool ok = False;
        if (rg_fl_ready_snap && !rg_evicting && !rg_evict_pend_snap) begin
            case (pol)
                ALLOC_PIN_LOCAL:     ok = can_sram_pin_snap;
                ALLOC_NO_OFFCHIP:    ok = is_spec ? can_sram_spec_snap : can_sram_mode_snap;
                ALLOC_LOCAL_PLUS_OC: ok = can_sram_mode_snap || can_oc_any_snap;
                ALLOC_ELASTIC_3TIER: ok = can_sram_mode_snap || can_oc_any_snap;
            endcase
        end
        return ok;
    endfunction

    // ------------------------------------------------------------------------
    // Eviction bitmap & Telemetry rules (0-cc init sweep!)
    // ------------------------------------------------------------------------
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_evict_bmap (isValid(rw_ec_remove.wget)
                           || isValid(rw_ec_insert_wr.wget)
                           || isValid(rw_ec_insert_seal.wget));
        Vector#(NUM_EVICT_RANKS, Bit#(SETS)) next_bm = readVReg(rg_evict_bmap);
        if (rw_ec_remove.wget matches tagged Valid .rem_s) begin
            Bit#(SETS) clr_m = ~(Bit#(SETS)'(1) << rem_s);
            for (Integer r = 0; r < valueOf(NUM_EVICT_RANKS); r = r + 1)
                next_bm[r] = next_bm[r] & clr_m;
        end
        if (rw_ec_insert_wr.wget matches tagged Valid {.ins_s, .ins_pri, .ins_h}) begin
            if (ins_pri < 7) begin
                Bit#(SETS) set_m = (Bit#(SETS)'(1) << ins_s);
                next_bm[ins_pri] = next_bm[ins_pri] | set_m;
                set_owner_rf.upd(ins_s, ins_h);
            end
        end
        if (rw_ec_insert_seal.wget matches tagged Valid {.ins_s2, .ins_pri2, .ins_h2}) begin
            if (ins_pri2 < 7 && !isValid(rw_ec_insert_wr.wget)) begin
                Bit#(SETS) set_m2 = (Bit#(SETS)'(1) << ins_s2);
                next_bm[ins_pri2] = next_bm[ins_pri2] | set_m2;
                set_owner_rf.upd(ins_s2, ins_h2);
            end
        end
        writeVReg(rg_evict_bmap, next_bm);
    endrule

    rule track_stats (fl_ready && ((zeroExtend(cap_sram - free_sram) > rg_peak_sets_used)
                                   || w_oc_rd_grant || w_oc_wr_grant));
        UInt#(16) used = zeroExtend(cap_sram - free_sram);
        if (used > rg_peak_sets_used)
            rg_peak_sets_used <= used;
        if (w_oc_rd_grant) cnt_oc_rd_grants <= cnt_oc_rd_grants + 1;
        if (w_oc_wr_grant) cnt_oc_wr_grants <= cnt_oc_wr_grants + 1;
    endrule

    // ------------------------------------------------------------------------
    // Page Lifecycle: Eviction complete, Free, Donor Dealloc, Donor Space Req
    // (Single rule owning background freelist mutations; alloc_handle is method)
    // ------------------------------------------------------------------------
    PulseWire pw_local_alloc_called <- mkPulseWire;
    PulseWire pw_sram_alloc_called  <- mkPulseWire;
    PulseWire pw_oc_alloc_called    <- mkPulseWire;
    PulseWire pw_vp_alloc_called    <- mkPulseWire;

    rule exec_bg_lifecycle (fl_ready && !pw_local_alloc_called
                            && (rg_evict_done_pend[1] || l_free_q.notEmpty
                                || n_dealloc_q.notEmpty || n_sreq_q.notEmpty));
        if (rg_evict_done_pend[1] && evicted_h_q.notFull) begin
            // Complete pre-credited lazy eviction LOC_ONCHIP -> LOC_OFFCHIP
            bank_map.upd(clampBankHandle(rg_evict_handle), VPMapping { kind: LOC_OFFCHIP, set: rg_evict_dst_set });
            rg_handle_sram_bmap  <= updBankBit(rg_handle_sram_bmap, rg_evict_handle, False);
            rg_handle_is_oc_bmap <= updBankBit(rg_handle_is_oc_bmap, rg_evict_handle, True);
            onchip_fl.free_safe(rg_evict_src_set);
            evicted_h_q.enq(rg_evict_handle);
            rg_evict_done_pend[1] <= False;
            rg_evicting           <= False;
            cnt_evictions         <= cnt_evictions + 1;
        end else if (l_free_q.notEmpty || n_dealloc_q.notEmpty) begin
            Bool pick_l = l_free_q.notEmpty;
            BankHandle h = pick_l ? l_free_q.first : zeroExtend(pack(n_dealloc_q.first));
            Bool block_free = (rg_evicting && rg_evict_handle == h)
                           || (rg_rmw_state[2] != RMW_IDLE && rg_rmw_cur[2].handle == h);
            if (!block_free) begin
                if (pick_l) l_free_q.deq; else n_dealloc_q.deq;
                if (testBankBit(rg_handle_valid_bmap, h)) begin
                    BankHandle sh = clampBankHandle(h);
                    VPMapping m = bank_map.sub(sh);
                    rg_handle_valid_bmap <= updBankBit(rg_handle_valid_bmap, sh, False);
                    rg_handle_sram_bmap  <= updBankBit(rg_handle_sram_bmap, sh, False);
                    rg_handle_is_oc_bmap <= updBankBit(rg_handle_is_oc_bmap, sh, False);
                    alloc_gen_rf.upd(sh, 24'd0);
                    freeBankHandle(sh);
                    if (m.kind == LOC_ONCHIP) begin
                        rw_ec_remove.wset(truncate(pack(m.set)));
                        onchip_fl.free_safe(m.set);
                    end else begin
                        freeOcSet(m.set);
                    end
                end
            end
        end else if (n_sreq_q.notEmpty && n_srsp_q.notFull) begin
            let {in_dir, req_bits} = n_sreq_q.first;
            n_sreq_q.deq;
            Bool can_donate = !rg_local_only && !rg_active_store_busy
                           && has_vp && (free_sram > mode_sram_reserve);
            if (can_donate) begin
                let m_s <- onchip_fl.alloc();
                if (m_s matches tagged Valid .s) begin
                    pw_sram_alloc_called.send();
                    pw_vp_alloc_called.send();
                    BankHandle h <- allocBankHandle();
                    VirtualPointer v = unpack(truncate(h));
                    bank_map.upd(h, VPMapping { kind: LOC_ONCHIP, set: s });
                    rg_handle_valid_bmap <= updBankBit(rg_handle_valid_bmap, h, True);
                    rg_handle_sram_bmap  <= updBankBit(rg_handle_sram_bmap, h, True);
                    rg_handle_is_oc_bmap <= updBankBit(rg_handle_is_oc_bmap, h, False);
                    alloc_gen_rf.upd(h, rg_alloc_epoch);
                    rg_alloc_epoch <= (rg_alloc_epoch + 1 == 0) ? 24'd1 : (rg_alloc_epoch + 1);
                    VPReference vr = makeVPRef(px, py, v);
                    n_srsp_q.enq(tuple2(in_dir, pack(msgRspYes(px, py, vr))));
                end else begin
                    n_srsp_q.enq(tuple2(in_dir, pack(msgRspNo(px, py))));
                end
            end else begin
                n_srsp_q.enq(tuple2(in_dir, pack(msgRspNo(px, py))));
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // Pre-credited eviction credit capture (Stage 1b, before exec_reads)
    // ------------------------------------------------------------------------
    rule bank_evict_credit (rg_evicting && !rg_evict_done_pend[0] && !rg_evict_wr_cred[0]
                            && !rg_evict_rd_Flight[0] && w_oc_wr_grant);
        rg_evict_wr_cred[0] <= True;
    endrule

    // ------------------------------------------------------------------------
    // Stage 1a: Registered Off-Chip Credit Demand Snapshots (Beginning of Cycle)
    // ------------------------------------------------------------------------
    Bool oc_pipe_free_s0 = !isValid(rg_oc_pb_stage) && !isValid(rg_oc_lat_hold[0]);

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_credit_snaps (rg_free_sram_snap != free_sram
                             || rg_cap_sram_snap != cap_sram
                             || rg_free_oc_snap != free_oc
                             || rg_fl_ready_snap != fl_ready
                             || rg_free_vp_snap != free_vp
                             || rg_evict_pend_snap != rg_evict_done_pend[0]
                             || rg_oc_wr_want || rg_oc_rd_want
                             || rg_evicting || rg_rmw_state[0] != RMW_IDLE
                             || isValid(rg_l_wr_q[0]) || n_store_q.notEmpty
                             || rmw_remote_q.notEmpty || rmw_local_q.notEmpty
                             || n_req_data_q.notEmpty || isValid(rg_l_rd_q[0]));
        rg_free_sram_snap  <= free_sram;
        rg_cap_sram_snap   <= cap_sram;
        rg_free_oc_snap    <= free_oc;
        rg_fl_ready_snap   <= fl_ready;
        rg_free_vp_snap    <= free_vp;
        rg_evict_pend_snap <= rg_evict_done_pend[0];
        Bool want_oc_wr = (rg_evicting && !rg_evict_done_pend[0] && !rg_evict_wr_cred[0] && !rg_evict_rd_Flight[0])
                       || (rg_rmw_state[0] == RMW_WAIT_OCWR);
        Bool has_cand_wr = False;
        BankHandle cand_wr_h = 0;
        if (rg_l_wr_q[0] matches tagged Valid .lw &&& lw.rmw_op.kind == RMW_OVERWRITE) begin
            has_cand_wr = True;
            cand_wr_h   = lw.handle;
        end else if (n_store_q.notEmpty) begin
            PMUNocMsg nm = unpack(n_store_q.first);
            BankHandle dh = zeroExtend(pack(nm.body.loc.vp));
            if (dh < fromInteger(valueOf(LOCAL_BANK_HANDLES))) begin
                has_cand_wr = True;
                cand_wr_h   = dh;
            end
        end
        if (has_cand_wr && testBankBit(rg_handle_is_oc_bmap, cand_wr_h))
            want_oc_wr = True;
        rg_oc_wr_want <= want_oc_wr;

        Bool has_cand_rd = False;
        BankHandle cand_rd_h = 0;
        if (rg_rmw_state[0] == RMW_IDLE && (rmw_remote_q.notEmpty || rmw_local_q.notEmpty)) begin
            RmwWorkItem ri = rmw_remote_q.notEmpty ? rmw_remote_q.first : rmw_local_q.first;
            has_cand_rd = True;
            cand_rd_h   = ri.handle;
        end else if (n_req_data_q.notEmpty) begin
            PMUReqDataMsg rmsg = unpack(n_req_data_q.first);
            BankHandle dh = (rg_ch_active && isRemoteChainReadReq(rmsg.body)) ? rg_ch_handle : zeroExtend(pack(rmsg.body.loc.vp));
            if (!isRemoteFooterPrefetchReq(rmsg.body) && !isRemoteFooterBatchReq(rmsg.body)
                && dh < fromInteger(valueOf(LOCAL_BANK_HANDLES))) begin
                has_cand_rd = True;
                cand_rd_h   = dh;
            end
        end else if (rg_l_rd_q[0] matches tagged Valid {.lh, .*, .*}) begin
            has_cand_rd = True;
            cand_rd_h   = lh;
        end
        Bool want_oc_rd = oc_pipe_free_s0 && has_cand_rd
                       && testBankBit(rg_handle_is_oc_bmap, cand_rd_h);
        rg_oc_rd_want <= want_oc_rd;
    endrule

    // Canonical bank_link_rf updater (Local upd_footer_or_seal + Donor NocClose + in-band next_page)
    RWire#(Tuple3#(BankHandle, FrameOffset, Maybe#(PageHandle))) rw_inband_link <- mkRWire;

    rule exec_footer_link_and_close (rg_inited && (isValid(rw_inband_link.wget)
                                                   || isValid(rg_l_fupd_q[0])
                                                   || n_close_q.notEmpty));
        Bool has_inb = isValid(rw_inband_link.wget);
        Bool has_l_fupd = !has_inb && isValid(rg_l_fupd_q[0])
                       && (!fromMaybe(?, rg_l_fupd_q[0]).terminal_none || prog_seal_q.notFull);
        PMUNocMsg close_nm = unpack(n_close_q.first);
        BankHandle seal_h = has_inb
            ? tpl_1(fromMaybe(?, rw_inband_link.wget))
            : (has_l_fupd
                ? fromMaybe(?, rg_l_fupd_q[0]).handle
                : zeroExtend(pack(close_nm.body.loc.vp)));
        BankHandle seal_sh  = clampBankHandle(seal_h);
        VPMapping seal_m    = bank_map.sub(seal_sh);
        Bit#(24)  eg        = alloc_gen_rf.sub(seal_sh);
        Bool      seal_val  = testBankBit(rg_handle_valid_bmap, seal_h);
        Bool      seal_sram = testBankBit(rg_handle_sram_bmap, seal_h);
        Bool      mark_link = False;

        if (rw_inband_link.wget matches tagged Valid {.lh, .lidx, .m_lnxt}) begin
            mark_link = True;
            if (m_lnxt matches tagged Valid .lnxt)
                bank_link_rf.upd(clampBankHandle(lh), BankLinkEntry { gen: eg, link_idx: lidx, next_ref: lnxt });
            else
                bank_link_rf.upd(clampBankHandle(lh), BankLinkEntry { gen: 24'd0, link_idx: 0, next_ref: VPReference { x: 0, y: 0, vp: 0 } });
        end else if (has_l_fupd) begin
            LocalBankFooterUpd fupd = fromMaybe(?, rg_l_fupd_q[0]);
            rg_l_fupd_q[0] <= tagged Invalid;
            if (fupd.next_page matches tagged Valid .np) begin
                mark_link = True;
                bank_link_rf.upd(seal_sh, BankLinkEntry { gen: eg, link_idx: fupd.idx, next_ref: np });
            end
            if (fupd.terminal_none)
                prog_seal_q.enq(tuple2(fupd.handle, fupd.idx));
            if (fupd.seal_evict && seal_val && seal_sram && fupd.evict_pri < 7)
                rw_ec_insert_seal.wset(tuple3(truncate(pack(seal_m.set)), fupd.evict_pri, fupd.handle));
        end else if (n_close_q.notEmpty && prog_seal_q.notFull) begin
            PMUNocMsg nm = close_nm;
            n_close_q.deq;
            BankHandle h = seal_h;
            FrameOffset idx = truncate(pack(nm.body.loc.idx));
            if (nm.body.next matches tagged Valid .nl) begin
                mark_link = True;
                VPReference nref = VPReference { x: nl.x, y: nl.y, vp: nl.vp };
                bank_link_rf.upd(seal_sh, BankLinkEntry { gen: eg, link_idx: idx, next_ref: nref });
            end
            if (nm.body.eos)
                prog_seal_q.enq(tuple2(h, idx));
            EvictPri pri = truncate(pack(nm.body.store_rank));
            if (seal_val && seal_sram && pri < 7)
                rw_ec_insert_seal.wset(tuple3(truncate(pack(seal_m.set)), pri, h));
        end
        if (mark_link)
            rg_link_init_bmap <= updBankBit(rg_link_init_bmap, seal_h, True);
    endrule

    Bool evict_pb_arriving = isValid(rg_sram_pb_stage) && (fromMaybe(?, rg_sram_pb_stage).kind == PB_EVICT_RD);

    rule exec_writes_and_prog (rg_inited && (evict_pb_arriving
                                             || isValid(rw_rmw_sram_commit.wget)
                                             || isValid(rw_rmw_oc_commit.wget)
                                             || isValid(rg_l_wr_q[0])
                                             || n_store_q.notEmpty
                                             || prog_seal_q.notEmpty));
        Bool used_sram_a = False;
        Bool used_oc_a   = False;

        // 1a. Eviction response arriving from mem_bram.b -> pre-credited oc_bram.a write!
        if (evict_pb_arriving) begin
            PortBStageMeta em = fromMaybe(?, rg_sram_pb_stage);
            PMUTaggedTileBits edata = fromMaybe(mem_bram.b.read(), rg_sram_pb_fwd);
            Bit#(OC_ADDR_W) oca = calcOcAddr(rg_evict_dst_set, em.offset);
            oc_bram.a.put(True, oca, edata);
            rw_oc_pa_wr.wset(tuple2(oca, edata));
            used_oc_a = True;
            cnt_evicted_tiles <= cnt_evicted_tiles + 1;
            rg_evict_rd_Flight[1] <= False;
            if (rg_evict_idx[1] == 7) begin
                rg_evict_idx[1]       <= 0;
                rg_evict_done_pend[0] <= True;
            end else begin
                rg_evict_idx[1] <= rg_evict_idx[1] + 1;
            end
        end

        // 1b. Independent II=1 local RMW ingestion into rmw_local_q (0 RegFile/BRAM ports!)
        if (rg_l_wr_q[0] matches tagged Valid .rmw_lreq &&& rmw_lreq.rmw_op.kind != RMW_OVERWRITE) begin
            Bool rmw_evict_conflict = rg_evicting && (rg_evict_handle == rmw_lreq.handle);
            if (!rmw_evict_conflict && rmw_local_q.notFull) begin
                rg_l_wr_q[0] <= tagged Invalid;
                rmw_local_q.enq(RmwWorkItem {
                    is_remote: False, origin_x: px, origin_y: py,
                    handle: rmw_lreq.handle, offset: rmw_lreq.offset, in_tile: rmw_lreq.tile,
                    rmw_op: rmw_lreq.rmw_op, needs_succ: False,
                    page_complete: rmw_lreq.page_complete, terminal_none: rmw_lreq.terminal_none,
                    evict_pri: rmw_lreq.evict_pri
                });
            end
        end

        // Select single candidate handle for this cycle's write/prog commit (1 RegFile port!)
        Bit#(3) sel = 0; // 1=rmw_sram, 2=rmw_oc, 3=local_wr_overwrite, 4=donor_wr, 5=prog_seal
        BankHandle cand_h = 0;
        if (rw_rmw_sram_commit.wget matches tagged Valid {.rh, .*, .*, .*}) begin
            sel = 1;
            cand_h = rh;
        end else if (rw_rmw_oc_commit.wget matches tagged Valid {.rh2, .*, .*, .*} &&& !used_oc_a) begin
            sel = 2;
            cand_h = rh2;
        end else if (rg_l_wr_q[0] matches tagged Valid .lreq &&& lreq.rmw_op.kind == RMW_OVERWRITE) begin
            sel = 3;
            cand_h = lreq.handle;
        end else if (n_store_q.notEmpty) begin
            PMUNocMsg nm0 = unpack(n_store_q.first);
            sel = 4;
            cand_h = zeroExtend(pack(nm0.body.loc.vp));
        end else if (prog_seal_q.notEmpty) begin
            sel = 5;
            cand_h = tpl_1(prog_seal_q.first);
        end

        BankHandle    cand_sh = clampBankHandle(cand_h);
        VPMapping     cm   = bank_map.sub(cand_sh);
        Bit#(24)      ceg  = alloc_gen_rf.sub(cand_sh);
        BankProgEntry cpe  = bank_prog_rf.sub(cand_sh);
        Bool          cval = testBankBit(rg_handle_valid_bmap, cand_h);
        Bool          cpok = cval && testBankBit(rg_prog_init_bmap, cand_h) && (cpe.gen == ceg);
        Bit#(8)       cfv0 = cpok ? cpe.frame_valid : 8'd0;
        Bool          ctn0 = cpok ? cpe.terminal_none : False;
        Bool          mark_prog = False;
        Bit#(SETS)    nxt_prev_bmap = rg_prev_init_bmap;
        Bool          mark_prev = False;

        if (sel == 1) begin
            match {.*, .roff, .rtt, .rtn} = fromMaybe(?, rw_rmw_sram_commit.wget);
            Bit#(ON_ADDR_W) ona = calcOnAddr(cm.set, roff);
            mem_bram.a.put(True, ona, pack(rtt));
            rw_sram_pa_wr.wset(tuple2(ona, pack(rtt)));
            FrameOffset cidx = (cpok && cfv0 != 0) ? max(cpe.commit_idx, roff) : roff;
            mark_prog = True;
            bank_prog_rf.upd(cand_sh, BankProgEntry {
                gen: ceg, commit_idx: cidx,
                terminal_none: ctn0 || rtn,
                frame_valid: cfv0 | (8'd1 << roff)
            });
        end else if (sel == 2) begin
            match {.*, .roff, .rtt, .rtn} = fromMaybe(?, rw_rmw_oc_commit.wget);
            Bit#(OC_ADDR_W) oca = calcOcAddr(cm.set, roff);
            oc_bram.a.put(True, oca, pack(rtt));
            rw_oc_pa_wr.wset(tuple2(oca, pack(rtt)));
            cnt_oc_store_tiles <= cnt_oc_store_tiles + 1;
            FrameOffset cidx = (cpok && cfv0 != 0) ? max(cpe.commit_idx, roff) : roff;
            mark_prog = True;
            bank_prog_rf.upd(cand_sh, BankProgEntry {
                gen: ceg, commit_idx: cidx,
                terminal_none: ctn0 || rtn,
                frame_valid: cfv0 | (8'd1 << roff)
            });
        end else if (sel == 3) begin
            LocalBankWriteReq lreq = fromMaybe(?, rg_l_wr_q[0]);
            Bool evict_conflict = rg_evicting && (rg_evict_handle == cand_h);
            if (!evict_conflict) begin
                if (cm.kind == LOC_ONCHIP && !used_sram_a) begin
                    rg_l_wr_q[0] <= tagged Invalid;
                    Bit#(ON_ADDR_W) ona = calcOnAddr(cm.set, lreq.offset);
                    mem_bram.a.put(True, ona, pack(lreq.tile));
                    rw_sram_pa_wr.wset(tuple2(ona, pack(lreq.tile)));
                    cnt_local_store_tiles <= cnt_local_store_tiles + 1;
                    Bool reset_reuse = (lreq.offset == 0) && ctn0;
                    Bit#(8) base_fv = reset_reuse ? 8'd0 : (lreq.terminal_none ? (cfv0 & ((8'd2 << lreq.offset) - 8'd1)) : cfv0);
                    FrameOffset cidx = (lreq.terminal_none || reset_reuse || !cpok || cfv0 == 0) ? lreq.offset : max(cpe.commit_idx, lreq.offset);
                    mark_prog = True;
                    bank_prog_rf.upd(cand_sh, BankProgEntry {
                        gen: ceg, commit_idx: cidx,
                        terminal_none: reset_reuse ? lreq.terminal_none : (ctn0 || lreq.terminal_none),
                        frame_valid: base_fv | (8'd1 << lreq.offset)
                    });
                    if (isValid(lreq.next_page) || lreq.terminal_none || reset_reuse) begin
                        Bool is_prev_piggy = (lreq.offset == 0) && !lreq.terminal_none && isValid(lreq.next_page);
                        if (is_prev_piggy) begin
                            Bit#(SETS_LOG) ps7 = truncate(pack(cm.set));
                            bank_prev_rf.upd(ps7, BankPrevEntry { gen: ceg, prev_ref: fromMaybe(?, lreq.next_page) });
                            nxt_prev_bmap[ps7] = 1'b1;
                            mark_prev = True;
                        end
                        if ((!is_prev_piggy && isValid(lreq.next_page)) || lreq.terminal_none || reset_reuse)
                            rw_inband_link.wset(tuple3(cand_h, lreq.offset, is_prev_piggy ? tagged Invalid : lreq.next_page));
                    end
                    if ((lreq.page_complete || lreq.offset == 7) && lreq.evict_pri < 7)
                        rw_ec_insert_wr.wset(tuple3(truncate(pack(cm.set)), lreq.evict_pri, cand_h));
                end else if (cm.kind == LOC_OFFCHIP && !used_oc_a && w_oc_wr_grant) begin
                    rg_l_wr_q[0] <= tagged Invalid;
                    Bit#(OC_ADDR_W) oca = calcOcAddr(cm.set, lreq.offset);
                    oc_bram.a.put(True, oca, pack(lreq.tile));
                    rw_oc_pa_wr.wset(tuple2(oca, pack(lreq.tile)));
                    cnt_oc_store_tiles <= cnt_oc_store_tiles + 1;
                    Bool reset_reuse = (lreq.offset == 0) && ctn0;
                    Bit#(8) base_fv = reset_reuse ? 8'd0 : (lreq.terminal_none ? (cfv0 & ((8'd2 << lreq.offset) - 8'd1)) : cfv0);
                    FrameOffset cidx = (lreq.terminal_none || reset_reuse || !cpok || cfv0 == 0) ? lreq.offset : max(cpe.commit_idx, lreq.offset);
                    mark_prog = True;
                    bank_prog_rf.upd(cand_sh, BankProgEntry {
                        gen: ceg, commit_idx: cidx,
                        terminal_none: reset_reuse ? lreq.terminal_none : (ctn0 || lreq.terminal_none),
                        frame_valid: base_fv | (8'd1 << lreq.offset)
                    });
                    if (isValid(lreq.next_page) || lreq.terminal_none || reset_reuse) begin
                        Bool is_prev_piggy = (lreq.offset == 0) && !lreq.terminal_none && isValid(lreq.next_page);
                        if (is_prev_piggy) begin
                            Bit#(SETS_LOG) ps7 = truncate(pack(cm.set));
                            bank_prev_rf.upd(ps7, BankPrevEntry { gen: ceg, prev_ref: fromMaybe(?, lreq.next_page) });
                            nxt_prev_bmap[ps7] = 1'b1;
                            mark_prev = True;
                        end
                        if ((!is_prev_piggy && isValid(lreq.next_page)) || lreq.terminal_none || reset_reuse)
                            rw_inband_link.wset(tuple3(cand_h, lreq.offset, is_prev_piggy ? tagged Invalid : lreq.next_page));
                    end
                end
            end
        end else if (sel == 4) begin
            PMUNocMsg nm = unpack(n_store_q.first);
            FrameOffset idx = truncate(pack(nm.body.loc.idx));
            Bool evict_conflict = rg_evicting && (rg_evict_handle == cand_h);
            Maybe#(PageHandle) m_np = tagged Invalid;
            if (nm.body.next matches tagged Valid .nl)
                m_np = tagged Valid (VPReference { x: nl.x, y: nl.y, vp: nl.vp });
            if (!evict_conflict && cval) begin
                if (cm.kind == LOC_ONCHIP && !used_sram_a) begin
                    n_store_q.deq;
                    Bit#(ON_ADDR_W) ona = calcOnAddr(cm.set, idx);
                    mem_bram.a.put(True, ona, pack(nm.body.data));
                    rw_sram_pa_wr.wset(tuple2(ona, pack(nm.body.data)));
                    cnt_neighbor_hosted <= cnt_neighbor_hosted + 1;
                    Bool reset_reuse = (idx == 0) && ctn0;
                    Bit#(8) base_fv = reset_reuse ? 8'd0 : (nm.body.eos ? (cfv0 & ((8'd2 << idx) - 8'd1)) : cfv0);
                    FrameOffset cidx = (nm.body.eos || reset_reuse || !cpok || cfv0 == 0) ? idx : max(cpe.commit_idx, idx);
                    mark_prog = True;
                    bank_prog_rf.upd(cand_sh, BankProgEntry {
                        gen: ceg, commit_idx: cidx,
                        terminal_none: reset_reuse ? nm.body.eos : (ctn0 || nm.body.eos),
                        frame_valid: base_fv | (8'd1 << idx)
                    });
                    if (isValid(m_np) || nm.body.eos || reset_reuse) begin
                        Bool is_prev_piggy = False;
                        if (nm.body.next matches tagged Valid .nl &&& pack(nl.idx) == 3'd7 && idx == 0 && !nm.body.eos)
                            is_prev_piggy = True;
                        if (is_prev_piggy) begin
                            Bit#(SETS_LOG) ps7 = truncate(pack(cm.set));
                            bank_prev_rf.upd(ps7, BankPrevEntry { gen: ceg, prev_ref: fromMaybe(?, m_np) });
                            nxt_prev_bmap[ps7] = 1'b1;
                            mark_prev = True;
                        end
                        if ((!is_prev_piggy && isValid(m_np)) || nm.body.eos || reset_reuse)
                            rw_inband_link.wset(tuple3(cand_h, idx, is_prev_piggy ? tagged Invalid : m_np));
                    end
                    EvictPri pri = truncate(pack(nm.body.store_rank));
                    if ((nm.body.eos || idx == 7) && pri < 7)
                        rw_ec_insert_wr.wset(tuple3(truncate(pack(cm.set)), pri, cand_h));
                end else if (cm.kind == LOC_OFFCHIP && !used_oc_a && w_oc_wr_grant) begin
                    n_store_q.deq;
                    Bit#(OC_ADDR_W) oca = calcOcAddr(cm.set, idx);
                    oc_bram.a.put(True, oca, pack(nm.body.data));
                    rw_oc_pa_wr.wset(tuple2(oca, pack(nm.body.data)));
                    cnt_oc_store_tiles <= cnt_oc_store_tiles + 1;
                    Bool reset_reuse = (idx == 0) && ctn0;
                    Bit#(8) base_fv = reset_reuse ? 8'd0 : (nm.body.eos ? (cfv0 & ((8'd2 << idx) - 8'd1)) : cfv0);
                    FrameOffset cidx = (nm.body.eos || reset_reuse || !cpok || cfv0 == 0) ? idx : max(cpe.commit_idx, idx);
                    mark_prog = True;
                    bank_prog_rf.upd(cand_sh, BankProgEntry {
                        gen: ceg, commit_idx: cidx,
                        terminal_none: reset_reuse ? nm.body.eos : (ctn0 || nm.body.eos),
                        frame_valid: base_fv | (8'd1 << idx)
                    });
                    if (isValid(m_np) || nm.body.eos || reset_reuse) begin
                        Bool is_prev_piggy = False;
                        if (nm.body.next matches tagged Valid .nl &&& pack(nl.idx) == 3'd7 && idx == 0 && !nm.body.eos)
                            is_prev_piggy = True;
                        if (is_prev_piggy) begin
                            Bit#(SETS_LOG) ps7 = truncate(pack(cm.set));
                            bank_prev_rf.upd(ps7, BankPrevEntry { gen: ceg, prev_ref: fromMaybe(?, m_np) });
                            nxt_prev_bmap[ps7] = 1'b1;
                            mark_prev = True;
                        end
                        if ((!is_prev_piggy && isValid(m_np)) || nm.body.eos || reset_reuse)
                            rw_inband_link.wset(tuple3(cand_h, idx, is_prev_piggy ? tagged Invalid : m_np));
                    end
                end
            end
        end else if (sel == 5) begin
            let {.*, sidx} = prog_seal_q.first;
            prog_seal_q.deq;
            FrameOffset cidx = (cpok && cfv0 != 0) ? max(cpe.commit_idx, sidx) : sidx;
            mark_prog = True;
            bank_prog_rf.upd(cand_sh, BankProgEntry {
                gen: ceg, commit_idx: cidx, terminal_none: True, frame_valid: cfv0
            });
        end
        if (mark_prog)
            rg_prog_init_bmap <= updBankBit(rg_prog_init_bmap, cand_h, True);
        if (mark_prev)
            rg_prev_init_bmap <= nxt_prev_bmap;
    endrule

    // ------------------------------------------------------------------------
    // Response Capture for SRAM PortB, Off-Chip PortB & RMW Unit Progression
    // ------------------------------------------------------------------------
    function Maybe#(VPStorageLoc) computeAccumSuccFromFtr(BankPageFooter ftr, BankHandle h, FrameOffset idx);
        Maybe#(VPStorageLoc) nxt = tagged Invalid;
        if (ftr.has_link && idx == ftr.link_idx)
            nxt = tagged Valid VPStorageLoc {
                x: ftr.next_ref.x, y: ftr.next_ref.y, vp: ftr.next_ref.vp, idx: 0
            };
        else if (idx < ftr.commit_idx)
            nxt = tagged Valid VPStorageLoc {
                x: px, y: py, vp: unpack(truncate(h)), idx: unpack(idx + 1)
            };
        return nxt;
    endfunction

    rule capture_pb_and_step_rmw (rg_inited && (isValid(rg_sram_pb_stage)
                                                || isValid(rg_oc_pb_stage)
                                                || isValid(rg_oc_lat_hold[0])
                                                || donor_ftr_rep_q.notEmpty
                                                || donor_fb_rep_q.notEmpty
                                                || rg_rmw_state[0] == RMW_WAIT_OCWR));
        Bool used_l_rsp  = False;
        Bool used_n_rep  = False;
        Bool used_n_ack  = False;
        Bool used_rmw_st = False;
        RmwWorkItem rcur = rg_rmw_cur[0];
        Bool has_sram_cap = isValid(rg_sram_pb_stage);
        BankHandle cap_h = has_sram_cap
            ? fromMaybe(?, rg_sram_pb_stage).handle
            : (isValid(rg_oc_lat_hold[0]) ? tpl_1(fromMaybe(?, rg_oc_lat_hold[0])).handle : 0);
        BankPageFooter cap_ftr = readEffectiveFooter(cap_h);

        // 1. Capture 1-cc SRAM PortB read response
        if (rg_sram_pb_stage matches tagged Valid .sm) begin
            PMUTaggedTileBits rbits = fromMaybe(mem_bram.b.read(), rg_sram_pb_fwd);
            PMUTaggedTile rtt = unpack(rbits);
            BankPageFooter ftr = cap_ftr;
            case (sm.kind)
                PB_LOCAL_RD: begin
                    l_rd_rsp_q.enq(pack(LocalBankReadRsp {
                        tag: sm.rob_tag, tile: rtt, was_offchip: False, footer: ftr
                    }));
                    used_l_rsp = True;
                end
                PB_DONOR_RD: begin
                    PMUNocMsg rep = sm.is_chain_burst
                        ? encodeRemoteChainLoadRsp(
                              px, py, sm.cli_x, sm.cli_y,
                              unpack(truncate(sm.handle)), sm.offset,
                              unpack(sm.rob_tag[4:0]), sm.chain_is_last, rtt, ftr
                          )
                        : (sm.is_legacy_burst
                            ? msgLoad(px, py,
                                      VPStorageLoc { x: px, y: py, vp: unpack(truncate(sm.handle)), idx: unpack(sm.offset) },
                                      rtt, sm.leg_next, sm.cli_x, sm.cli_y)
                            : encodeRemoteLoadRsp(
                                  px, py, sm.cli_x, sm.cli_y,
                                  unpack(truncate(sm.handle)), sm.rob_tag, rtt, ftr
                              ));
                    n_reply_q.enq(pack(rep));
                    used_n_rep = True;
                end
                PB_RMW_RD: begin
                    PMUTaggedTile merged = applyAtomicRmw(rtt, rcur.in_tile, rcur.rmw_op);
                    rw_rmw_sram_commit.wset(tuple4(rcur.handle, rcur.offset, merged, rcur.terminal_none));
                    if (rcur.is_remote) begin
                        n_accum_ack_q.enq(pack(PMUAccumCompletion {
                            target_x: rcur.origin_x,
                            target_y: rcur.origin_y,
                            loc:      VPStorageLoc { x: px, y: py, vp: unpack(truncate(rcur.handle)), idx: unpack(rcur.offset) },
                            next:     computeAccumSuccFromFtr(ftr, rcur.handle, rcur.offset),
                            st:       merged.st,
                            t_st:     merged.t_st,
                            et:       merged.et
                        }));
                        used_n_ack = True;
                    end
                    rg_rmw_state[0] <= RMW_IDLE;
                    used_rmw_st = True;
                end
                default: noAction; // PB_EVICT_RD handled in exec_writes_and_prog
            endcase
        end

        // 2. Capture 1-cc OC BRAM read into OFFCHIP_LATENCY timer
        if (rg_oc_pb_stage matches tagged Valid .om) begin
            PMUTaggedTileBits obits = fromMaybe(oc_bram.b.read(), rg_oc_pb_fwd);
            UInt#(4) init_lat = (valueOf(OFFCHIP_LATENCY) > 1)
                ? fromInteger(valueOf(OFFCHIP_LATENCY) - 1) : 0;
            rg_oc_lat_hold[0] <= tagged Valid tuple2(om, obits);
            rg_oc_lat_rem     <= init_lat;
            cnt_oc_reload_tiles <= cnt_oc_reload_tiles + 1;
        end else if (rg_oc_lat_hold[0] matches tagged Valid {.om, .obits}) begin
            if (rg_oc_lat_rem > 0) begin
                rg_oc_lat_rem <= rg_oc_lat_rem - 1;
            end else if (!has_sram_cap) begin
                PMUTaggedTile ott = unpack(obits);
                BankPageFooter ftr = cap_ftr;
                case (om.kind)
                    PB_LOCAL_RD: begin
                        if (!used_l_rsp && l_rd_rsp_q.notFull) begin
                            l_rd_rsp_q.enq(pack(LocalBankReadRsp {
                                tag: om.rob_tag, tile: ott, was_offchip: True, footer: ftr
                            }));
                            rg_oc_lat_hold[0] <= tagged Invalid;
                            used_l_rsp = True;
                        end
                    end
                    PB_DONOR_RD: begin
                        if (!used_n_rep && n_reply_q.notFull) begin
                            PMUNocMsg rep = om.is_chain_burst
                                ? encodeRemoteChainLoadRsp(
                                      px, py, om.cli_x, om.cli_y,
                                      unpack(truncate(om.handle)), om.offset,
                                      unpack(om.rob_tag[4:0]), om.chain_is_last, ott, ftr
                                  )
                                : (om.is_legacy_burst
                                    ? msgLoad(px, py,
                                              VPStorageLoc { x: px, y: py, vp: unpack(truncate(om.handle)), idx: unpack(om.offset) },
                                              ott, om.leg_next, om.cli_x, om.cli_y)
                                    : encodeRemoteLoadRsp(
                                          px, py, om.cli_x, om.cli_y,
                                          unpack(truncate(om.handle)), om.rob_tag, ott, ftr
                                      ));
                            n_reply_q.enq(pack(rep));
                            rg_oc_lat_hold[0] <= tagged Invalid;
                            used_n_rep = True;
                        end
                    end
                    PB_RMW_RD: begin
                        if (!used_rmw_st) begin
                            PMUTaggedTile merged = applyAtomicRmw(ott, rcur.in_tile, rcur.rmw_op);
                            rg_rmw_merged     <= merged;
                            rg_rmw_succ       <= computeAccumSuccFromFtr(ftr, rcur.handle, rcur.offset);
                            rg_rmw_state[0]   <= RMW_WAIT_OCWR;
                            rg_oc_lat_hold[0] <= tagged Invalid;
                            used_rmw_st = True;
                        end
                    end
                    default: begin
                        rg_oc_lat_hold[0] <= tagged Invalid;
                    end
                endcase
            end
        end

        // 2b. Zero-BRAM donor footer-prefetch / 4-page footer-batch reply
        if (!used_n_rep && n_reply_q.notFull) begin
            if (donor_ftr_rep_q.notEmpty) begin
                n_reply_q.enq(donor_ftr_rep_q.first);
                donor_ftr_rep_q.deq;
                used_n_rep = True;
            end else if (donor_fb_rep_q.notEmpty) begin
                n_reply_q.enq(donor_fb_rep_q.first);
                donor_fb_rep_q.deq;
                used_n_rep = True;
            end
        end

        // 3. Complete Off-Chip RMW writeback once oc_wr_grant arrives
        if (!used_rmw_st && !used_n_ack && rg_rmw_state[0] == RMW_WAIT_OCWR && w_oc_wr_grant && !evict_pb_arriving
            && (!rcur.is_remote || n_accum_ack_q.notFull)) begin
            rw_rmw_oc_commit.wset(tuple4(rcur.handle, rcur.offset, rg_rmw_merged, rcur.terminal_none));
            if (rcur.is_remote) begin
                n_accum_ack_q.enq(pack(PMUAccumCompletion {
                    target_x: rcur.origin_x,
                    target_y: rcur.origin_y,
                    loc:      VPStorageLoc { x: px, y: py, vp: unpack(truncate(rcur.handle)), idx: unpack(rcur.offset) },
                    next:     rg_rmw_succ,
                    st:       rg_rmw_merged.st,
                    t_st:     rg_rmw_merged.t_st,
                    et:       rg_rmw_merged.et
                }));
            end
            rg_rmw_state[0] <= RMW_IDLE;
        end
    endrule

    // ------------------------------------------------------------------------
    // 0-BRAM-Port Local Footer Read Server & 4-Page Intra-Donor Batch Walker
    // (Shares 1 unified lookup port across single local footer & 4-hop batch!)
    // ------------------------------------------------------------------------
    rule exec_local_and_batch_footer_rd (rg_inited && (rg_fb_active
                                                       || isValid(rw_start_rem_fb.wget)
                                                       || (l_ftr_req_q.notEmpty && l_ftr_rsp_q.notFull)
                                                       || l_fb_req_q.notEmpty));
        Bool do_single = !rg_fb_active && !isValid(rw_start_rem_fb.wget)
                      && l_ftr_req_q.notEmpty && l_ftr_rsp_q.notFull;
        BankHandle fh  = do_single ? tpl_1(l_ftr_req_q.first) : rg_fb_cur_h;
        BankHandle fsh = clampBankHandle(fh);
        Bool fh_val    = (fh < fromInteger(valueOf(LOCAL_BANK_HANDLES))) && testBankBit(rg_handle_valid_bmap, fh);
        VPMapping fm   = bank_map.sub(fsh);
        Bit#(24) feg   = alloc_gen_rf.sub(fsh);
        BankProgEntry fpe = bank_prog_rf.sub(fsh);
        BankLinkEntry fle = bank_link_rf.sub(fsh);
        Bit#(SETS_LOG) fs7 = truncate(pack(fm.set));
        BankPrevEntry fprv = bank_prev_rf.sub(fs7);

        Bool prog_ok = fh_val && testBankBit(rg_prog_init_bmap, fh) && (fpe.gen == feg);
        Bool link_ok = fh_val && testBankBit(rg_link_init_bmap, fh) && (fle.gen == feg);
        Bool prev_ok = fh_val && (fm.kind == LOC_ONCHIP) && (rg_prev_init_bmap[fs7] == 1'b1) && (fprv.gen == feg);
        BankPageFooter ftr = BankPageFooter {
            has_link:      link_ok,
            next_ref:      link_ok ? fle.next_ref : VPReference { x: 0, y: 0, vp: 0 },
            link_idx:      link_ok ? fle.link_idx : 0,
            commit_idx:    prog_ok ? fpe.commit_idx : 0,
            terminal_none: prog_ok ? fpe.terminal_none : False
        };
        VPReference prev_pg = prev_ok ? fprv.prev_ref : VPReference { x: 0, y: 0, vp: 0 };

        if (!rg_fb_active) begin
            if (rw_start_rem_fb.wget matches tagged Valid {.cx, .cy, .spg, .bwd, .mh}) begin
                rg_fb_active   <= True;
                rg_fb_is_local <= False;
                rg_fb_is_bwd   <= bwd;
                rg_fb_cli_x    <= cx;
                rg_fb_cli_y    <= cy;
                rg_fb_start_pg <= spg;
                rg_fb_cur_h    <= clampBankHandle(zeroExtend(pack(spg.vp)));
                rg_fb_rem      <= mh;
                rg_fb_cnt      <= 0;
                rg_fb_links    <= replicate(VPReference { x: 0, y: 0, vp: 0 });
            end else if (do_single) begin
                let {sh0, is_io} = l_ftr_req_q.first;
                l_ftr_req_q.deq;
                l_ftr_rsp_q.enq(tuple3(sh0, is_io, pack(ftr)));
            end else if (l_fb_req_q.notEmpty) begin
                IoFooterBatchReq lreq = unpack(l_fb_req_q.first);
                l_fb_req_q.deq;
                rg_fb_active   <= True;
                rg_fb_is_local <= True;
                rg_fb_is_bwd   <= lreq.is_bwd;
                rg_fb_cli_x    <= px;
                rg_fb_cli_y    <= py;
                rg_fb_start_pg <= lreq.start_page;
                rg_fb_cur_h    <= pageHandleToBank(lreq.start_page);
                rg_fb_rem      <= zeroExtend(lreq.hops_m1) + 1;
                rg_fb_cnt      <= 0;
                rg_fb_links    <= replicate(VPReference { x: 0, y: 0, vp: 0 });
            end
        end else begin
            Bool step_ok = rg_fb_is_bwd ? prev_ok : link_ok;
            PageHandle lpg = rg_fb_is_bwd ? prev_pg : ftr.next_ref;
            Vector#(4, PageHandle) nlinks = rg_fb_links;
            if (step_ok && rg_fb_cnt < 4)
                nlinks[rg_fb_cnt] = lpg;
            UInt#(3) ncnt = (step_ok && rg_fb_cnt < 4) ? (rg_fb_cnt + 1) : rg_fb_cnt;
            Bool same_pmu = step_ok && (lpg.x == px) && (lpg.y == py);
            Bool more     = same_pmu && (rg_fb_rem > 1);
            if (more) begin
                rg_fb_cur_h <= clampBankHandle(zeroExtend(pack(lpg.vp)));
                rg_fb_rem   <= rg_fb_rem - 1;
                rg_fb_cnt   <= ncnt;
                rg_fb_links <= nlinks;
            end else begin
                IoFooterBatchRsp brsp = IoFooterBatchRsp {
                    start_page: rg_fb_start_pg,
                    is_bwd:     rg_fb_is_bwd,
                    count:      ncnt,
                    links:      nlinks
                };
                if (rg_fb_is_local) begin
                    if (l_fb_rsp_q.notFull) begin
                        l_fb_rsp_q.enq(pack(brsp));
                        rg_fb_active <= False;
                    end
                end else begin
                    if (donor_fb_rep_q.notFull) begin
                        PMUNocMsg rep = encodeRemoteFooterBatchRsp(px, py, rg_fb_cli_x, rg_fb_cli_y, brsp);
                        donor_fb_rep_q.enq(pack(rep));
                        rg_fb_active <= False;
                    end
                end
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // Single Canonical PortB Read Arbiter (mem_bram.b & oc_bram.b)
    // ------------------------------------------------------------------------
    Bool oc_pipe_free_s1 = !isValid(rg_oc_pb_stage) && !isValid(rg_oc_lat_hold[1]);

    rule exec_reads (rg_inited && (rg_evicting
                                   || rmw_remote_q.notEmpty
                                   || rmw_local_q.notEmpty
                                   || n_req_data_q.notEmpty
                                   || isValid(rg_l_rd_q[0])));
        Maybe#(BankHandle) pend_wr_h = tagged Invalid;
        Bool pend_wr_is_rmw = False;
        if (rg_l_wr_q[0] matches tagged Valid .wreq) begin
            pend_wr_h      = tagged Valid wreq.handle;
            pend_wr_is_rmw = (wreq.rmw_op.kind != RMW_OVERWRITE);
        end

        if (rg_evicting && !rg_evict_done_pend[0] && rg_evict_wr_cred[1] && !rg_evict_rd_Flight[0]) begin
            Bit#(ON_ADDR_W) ona = calcOnAddr(rg_evict_src_set, rg_evict_idx[0]);
            mem_bram.b.put(False, ona, ?);
            rw_sram_pb_rd.wset(tuple2(ona, PortBStageMeta {
                kind: PB_EVICT_RD, handle: rg_evict_handle, offset: rg_evict_idx[0],
                rob_tag: 0, cli_x: 0, cli_y: 0, is_legacy_burst: False, leg_next: tagged Invalid,
                is_chain_burst: False, chain_is_last: False
            }));
            rg_evict_wr_cred[1]   <= False;
            rg_evict_rd_Flight[0] <= True;
        end else begin
            Bit#(2) rsel = 0; // 1=rmw, 2=donor, 3=local
            Bool pick_rem = rmw_remote_q.notEmpty && (!rmw_local_q.notEmpty || !rg_rmw_rr);
            RmwWorkItem ritem = pick_rem ? rmw_remote_q.first : rmw_local_q.first;
            PMUReqDataMsg dmsg = unpack(n_req_data_q.first);
            BankHandle dh = zeroExtend(pack(dmsg.body.loc.vp));
            match {.lh, .lidx, .ltag} = fromMaybe(tuple3(0, 0, 0), rg_l_rd_q[0]);

            BankHandle req_h = 0;
            if (rg_rmw_state[1] == RMW_IDLE && (rmw_remote_q.notEmpty || rmw_local_q.notEmpty)) begin
                rsel  = 1;
                req_h = ritem.handle;
            end else if (n_req_data_q.notEmpty && rg_n_rep_cnt[1] < 3) begin
                rsel  = 2;
                req_h = (rg_ch_active && isRemoteChainReadReq(dmsg.body)) ? rg_ch_handle : dh;
            end else if (isValid(rg_l_rd_q[0]) && rg_l_rsp_cnt[1] < 3) begin
                rsel  = 3;
                req_h = lh;
            end

            Bool h_in_range = (req_h < fromInteger(valueOf(LOCAL_BANK_HANDLES)));
            Bool pend_blocks_rd = (rsel != 1) || (pick_rem && !pend_wr_is_rmw);
            Bool wr_haz = (pend_blocks_rd && (pend_wr_h == tagged Valid req_h))
                       || (rg_evicting && rg_evict_handle == req_h)
                       || (rsel != 1 && rg_rmw_state[1] != RMW_IDLE && rg_rmw_cur[1].handle == req_h)
                       || (rsel == 3 && rmw_local_q.notEmpty);
            VPMapping rm = bank_map.sub(clampBankHandle(req_h));
            BankPageFooter ftr = readEffectiveFooter(req_h);
            Bit#(8) fv = readEffectiveFrameValid(req_h);
            Bool h_valid = h_in_range && testBankBit(rg_handle_valid_bmap, req_h);

            if (rsel == 1 && !wr_haz && h_valid) begin
                Bool frame_rdy = (fv[ritem.offset] == 1'b1);
                Bool succ_rdy  = !ritem.needs_succ || ftr.has_link || ftr.terminal_none || (ritem.offset < ftr.commit_idx);
                Bool ack_room  = !ritem.is_remote || n_accum_ack_q.notFull;
                if (frame_rdy && succ_rdy && ack_room) begin
                    if (rm.kind == LOC_ONCHIP) begin
                        if (pick_rem) rmw_remote_q.deq; else rmw_local_q.deq;
                        rg_rmw_rr       <= pick_rem;
                        rg_rmw_cur[1]   <= ritem;
                        rg_rmw_state[1] <= RMW_WAIT_RD;
                        Bit#(ON_ADDR_W) ona = calcOnAddr(rm.set, ritem.offset);
                        mem_bram.b.put(False, ona, ?);
                        rw_sram_pb_rd.wset(tuple2(ona, PortBStageMeta {
                            kind: PB_RMW_RD, handle: req_h, offset: ritem.offset,
                            rob_tag: 0, cli_x: ritem.origin_x, cli_y: ritem.origin_y,
                            is_legacy_burst: False, leg_next: tagged Invalid,
                            is_chain_burst: False, chain_is_last: False
                        }));
                    end else if (oc_pipe_free_s1 && w_oc_rd_grant) begin
                        if (pick_rem) rmw_remote_q.deq; else rmw_local_q.deq;
                        rg_rmw_rr       <= pick_rem;
                        rg_rmw_cur[1]   <= ritem;
                        rg_rmw_state[1] <= RMW_WAIT_RD;
                        Bit#(OC_ADDR_W) oca = calcOcAddr(rm.set, ritem.offset);
                        oc_bram.b.put(False, oca, ?);
                        rw_oc_pb_rd.wset(tuple2(oca, PortBStageMeta {
                            kind: PB_RMW_RD, handle: req_h, offset: ritem.offset,
                            rob_tag: 0, cli_x: ritem.origin_x, cli_y: ritem.origin_y,
                            is_legacy_burst: False, leg_next: tagged Invalid,
                            is_chain_burst: False, chain_is_last: False
                        }));
                    end
                end
            end else if (rsel == 2 && !wr_haz && isRemoteFooterBatchReq(dmsg.body)) begin
                if (!rg_fb_active && donor_fb_rep_q.notFull) begin
                    n_req_data_q.deq;
                    PageHandle spg = VPReference { x: px, y: py, vp: dmsg.body.loc.vp };
                    rw_start_rem_fb.wset(tuple5(
                        dmsg.hdr.origin_x, dmsg.hdr.origin_y, spg,
                        decodeRemoteFooterBatchIsBwd(dmsg.body),
                        decodeRemoteFooterBatchMaxHops(dmsg.body)
                    ));
                    rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                end
            end else if (rsel == 2 && !wr_haz && isRemoteFooterPrefetchReq(dmsg.body)) begin
                // Speculative lookahead footer prefetch: if handle was already retired/freed (!h_valid),
                // return an empty sentinel footer immediately so n_req_data_q never head-of-line blocks!
                if (donor_ftr_rep_q.notFull && (!h_valid || ftr.has_link || ftr.terminal_none)) begin
                    n_req_data_q.deq;
                    Bool is_io = decodeRemoteFooterReqIsIO(dmsg.body);
                    BankPageFooter rep_ftr = h_valid ? ftr : emptyBankPageFooter();
                    PMUNocMsg rep = encodeRemoteFooterPrefetchRsp(
                        px, py, dmsg.hdr.origin_x, dmsg.hdr.origin_y,
                        dmsg.body.loc.vp, is_io, rep_ftr
                    );
                    donor_ftr_rep_q.enq(pack(rep));
                    rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                end
            end else if (rsel == 2 && !wr_haz && h_valid) begin
                FrameOffset didx = truncate(pack(dmsg.body.loc.idx));
                Bool is_ch_req  = isRemoteChainReadReq(dmsg.body);
                Bool is_rob_req = !is_ch_req && (pack(dmsg.body.frame_limit)[7] == 1'b1);
                if (is_ch_req) begin
                    // Donor-side chained CH_IO stream-read: chase local next_ref links at 1.0 tile/cycle!
                    FrameOffset coff = rg_ch_active ? rg_ch_off  : 0;
                    UInt#(6)   cleft = rg_ch_active ? rg_ch_left : decodeRemoteChainMaxTiles(dmsg.body);
                    UInt#(5)   cslot = rg_ch_active ? rg_ch_slot : decodeRemoteChainStartSlot(dmsg.body);
                    Bool at_pg_end   = (coff == 7);
                    Bool ftr_ready   = !at_pg_end || (cleft == 1) || ftr.has_link || ftr.terminal_none;
                    Bool can_loc_nxt = at_pg_end && (cleft > 1) && ftr.has_link
                                    && (ftr.next_ref.x == px) && (ftr.next_ref.y == py);
                    Bool cont_same   = !at_pg_end && (cleft > 1)
                                    && !(ftr.terminal_none && coff == ftr.commit_idx);
                    Bool cont_ch     = cont_same || can_loc_nxt;
                    if (fv[coff] == 1'b1 && ftr_ready) begin
                        if (rm.kind == LOC_ONCHIP && oc_pipe_free_s1) begin
                            if (cont_ch) begin
                                rg_ch_active <= True;
                                rg_ch_handle <= can_loc_nxt ? clampBankHandle(zeroExtend(pack(ftr.next_ref.vp))) : req_h;
                                rg_ch_off    <= can_loc_nxt ? 0 : (coff + 1);
                                rg_ch_left   <= cleft - 1;
                                rg_ch_slot   <= cslot + 1;
                            end else begin
                                n_req_data_q.deq;
                                rg_ch_active <= False;
                            end
                            Bit#(ON_ADDR_W) ona = calcOnAddr(rm.set, coff);
                            mem_bram.b.put(False, ona, ?);
                            rw_sram_pb_rd.wset(tuple2(ona, PortBStageMeta {
                                kind: PB_DONOR_RD, handle: req_h, offset: coff,
                                rob_tag: { 1'b1, pack(cslot) },
                                cli_x: dmsg.hdr.origin_x, cli_y: dmsg.hdr.origin_y,
                                is_legacy_burst: False, leg_next: tagged Invalid,
                                is_chain_burst: True, chain_is_last: !cont_ch
                            }));
                            rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                        end else if (oc_pipe_free_s1 && w_oc_rd_grant) begin
                            if (cont_ch) begin
                                rg_ch_active <= True;
                                rg_ch_handle <= can_loc_nxt ? clampBankHandle(zeroExtend(pack(ftr.next_ref.vp))) : req_h;
                                rg_ch_off    <= can_loc_nxt ? 0 : (coff + 1);
                                rg_ch_left   <= cleft - 1;
                                rg_ch_slot   <= cslot + 1;
                            end else begin
                                n_req_data_q.deq;
                                rg_ch_active <= False;
                            end
                            Bit#(OC_ADDR_W) oca = calcOcAddr(rm.set, coff);
                            oc_bram.b.put(False, oca, ?);
                            rw_oc_pb_rd.wset(tuple2(oca, PortBStageMeta {
                                kind: PB_DONOR_RD, handle: req_h, offset: coff,
                                rob_tag: { 1'b1, pack(cslot) },
                                cli_x: dmsg.hdr.origin_x, cli_y: dmsg.hdr.origin_y,
                                is_legacy_burst: False, leg_next: tagged Invalid,
                                is_chain_burst: True, chain_is_last: !cont_ch
                            }));
                            rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                        end
                    end
                end else if (is_rob_req) begin
                    if (fv[didx] == 1'b1) begin
                        RobTag rtag = decodeRemoteReqRobTag(dmsg.body);
                        if (rm.kind == LOC_ONCHIP) begin
                            n_req_data_q.deq;
                            Bit#(ON_ADDR_W) ona = calcOnAddr(rm.set, didx);
                            mem_bram.b.put(False, ona, ?);
                            rw_sram_pb_rd.wset(tuple2(ona, PortBStageMeta {
                                kind: PB_DONOR_RD, handle: req_h, offset: didx,
                                rob_tag: rtag, cli_x: dmsg.hdr.origin_x, cli_y: dmsg.hdr.origin_y,
                                is_legacy_burst: False, leg_next: tagged Invalid,
                                is_chain_burst: False, chain_is_last: False
                            }));
                            rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                        end else if (oc_pipe_free_s1 && w_oc_rd_grant) begin
                            n_req_data_q.deq;
                            Bit#(OC_ADDR_W) oca = calcOcAddr(rm.set, didx);
                            oc_bram.b.put(False, oca, ?);
                            rw_oc_pb_rd.wset(tuple2(oca, PortBStageMeta {
                                kind: PB_DONOR_RD, handle: req_h, offset: didx,
                                rob_tag: rtag, cli_x: dmsg.hdr.origin_x, cli_y: dmsg.hdr.origin_y,
                                is_legacy_burst: False, leg_next: tagged Invalid,
                                is_chain_burst: False, chain_is_last: False
                            }));
                            rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                        end
                    end
                end else begin
                    // Legacy external msgReqLoad burst support
                    FrameOffset bidx = rg_leg_active ? rg_leg_idx : didx;
                    UInt#(8) bleft   = rg_leg_active ? rg_leg_left : dmsg.body.frame_limit;
                    Bool is_term   = (dmsg.body.discard_successor && bleft == 1)
                                  || (ftr.terminal_none && bidx == ftr.commit_idx);
                    Bool is_xpage  = !is_term && ftr.has_link && (bidx == ftr.link_idx);
                    Bool is_nframe = !is_term && !is_xpage && (bidx < 7) && (fv[bidx + 1] == 1'b1);
                    Bool leg_ready = (fv[bidx] == 1'b1) && (is_term || is_xpage || is_nframe);
                    Maybe#(VPStorageLoc) leg_nxt = is_term
                        ? tagged Invalid
                        : (is_xpage
                            ? tagged Valid (VPStorageLoc { x: ftr.next_ref.x, y: ftr.next_ref.y, vp: ftr.next_ref.vp, idx: 0 })
                            : tagged Valid (VPStorageLoc { x: px, y: py, vp: dmsg.body.loc.vp, idx: unpack(bidx + 1) }));
                    Bool cont_burst = is_nframe && (bleft != 1);
                    if (leg_ready) begin
                        if (rm.kind == LOC_ONCHIP) begin
                            if (cont_burst) begin
                                rg_leg_active <= True;
                                rg_leg_idx    <= bidx + 1;
                                rg_leg_left   <= (bleft == 0) ? 0 : (bleft - 1);
                            end else begin
                                n_req_data_q.deq;
                                rg_leg_active <= False;
                            end
                            Bit#(ON_ADDR_W) ona = calcOnAddr(rm.set, bidx);
                            mem_bram.b.put(False, ona, ?);
                            rw_sram_pb_rd.wset(tuple2(ona, PortBStageMeta {
                                kind: PB_DONOR_RD, handle: req_h, offset: bidx,
                                rob_tag: 0, cli_x: dmsg.hdr.origin_x, cli_y: dmsg.hdr.origin_y,
                                is_legacy_burst: True, leg_next: leg_nxt,
                                is_chain_burst: False, chain_is_last: False
                            }));
                            rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                        end else if (oc_pipe_free_s1 && w_oc_rd_grant) begin
                            if (cont_burst) begin
                                rg_leg_active <= True;
                                rg_leg_idx    <= bidx + 1;
                                rg_leg_left   <= (bleft == 0) ? 0 : (bleft - 1);
                            end else begin
                                n_req_data_q.deq;
                                rg_leg_active <= False;
                            end
                            Bit#(OC_ADDR_W) oca = calcOcAddr(rm.set, bidx);
                            oc_bram.b.put(False, oca, ?);
                            rw_oc_pb_rd.wset(tuple2(oca, PortBStageMeta {
                                kind: PB_DONOR_RD, handle: req_h, offset: bidx,
                                rob_tag: 0, cli_x: dmsg.hdr.origin_x, cli_y: dmsg.hdr.origin_y,
                                is_legacy_burst: True, leg_next: leg_nxt,
                                is_chain_burst: False, chain_is_last: False
                            }));
                            rg_n_rep_cnt[1] <= rg_n_rep_cnt[1] + 1;
                        end
                    end
                end
            end else if (rsel == 3 && !wr_haz && h_valid && (fv[lidx] == 1'b1)) begin
                if (rm.kind == LOC_ONCHIP) begin
                    rg_l_rd_q[0] <= tagged Invalid;
                    Bit#(ON_ADDR_W) ona = calcOnAddr(rm.set, lidx);
                    mem_bram.b.put(False, ona, ?);
                    rw_sram_pb_rd.wset(tuple2(ona, PortBStageMeta {
                        kind: PB_LOCAL_RD, handle: req_h, offset: lidx,
                        rob_tag: ltag, cli_x: px, cli_y: py,
                        is_legacy_burst: False, leg_next: tagged Invalid,
                        is_chain_burst: False, chain_is_last: False
                    }));
                    rg_l_rsp_cnt[1] <= rg_l_rsp_cnt[1] + 1;
                end else if (oc_pipe_free_s1 && w_oc_rd_grant) begin
                    rg_l_rd_q[0] <= tagged Invalid;
                    Bit#(OC_ADDR_W) oca = calcOcAddr(rm.set, lidx);
                    oc_bram.b.put(False, oca, ?);
                    rw_oc_pb_rd.wset(tuple2(oca, PortBStageMeta {
                        kind: PB_LOCAL_RD, handle: req_h, offset: lidx,
                        rob_tag: ltag, cli_x: px, cli_y: py,
                        is_legacy_burst: False, leg_next: tagged Invalid,
                        is_chain_burst: False, chain_is_last: False
                    }));
                    rg_l_rsp_cnt[1] <= rg_l_rsp_cnt[1] + 1;
                end
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // Stage 6: Canonical 1-cc PortA -> PortB Write-First Collision Bypass
    // ------------------------------------------------------------------------
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_bram_pipes (isValid(rw_sram_pb_rd.wget) || isValid(rg_sram_pb_stage)
                           || isValid(rw_oc_pb_rd.wget) || isValid(rg_oc_pb_stage)
                           || (rg_snap_sram_dec != (rg_inited && pw_sram_alloc_called))
                           || (rg_snap_oc_dec   != (rg_inited && pw_oc_alloc_called))
                           || (rg_snap_vp_dec   != (rg_inited && pw_vp_alloc_called)));
        if (rw_sram_pb_rd.wget matches tagged Valid {.raddr, .rmeta}) begin
            rg_sram_pb_stage <= tagged Valid rmeta;
            if (rw_sram_pa_wr.wget matches tagged Valid {.waddr, .wdata} &&& waddr == raddr)
                rg_sram_pb_fwd <= tagged Valid wdata;
            else
                rg_sram_pb_fwd <= tagged Invalid;
        end else begin
            rg_sram_pb_stage <= tagged Invalid;
            rg_sram_pb_fwd   <= tagged Invalid;
        end

        if (rw_oc_pb_rd.wget matches tagged Valid {.raddr, .rmeta}) begin
            rg_oc_pb_stage <= tagged Valid rmeta;
            if (rw_oc_pa_wr.wget matches tagged Valid {.waddr, .wdata} &&& waddr == raddr)
                rg_oc_pb_fwd <= tagged Valid wdata;
            else
                rg_oc_pb_fwd <= tagged Invalid;
        end else begin
            rg_oc_pb_stage <= tagged Invalid;
            rg_oc_pb_fwd   <= tagged Invalid;
        end
        rg_snap_sram_dec <= rg_inited && pw_sram_alloc_called;
        rg_snap_oc_dec   <= rg_inited && pw_oc_alloc_called;
        rg_snap_vp_dec   <= rg_inited && pw_vp_alloc_called;
    endrule

    // ------------------------------------------------------------------------
    // Interface Definitions
    // ------------------------------------------------------------------------
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy, Bit#(NUM_DIRS) cross_dirs);
        rg_ox         <= ox;
        rg_oy         <= oy;
        rg_cross_dirs <= cross_dirs;
    endmethod

    method Action set_active_store_busy(Bool busy);
        rg_active_store_busy <= busy;
    endmethod

    interface LocalBankServerPortIfc portL;
        method LocalBankStatusSnapBits status_snap();
            Bool l_wr_is_rmw = (rg_l_wr_q[0] matches tagged Valid .lw ? (lw.rmw_op.kind != RMW_OVERWRITE) : False);
            return pack(LocalBankStatusSnap {
                bank_ready:         rg_fl_ready_snap,
                free_sram_sets:     eff_free_sram_snap,
                sram_capacity_sets: rg_cap_sram_snap,
                free_oc_sets:       eff_free_oc_snap,
                can_alloc_elastic:  checkCanAllocSnap(ALLOC_ELASTIC_3TIER, False),
                can_alloc_no_oc:    checkCanAllocSnap(ALLOC_NO_OFFCHIP, False),
                can_alloc_pin:      checkCanAllocSnap(ALLOC_PIN_LOCAL, False),
                can_alloc_loc_oc:   checkCanAllocSnap(ALLOC_LOCAL_PLUS_OC, False),
                can_alloc_spec_ooo: checkCanAllocSnap(ALLOC_NO_OFFCHIP, True),
                rmw_busy:           l_wr_is_rmw || (rg_rmw_state[0] != RMW_IDLE) || rmw_local_q.notEmpty || rmw_remote_q.notEmpty
            });
        endmethod

        method Bool can_alloc_handle(VTMAllocPolicy pol, Bool is_speculative_ooo);
            return checkCanAllocSnap(pol, is_speculative_ooo);
        endmethod

        method ActionValue#(Maybe#(Tuple2#(BankHandle, Bool))) alloc_handle(
                VTMAllocPolicy pol, EvictPri pri, Bool is_speculative_ooo)
                if (fl_ready && !rg_evicting);
            pw_local_alloc_called.send();
            Bool allow_sram = case (pol)
                ALLOC_PIN_LOCAL:  can_sram_pin;
                ALLOC_NO_OFFCHIP: (is_speculative_ooo ? can_sram_spec : can_sram_mode);
                default:          can_sram_mode;
            endcase;
            Bool allow_oc = (pol == ALLOC_ELASTIC_3TIER || pol == ALLOC_LOCAL_PLUS_OC) && can_oc_any;

            Maybe#(Tuple2#(BankHandle, Bool)) res = tagged Invalid;
            if (allow_sram) begin
                let m_s <- onchip_fl.alloc();
                if (m_s matches tagged Valid .s) begin
                    pw_sram_alloc_called.send();
                    pw_vp_alloc_called.send();
                    BankHandle h <- allocBankHandle();
                    bank_map.upd(h, VPMapping { kind: LOC_ONCHIP, set: s });
                    rg_handle_valid_bmap <= updBankBit(rg_handle_valid_bmap, h, True);
                    rg_handle_sram_bmap  <= updBankBit(rg_handle_sram_bmap, h, True);
                    rg_handle_is_oc_bmap <= updBankBit(rg_handle_is_oc_bmap, h, False);
                    alloc_gen_rf.upd(h, rg_alloc_epoch);
                    rg_alloc_epoch <= (rg_alloc_epoch + 1 == 0) ? 24'd1 : (rg_alloc_epoch + 1);
                    res = tagged Valid tuple2(h, True);
                end
            end else if (allow_oc) begin
                pw_oc_alloc_called.send();
                PMUSetId ocs <- allocOcSet();
                if (findEvictVictim(pri) matches tagged Valid {.vrank, .vset}) begin
                    BankHandle vh = set_owner_rf.sub(truncate(pack(vset)));
                    rw_ec_remove.wset(truncate(pack(vset)));
                    rg_evicting      <= True;
                    rg_evict_src_set <= vset;
                    rg_evict_dst_set <= ocs;
                    rg_evict_handle  <= vh;
                end else begin
                    pw_vp_alloc_called.send();
                    BankHandle h <- allocBankHandle();
                    bank_map.upd(h, VPMapping { kind: LOC_OFFCHIP, set: ocs });
                    rg_handle_valid_bmap <= updBankBit(rg_handle_valid_bmap, h, True);
                    rg_handle_sram_bmap  <= updBankBit(rg_handle_sram_bmap, h, False);
                    rg_handle_is_oc_bmap <= updBankBit(rg_handle_is_oc_bmap, h, True);
                    alloc_gen_rf.upd(h, rg_alloc_epoch);
                    rg_alloc_epoch <= (rg_alloc_epoch + 1 == 0) ? 24'd1 : (rg_alloc_epoch + 1);
                    res = tagged Valid tuple2(h, False);
                end
            end
            return res;
        endmethod

        method Action free_handle(BankHandle h) if (l_free_q.notFull);
            l_free_q.enq(h);
        endmethod

        method Bool is_handle_sram(BankHandle h);
            return testBankBit(rg_handle_sram_bmap, h);
        endmethod

        method Bool write_ready(BankHandle h, VTMRmwKind kind);
            return rg_inited && !isValid(rg_l_wr_q[1]);
        endmethod

        method Action put_write_or_rmw(LocalBankWriteReqBits req_bits) if (!isValid(rg_l_wr_q[1]));
            rg_l_wr_q[1] <= tagged Valid unpack(req_bits);
        endmethod

        method Action upd_footer_or_seal(LocalBankFooterUpdBits upd_bits) if (!isValid(rg_l_fupd_q[1]));
            rg_l_fupd_q[1] <= tagged Valid unpack(upd_bits);
        endmethod

        method Bool can_put_rd_req(BankHandle h);
            return rg_inited && !isValid(rg_l_rd_q[1]);
        endmethod

        method Action put_rd_req(BankHandle h, FrameOffset idx, RobTag tag) if (!isValid(rg_l_rd_q[1]));
            rg_l_rd_q[1] <= tagged Valid tuple3(h, idx, tag);
        endmethod

        method Bool has_rd_rsp() = l_rd_rsp_q.notEmpty;
        method LocalBankReadRspBits peek_rd_rsp() = l_rd_rsp_q.first;
        method Action ack_rd_rsp() if (l_rd_rsp_q.notEmpty);
            l_rd_rsp_q.deq;
            rg_l_rsp_cnt[0] <= rg_l_rsp_cnt[0] - 1;
        endmethod

        method Bool can_put_footer_req() = l_ftr_req_q.notFull;
        method Action put_footer_req(BankHandle h, Bool is_io_channel) if (l_ftr_req_q.notFull);
            l_ftr_req_q.enq(tuple2(h, is_io_channel));
        endmethod
        method Bool has_footer_rsp() = l_ftr_rsp_q.notEmpty;
        method Tuple3#(BankHandle, Bool, BankPageFooterBits) peek_footer_rsp() = l_ftr_rsp_q.first;
        method Action ack_footer_rsp() if (l_ftr_rsp_q.notEmpty);
            l_ftr_rsp_q.deq;
        endmethod

        method Bool can_put_footer_batch_req() = l_fb_req_q.notFull;
        method Action put_footer_batch_req(IoFooterBatchReqBits req_bits) if (l_fb_req_q.notFull);
            l_fb_req_q.enq(req_bits);
        endmethod
        method Bool has_footer_batch_rsp() = l_fb_rsp_q.notEmpty;
        method IoFooterBatchRspBits peek_footer_batch_rsp() = l_fb_rsp_q.first;
        method Action ack_footer_batch_rsp() if (l_fb_rsp_q.notEmpty);
            l_fb_rsp_q.deq;
        endmethod

        method Bool has_evicted_handle() = evicted_h_q.notEmpty;
        method BankHandle peek_evicted_handle() = evicted_h_q.first;
        method Action ack_evicted_handle();
            if (evicted_h_q.notEmpty)
                evicted_h_q.deq;
        endmethod

        method Action set_prefetch_reserve_cfg(PrefetchReserveCfgBits cfg_bits);
            rg_reserve_cfg <= unpack(cfg_bits);
        endmethod
    endinterface

    interface DonorBankServerPortIfc portN;
        method Bool can_put_space_req() = n_sreq_q.notFull;
        method Action put_space_req(PMUReqSpaceBits req_bits, Bit#(2) in_dir) if (n_sreq_q.notFull);
            n_sreq_q.enq(tuple2(in_dir, req_bits));
        endmethod
        method Bool has_space_rsp() = n_srsp_q.notEmpty;
        method Tuple2#(Bit#(2), PMURspSpaceBits) peek_space_rsp() = n_srsp_q.first;
        method Action ack_space_rsp() if (n_srsp_q.notEmpty);
            n_srsp_q.deq;
        endmethod

        method Bool can_put_dealloc() = n_dealloc_q.notFull;
        method Action put_dealloc(VirtualPointer donor_vp) if (n_dealloc_q.notFull);
            n_dealloc_q.enq(donor_vp);
        endmethod

        method Bool can_put_req_data() = n_req_data_q.notFull;
        method Action put_req_data(PMUReqDataBits req_bits) if (n_req_data_q.notFull);
            n_req_data_q.enq(req_bits);
        endmethod

        method Bool can_put_noc_msg() = n_store_q.notFull && n_close_q.notFull && rmw_remote_q.notFull;
        method Action put_noc_msg(PMUNocBits msg_bits)
                if (n_store_q.notFull && n_close_q.notFull && rmw_remote_q.notFull);
            PMUNocMsg nm = unpack(msg_bits);
            if (!nm.is_load) begin
                if (nm.operation == NocData) begin
                    n_store_q.enq(msg_bits);
                end else if (nm.operation == NocClose) begin
                    n_close_q.enq(msg_bits);
                end else if (nm.operation != NocAccumAck) begin
                    BankHandle h = zeroExtend(pack(nm.body.loc.vp));
                    FrameOffset idx = truncate(pack(nm.body.loc.idx));
                    rmw_remote_q.enq(RmwWorkItem {
                        is_remote: True, origin_x: nm.hdr.origin_x, origin_y: nm.hdr.origin_y,
                        handle: h, offset: idx, in_tile: nm.body.data,
                        rmw_op: decodeNocRmwOp(nm.operation), needs_succ: nm.needs_successor,
                        page_complete: False, terminal_none: False, evict_pri: 7
                    });
                end
            end
        endmethod

        method Bool has_noc_reply() = n_reply_q.notEmpty;
        method PMUNocBits peek_noc_reply() = n_reply_q.first;
        method Action ack_noc_reply() if (n_reply_q.notEmpty);
            n_reply_q.deq;
            rg_n_rep_cnt[0] <= rg_n_rep_cnt[0] - 1;
        endmethod

        method Bool has_accum_ack() = n_accum_ack_q.notEmpty;
        method PMUAccumCompletionBits peek_accum_ack() = n_accum_ack_q.first;
        method Action ack_accum_ack() if (n_accum_ack_q.notEmpty);
            n_accum_ack_q.deq;
        endmethod
    endinterface

    method Bool offchip_read_credit_wanted()  = rg_oc_rd_want;
    method Bool offchip_write_credit_wanted() = rg_oc_wr_want;
    method Action offchip_read_credit_grant(Bool g);
        w_oc_rd_grant <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        w_oc_wr_grant <= g;
    endmethod

    method Action print_bank_stats();
        $display("MEMORY_TRAFFIC {\"x\":%0d,\"y\":%0d,\"counter_bits\":64,\"storage_spill_write_tiles\":%0d,\"storage_reload_read_tiles\":%0d,\"neighbor_hosted_tiles\":%0d,\"local_store_tiles\":%0d,\"evictions\":%0d,\"peak_onchip_sets\":%0d,\"onchip_sets\":%0d,\"local_only\":%0d,\"no_priority\":%0d,\"offchip_reads\":%0d,\"offchip_writes\":%0d,\"offchip_read_grants\":%0d,\"offchip_write_grants\":%0d,\"simulator_tile_bits\":%0d}",
            px, py, cnt_oc_store_tiles + cnt_evicted_tiles, cnt_oc_reload_tiles,
            cnt_neighbor_hosted, cnt_local_store_tiles, cnt_evictions,
            rg_peak_sets_used, cap_sram, pack(rg_local_only), pack(rg_no_priority),
            cnt_oc_reload_tiles, cnt_oc_store_tiles + cnt_evicted_tiles,
            cnt_oc_rd_grants, cnt_oc_wr_grants, valueOf(SizeOf#(Tile)));
    endmethod

endmodule

endpackage
