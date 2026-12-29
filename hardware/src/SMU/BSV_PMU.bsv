package BSV_PMU;

// ============================================================================
// BSV_PMU -- Modular 8-Submodule PMU Integrator & Legacy Compatibility Export
//
// Instantiates and connects the 8 synthesized sub-modules of the modular PMU:
//   1. mkPhysicalTileBankServer (Reset Domain B: persistent across reconfigure)
//   2. mkPMUSpillMeshRouter     (Reset Domain B: persistent across reconfigure)
//   3. mkVirtualSpillClient     (portIO persistent; portMode reset on reconfigure)
//   4. mkOoOPrefetchAG          (Reset Domain B: persistent 16-ctx OoO prefetch)
//   5. mkVPDescriptorCore       (O(1) 512-entry Active Link-TLB + footer refill)
//   6. mkWriteAG                (Ingest pattern, accum, parallel, shuffle, 2D-RT)
//   7. mkReadAG                 (Drain, repeat, 64-deep LA, par, shuffle, 2D-RT)
//   8. mkDiagonalTranspose32Stage (Stage-3 1D/2D streaming diagonal transpose)
// Wrapped at the top synthesis boundary by mkSynthBSV_PMU (Module 9 of 9).
//
// Pure ASCII comments and apostrophe-free literals for bsc -cpp cleanliness.
// ============================================================================

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Connectable::*;
import CommitIfc::*;
import RegFile::*;
import ConfigReg::*;
import Parameters::*;
`ifdef RTL_FREEZE
import GetPut::*;
import FreezeAXI::*;
`endif
import Types::*;
import PMUTypes::*;
import PMUTokenDescriptor::*;
import Configs::*;
import MemoryBackendIfc::*;
import PMUModularIfcs::*;
import PMUPatternCore::*;
import PhysicalTileBankServer::*;
import PMUSpillMeshRouter::*;
import VirtualSpillClient::*;
import PMUOoOPrefetchAG::*;
import VPDescriptorCore::*;
import PMUWriteAG::*;
import PMUReadAG::*;
import DiagonalTranspose32Stage::*;

export MemoryBackendIfc::*;
export BSV_PMU_IFC, mkBSV_PMU, mkCRegSizedFIFOF, mkNeighborReplyBuffer;
export HostedPageProgress(..), AccumPending(..), AccumOwnerState(..), PMUStoreControl(..), PMULoadBuffer(..);
export FIFO_CAP, OC_TOTAL_ENTRIES, OC_ADDR_W, ON_TOTAL_ENTRIES, ON_ADDR_W;
export AccumReclaimCycles, AccumReclaimWait, AccumRequesters, AccumWindow, AccumOwnerCapacity, LB_CNT_W;
export firstShuffleBucket, frpsMaxIdx, ocAddr, onAddr, linkUpdatePrevVP, reqDataNotLocal, satSubTileSt, drainTileSt;

`ifdef RTL_FREEZE
interface BSV_PMU_IFC;
    interface Vector#(4, FreezeAXIMaster) memory_masters;
    method Bool memory_pending();
    method Bool memory_error();
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;
    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits)) out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits)) in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  in_req_data;
    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;
    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority, Maybe#(StopToken) new_accum_rank, UInt#(16) internal_repeat, StopToken repeat_rank_in, Bool repeat_promotes_in, Maybe#(ParallelConfig) parallel_cfg, Bool accum_reduces_t_st_level, Bool token_promotes_t_st_level, Bool passthrough_in);
    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length);
    method Action set_default();
    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset);
    method UInt#(32) capacity_chunks_retired();
    method Bool capacity_final_read();
    method UInt#(2) capacity_parallel_tiles_read();
    method Bool capacity_pool_active();
    method Bool capacity_matrix_retired();
    method Bool capacity_parallel();
    method Bool config_busy();
    method Bool is_active();
    method Action print_stats();
    method Bool has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
endinterface
`else
typedef MemoryBackendIfc BSV_PMU_IFC;
`endif

// ============================================================================
// Legacy Re-Exported Types, Constants & Pure Helpers (0 testbench edits)
// ============================================================================

typedef struct {
    Maybe#(PMUFrameId) last_committed;
    Bool complete;
} HostedPageProgress deriving (Bits, Eq, FShow);

typedef 2 FIFO_CAP;
typedef TMul#(OFFCHIP_SETS, OFFCHIP_FRPS) OC_TOTAL_ENTRIES;
typedef TLog#(OC_TOTAL_ENTRIES)           OC_ADDR_W;
typedef TMul#(SETS, FRAMES_PER_SET)       ON_TOTAL_ENTRIES;
typedef TLog#(ON_TOTAL_ENTRIES)           ON_ADDR_W;
typedef TAdd#(TMul#(FRAMES_PER_SET, 2), 8) AccumReclaimCycles;
typedef UInt#(TLog#(TAdd#(AccumReclaimCycles, 1))) AccumReclaimWait;
typedef TMul#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT) AccumRequesters;
typedef 4 AccumWindow;
typedef TMul#(AccumRequesters, AccumWindow) AccumOwnerCapacity;

typedef struct {
    VPStorageLoc loc;
    Bool finish;
    Bool needs_successor;
    StopToken st;
    EndToken et;
} AccumPending deriving (Bits, Eq, FShow);

typedef enum {
    ACCUM_OWNER_IDLE, ACCUM_OWNER_LATENCY, ACCUM_OWNER_READ,
    ACCUM_OWNER_RESPONSE, ACCUM_OWNER_WRITE, ACCUM_OWNER_DONE
} AccumOwnerState deriving (Bits, Eq, FShow);

typedef struct {
    Bool is_accum_fill;
    Bool singleton_accum_term;
    StopToken store_st;
    StopEval stop;
    Bool emit_now;
} PMUStoreControl deriving (Bits, Eq, FShow);

(* noinline *)
function UInt#(7) firstShuffleBucket(Bit#(128) mask);
    return fromMaybe(0, pcFirstBit128(mask));
endfunction

function PMUFrameId frpsMaxIdx(LocKind k);
    return (k == LOC_OFFCHIP) ? fromInteger(valueOf(OFFCHIP_FRPS) - 1)
                              : fromInteger(valueOf(FRAMES_PER_SET) - 1);
endfunction

function Bit#(OC_ADDR_W) ocAddr(PMUSetId s, PMUFrameId idx);
    UInt#(32) wide = extend(s) * fromInteger(valueOf(OFFCHIP_FRPS)) + extend(idx);
    return truncate(pack(wide));
endfunction

function Bit#(ON_ADDR_W) onAddr(PMUSetId s, PMUFrameId idx);
    UInt#(32) wide = extend(s) * fromInteger(valueOf(FRAMES_PER_SET)) + extend(idx);
    return truncate(pack(wide));
endfunction

function VirtualPointer linkUpdatePrevVP(LinkUpdBits raw);
    LinkUpdLocal u = unpack(raw);
    return u.prev_vp;
endfunction

function Bool reqDataNotLocal(PMUReqDataBits raw, PMUCoord mx, PMUCoord my);
    PMUReqDataMsg m = unpack(raw);
    return m.hdr.target_x != mx || m.hdr.target_y != my;
endfunction

function TileSt satSubTileSt(TileSt a, TileSt b);
    return (a > b) ? (a - b) : 0;
endfunction

function TileSt drainTileSt(Bool promotes, Bool dealloc, StopToken rank, StopToken token_st, TileSt t_st_in);
    return pcDrainTileSt(promotes, dealloc, rank, token_st, t_st_in);
endfunction

typedef TAdd#(TLog#(FRAMES_PER_SET), 1) LB_CNT_W;

interface PMULoadBuffer#(type t);
    interface FIFOF#(t) fifo;
    method Bool hasReadSpace;
endinterface

module mkCRegSizedFIFOF(PMULoadBuffer#(t)) provisos (Bits#(t, tsz));
    Integer n = valueOf(FRAMES_PER_SET);
    RegFile#(Bit#(TLog#(FRAMES_PER_SET)), t) storage <- mkRegFileFull;
    Reg#(Bit#(TLog#(FRAMES_PER_SET))) rHead <- mkReg(0);
    Reg#(Bit#(TLog#(FRAMES_PER_SET))) rTail <- mkReg(0);
    Reg#(UInt#(LB_CNT_W)) cnt <- mkReg(0);
    PulseWire pwEnq <- mkPulseWire;
    PulseWire pwDeq <- mkPulseWire;

    rule updateCnt if (pwEnq || pwDeq);
        UInt#(LB_CNT_W) next = cnt;
        if (pwEnq) next = next + 1;
        if (pwDeq) next = next - 1;
        cnt <= next;
    endrule

    method Bool hasReadSpace = (cnt < fromInteger(n - 1));

    interface FIFOF fifo;
        method Bool notFull  = (cnt < fromInteger(n));
        method Bool notEmpty = (cnt > 0);
        method t first if (cnt > 0) = storage.sub(rHead);
        method Action enq(t x) if (cnt < fromInteger(n));
            storage.upd(rTail, x);
            rTail <= rTail + 1;
            pwEnq.send();
        endmethod
        method Action deq if (cnt > 0);
            rHead <= rHead + 1;
            pwDeq.send();
        endmethod
        method Action clear;
            rHead <= 0; rTail <= 0; cnt <= 0;
        endmethod
    endinterface
endmodule

module mkNeighborReplyBuffer(PMULoadBuffer#(t)) provisos (Bits#(t, tsz));
    FIFOF#(t) queue <- mkSizedBypassFIFOF(2);
    Reg#(UInt#(2)) occupied <- mkReg(0);
    PulseWire enqueued <- mkPulseWire;
    PulseWire dequeued <- mkPulseWire;
    rule account (enqueued || dequeued);
        occupied <= occupied + (enqueued ? 1 : 0) - (dequeued ? 1 : 0);
    endrule
    method Bool hasReadSpace = (occupied == 0);
    interface FIFOF fifo;
        method Bool notFull  = queue.notFull;
        method Bool notEmpty = queue.notEmpty;
        method t first       = queue.first;
        method Action enq(t value);
            queue.enq(value);
            enqueued.send();
        endmethod
        method Action deq;
            queue.deq;
            dequeued.send();
        endmethod
        method Action clear;
            queue.clear;
            occupied <= 0;
        endmethod
    endinterface
endmodule

// ============================================================================
// Internal Helper Structs for Top-Level Mode Glue
// ============================================================================

typedef struct {
    Bool      enabled;
    UInt#(16) slots;
    UInt#(16) repeats;
    UInt#(16) length;
} PendSmallCfg deriving (Bits, Eq, FShow);

typedef struct {
    Maybe#(StopToken)      new_rank;
    Maybe#(UInt#(8))       new_evict_priority;
    Maybe#(StopToken)      new_accum_rank;
    UInt#(16)              internal_repeat;
    StopToken              repeat_rank_in;
    Bool                   repeat_promotes_in;
    Maybe#(ParallelConfig) parallel_cfg;
    Bool                   accum_reduces_t_st;
    Bool                   token_promotes_t_st;
    Bool                   passthrough_in;
} PendBaseCfg deriving (Bits, Eq, FShow);

typedef struct {
    ModeRetireEntry entry;
    PageSlotId      slot;
    Bool            check_slot_last;
    Bool            is_par_last;
    Bool            rt2d_batch_done;
} TopRetireItem deriving (Bits, Eq, FShow);

// ============================================================================
// mkBSV_PMU -- 8-Submodule Modular PMU Core
// ============================================================================

module mkBSV_PMU#(
        PMUCoord px_local,
        PMUCoord py_local,
        Vector#(NUM_DIRS, Bool) neighbors_local,
        Bit#(4) stage_position)(BSV_PMU_IFC);

    let _unused_stage = stage_position;
    Bit#(NUM_DIRS) nbr_bits = pack(neighbors_local);

    // ------------------------------------------------------------------------
    // 1. Instantiate all 8 (* synthesize *) sub-modules
    // ------------------------------------------------------------------------
    PhysicalTileBankServerIfc  bank_srv <- mkPhysicalTileBankServer(px_local, py_local);
    PMUSpillMeshRouterIfc      mesh_rtr <- mkPMUSpillMeshRouter(px_local, py_local, nbr_bits);
    VirtualSpillClientIfc      vsc      <- mkVirtualSpillClient(px_local, py_local, nbr_bits);
    OoOPrefetchAGIfc           ooo_ag   <- mkOoOPrefetchAG;
    VPDescriptorCoreIfc        vpd      <- mkVPDescriptorCore;
    WriteAGIfc                 wag      <- mkWriteAG;
    ReadAGIfc                  rag      <- mkReadAG;
    DiagonalTranspose32StageIfc rt32    <- mkDiagonalTranspose32Stage;

    // Standardized Connectable links
    mkConnection(vsc.to_local_bank, bank_srv);
    mkConnection(vsc.to_mesh_router, mesh_rtr.clientPort);
    mkConnection(mesh_rtr.donorPort, bank_srv.portN);
    mkConnection(ooo_ag.to_vsc_io, vsc.portIO);

    GlobalPortID gid0 = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    Reg#(Bool)                          rg_ooo_origin_inited <- mkConfigReg(False);
    Reg#(PMUCoord)                      rg_top_ox            <- mkConfigReg(0);
    Reg#(PMUCoord)                      rg_top_oy            <- mkConfigReg(0);
    RWire#(Tuple2#(PMUCoord, PMUCoord)) w_set_ooo_origin     <- mkRWire;

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_ooo_origin (isValid(w_set_ooo_origin.wget) || !rg_ooo_origin_inited);
        if (w_set_ooo_origin.wget matches tagged Valid {.ox, .oy}) begin
            rg_top_ox            <= ox;
            rg_top_oy            <= oy;
            rg_ooo_origin_inited <= True;
            ooo_ag.set_spill_origin(px_local + ox, py_local + oy);
        end else if (!rg_ooo_origin_inited) begin
            rg_ooo_origin_inited <= True;
            ooo_ag.set_spill_origin(px_local + rg_top_ox, py_local + rg_top_oy);
        end
    endrule

    // ------------------------------------------------------------------------
    // 2. Configuration State & SmallPool Private Page Cushion
    // ------------------------------------------------------------------------
    Reg#(PMUModeConfig)                 rg_mode_cfg         <- mkConfigReg(unpack(0));
    Reg#(Bool)                          rg_ever_configured  <- mkConfigReg(False);
    Reg#(Bool)                          rg_par_active       <- mkConfigReg(False);
    Reg#(Bool)                          rg_rt_active        <- mkConfigReg(False);
    Reg#(Bool)                          rg_rt_use_mem_stage <- mkConfigReg(False);
    Reg#(Bool)                          rg_small_collapses  <- mkConfigReg(False);

    Reg#(PendSmallCfg)                  rg_latched_small    <- mkConfigReg(PendSmallCfg {
        enabled: False, slots: 0, repeats: 1, length: 2
    });
    Reg#(Maybe#(RetileTransposeConfig)) rg_latched_rt       <- mkConfigReg(tagged Invalid);

    FIFOF#(PageHandle)                  small_pool_q        <- mkUGSizedFIFOF(128);
    Reg#(UInt#(11))                     rg_bank_init_wait   <- mkConfigReg(0);
    Reg#(Bool)                          rg_small_checking   <- mkConfigReg(False);
    Reg#(UInt#(8))                      rg_small_alloc_rem    <- mkConfigReg(0);
    Reg#(UInt#(8))                      rg_small_leased_cnt   <- mkConfigReg(0);
    Reg#(UInt#(8))                      rg_small_release_tgt  <- mkConfigReg(0);
    Reg#(UInt#(5))                      rg_small_settle_cnt   <- mkConfigReg(0);
    Reg#(Bool)                          rg_small_releasing    <- mkConfigReg(False);
    Reg#(Bool)                          rg_small_ready        <- mkConfigReg(False);
    Reg#(UInt#(16))                     rg_small_live_cnt   <- mkConfigReg(0);
    PulseWire                           pw_small_chunk_alloc <- mkPulseWire;

    RWire#(PendSmallCfg)                        w_cfg_small  <- mkRWire;
    RWire#(Maybe#(RetileTransposeConfig))       w_cfg_rt     <- mkRWire;
    RWire#(PendBaseCfg)                         w_cfg_reconf <- mkRWire;
    RWire#(Tuple3#(StopToken, UInt#(8), ShuffleOffset)) w_cfg_shuf <- mkRWire;

    // ------------------------------------------------------------------------
    // 3. Mode Datapath State: Open Page, Shuffle Tails, 2D-RT Page Ring & ROB
    // ------------------------------------------------------------------------
    Reg#(Maybe#(Tuple3#(TaggedPage, FrameOffset, Bool))) rg_open_page <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(Tuple2#(TaggedPage, FrameOffset)))       rg_prev_tail <- mkConfigReg(tagged Invalid);
    Reg#(QSlotTicket)                                    rg_chunk_head_qslot <- mkConfigReg(0);
    Reg#(QSlotTicket)                                    rg_accum_head_qslot <- mkConfigReg(0);

    RegFile#(Bit#(8), Tuple2#(PageSlotId, QSlotTicket))  row_head_rf         <- mkRegFileFull;
    // Collision-free sequential page-link table for active accumulation group (8,192 pages = 65,536 tiles)
    RegFile#(Bit#(13), PageHandle)              accum_seq_pg_rf     <- mkRegFileFull;
    Reg#(Bit#(13))                              rg_accum_wr_pg_idx  <- mkConfigReg(0);
    Reg#(Bit#(13))                              rg_accum_rd_pg_idx  <- mkConfigReg(0);
    RWire#(Tuple2#(Bit#(13), Bit#(13)))         w_accum_pg_idx_set  <- mkRWire;
    RegFile#(Bit#(7), Tuple2#(TaggedPage, FrameOffset)) shuf_prev_tail_rf <- mkRegFileFull;
    Reg#(Bit#(128))                             rg_shuf_has_tail <- mkConfigReg(0);
    Reg#(Bit#(128))                             rg_top_shuf_mask <- mkConfigReg(0);
    Reg#(Bool)                                  rg_top_shuf_draining <- mkConfigReg(False);

    // 2D RetileTranspose virtual-to-leased PageHandle ring (2048 virtual pages)
    RegFile#(Bit#(11), PageHandle)              rt2d_page_ring   <- mkRegFileFull;
    Reg#(UInt#(12))                             rg_rt2d_alloc_pg <- mkConfigReg(0);
    Reg#(UInt#(12))                             rg_rt2d_free_pg  <- mkConfigReg(0);
    Reg#(UInt#(14))                             rg_rt2d_wr_vaddr <- mkConfigReg(0);
    Reg#(UInt#(14))                             rg_rt2d_rd_vaddr <- mkConfigReg(0);
    RegFile#(Bit#(4), UInt#(16))                rt2d_batch_ent_rf  <- mkRegFileFull;
    Reg#(Bit#(4))                               rg_rt2d_batch_head <- mkConfigReg(0);
    Reg#(Bit#(4))                               rg_rt2d_batch_tail <- mkConfigReg(0);
    Reg#(UInt#(5))                              rg_rt2d_batch_cnt  <- mkConfigReg(0);
    RWire#(UInt#(16))                           w_rt2d_batch_enq   <- mkRWire;
    PulseWire                                   pw_rt2d_batch_deq  <- mkPulseWire;

    // 1D RetileTranspose spill & EOS state
    Reg#(Bool)                                  rg_rt1d_spilled   <- mkConfigReg(False);
    Reg#(Bool)                                  rg_rt_eos_pending <- mkConfigReg(False);
    Reg#(GlobalPortID)                          rg_last_data_gid  <- mkConfigReg(unpack(0));

    // Queue-pool probe & 8-walker parallel chained footer prefetcher (zero-bubble predictor + canonical single writer)
    Reg#(PageSlotId)                            rg_vpd_probe_slot  <- mkConfigReg(unpack(0));
    Reg#(QSlotTicket)                           rg_vpd_probe_qslot <- mkConfigReg(0);
    Reg#(Bool)                                  rg_vpd_probe_valid <- mkConfigReg(False);
    RegFile#(Bit#(6), Tuple2#(PageHandle, QSlotTicket)) probe_la_rf <- mkRegFileFull;
    Reg#(Bit#(7))                               rg_probe_la_rptr   <- mkConfigReg(0);
    Reg#(Bit#(7))                               rg_probe_la_wptr   <- mkConfigReg(0);
    Reg#(UInt#(7))                              rg_probe_la_cnt    <- mkConfigReg(0);
    Reg#(Bool)                                  rg_probe_seq_act   <- mkConfigReg(False);
    Reg#(PageHandle)                            rg_probe_rep_pg    <- mkConfigReg(unpack(0));
    Reg#(QSlotTicket)                           rg_probe_rep_qslot <- mkConfigReg(0);
    Reg#(UInt#(16))                             rg_probe_rep_cnt   <- mkConfigReg(0);
    RWire#(Tuple2#(PageSlotId, QSlotTicket))    w_probe_align      <- mkRWire;
    RWire#(Tuple3#(Bool, PageSlotId, QSlotTicket)) w_probe_adv     <- mkRWire;
    RWire#(Tuple2#(PageHandle, QSlotTicket))    w_probe_tok_in     <- mkRWire;
    RWire#(Tuple2#(PageHandle, QSlotTicket))    w_probe_pt_head    <- mkRWire;

    Vector#(8, Reg#(Bool))                      rg_fw_active       <- replicateM(mkConfigReg(False));
    Vector#(8, Reg#(Bool))                      rg_fw_inflight     <- replicateM(mkConfigReg(False));
    Vector#(8, Reg#(PageHandle))                rg_fw_page         <- replicateM(mkConfigReg(unpack(0)));
    Vector#(8, Reg#(QSlotTicket))               rg_fw_qslot        <- replicateM(mkConfigReg(0));
    Vector#(8, Reg#(UInt#(5)))                  rg_fw_steps        <- replicateM(mkConfigReg(0));
    Vector#(8, Reg#(Bit#(7)))                   rg_fw_cptr         <- replicateM(mkConfigReg(0));
    Reg#(Bit#(7))                               rg_fw_la_ptr       <- mkConfigReg(0);
    Reg#(UInt#(3))                              rg_fw_rr           <- mkConfigReg(1);
    Reg#(Maybe#(PageHandle))                    rg_fw_just_rsp     <- mkConfigReg(tagged Invalid);
    RWire#(PageFooterRsp)                       w_fw_rsp           <- mkRWire;
    RWire#(Tuple2#(PageHandle, QSlotTicket))    w_fw_urgent_miss   <- mkRWire;
    RWire#(Tuple2#(PageHandle, QSlotTicket))    w_fw_cursor_step   <- mkRWire;
    RWire#(Tuple2#(PageHandle, QSlotTicket))    w_fw_cursor_hint   <- mkRWire;
    RWire#(PageHandle)                          w_fw_retired_pg    <- mkRWire;

    PulseWire                                   pw_set_rt_eos      <- mkPulseWire;
    PulseWire                                   pw_clr_rt_eos      <- mkPulseWire;

    // 32-Slot CH_MODE Reorder Buffer & payload-free retire_q
    RegFile#(ChRobSlot, ModeRobMeta)            rob_meta_rf      <- mkRegFileFull;
    Reg#(ChRobSlot)                             rg_rob_head      <- mkConfigReg(0);
    Reg#(ChRobSlot)                             rg_rob_tail      <- mkConfigReg(0);
    Reg#(UInt#(6))                              rg_rob_cnt       <- mkConfigReg(0);
    Reg#(Bit#(32))                              rg_rob_zero_mask <- mkConfigReg(0);
    RWire#(Tuple2#(ModeRobMeta, Bool))          w_rob_enq        <- mkRWire;
    PulseWire                                   pw_rob_deq       <- mkPulseWire;
    PulseWire                                   pw_rob_clear     <- mkPulseWire;

    RegFile#(Bit#(2), TopRetireItem)            retire_rf          <- mkRegFileFull;
    Reg#(Bit#(2))                               rg_retire_head     <- mkConfigReg(0);
    Reg#(Bit#(2))                               rg_retire_tail     <- mkConfigReg(0);
    Reg#(UInt#(3))                              rg_retire_cnt      <- mkConfigReg(0);
    RWire#(TopRetireItem)                       w_retire_enq       <- mkRWire;
    PulseWire                                   pw_retire_deq      <- mkPulseWire;

    // End-of-stream & Token Output Queues
    Reg#(Maybe#(PageSlotId))                    rg_last_stored_slot   <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                                  rg_last_store_retired <- mkConfigReg(False);
    Reg#(Bool)                                  rg_data_et_pending    <- mkConfigReg(False);
    Reg#(Bool)                                  rg_token_et_pending   <- mkConfigReg(False);
    Reg#(Bool)                                  rg_tok_stream_closed  <- mkConfigReg(False);
    PulseWire                                   pw_set_data_et        <- mkPulseWireOR;
    PulseWire                                   pw_clr_data_et        <- mkPulseWire;
    PulseWire                                   pw_set_token_et       <- mkPulseWire;
    PulseWire                                   pw_clr_token_et       <- mkPulseWire;
    PulseWire                                   pw_clr_et_all         <- mkPulseWire;
    PulseWire                                   pw_last_retired_now   <- mkPulseWire;
    PulseWire                                   pw_new_store_now      <- mkPulseWire;
    PulseWire                                   pw_close_end_now      <- mkPulseWire;
    PulseWire                                   pw_set_tok_closed     <- mkPulseWire;

    FIFOF#(PMUTokenDescriptor)                  norm_store_tok_q      <- mkUGSizedFIFOF(4);
    FIFOF#(PMUTokenDescriptor)                  par_store_tok_q       <- mkUGSizedFIFOF(16);
    Reg#(Bool)                                  rg_par_mg_inflight    <- mkConfigReg(False);
    Reg#(Bool)                                  rg_par_mg_saw_busy    <- mkConfigReg(False);
    Reg#(Bool)                                  rg_self_tok_in_loop   <- mkConfigReg(False);
    PulseWire                                   pw_par_gate_reset     <- mkPulseWire;
    PulseWire                                   pw_self_tok_acked     <- mkPulseWire;
    PulseWire                                   pw_self_tok_rcvd      <- mkPulseWire;
    PulseWire                                   pw_par_mg_launched    <- mkPulseWire;
    Reg#(StopToken)                             rg_latched_par_hst    <- mkConfigReg(0);
    Reg#(Bool)                                  rg_has_latched_hst    <- mkConfigReg(False);

    // Port Wires & GH #75 Capacity Pulses
    RWire#(ChannelMessageBits)                  w_dedicated_fifo_in   <- mkRWire;
    RWire#(ChannelMessageBits)                  w_legacy_fifo_in      <- mkRWire;
    RWire#(ChannelMessageBits)                  w_ext_mode_data_in    <- mkRWire;
    RWire#(ChannelMessageBits)                  w_token_in_offer      <- mkRWire;

    Wire#(Bool)                                 w_ded_fifo_accepted   <- mkDWire(False);
    Wire#(Bool)                                 w_leg_fifo_accepted   <- mkDWire(False);
    Wire#(Bool)                                 w_mode_data_accepted  <- mkDWire(False);
    Wire#(Bool)                                 w_token_in_accepted   <- mkDWire(False);

    Wire#(Bool)                                 w_replay_allowed      <- mkDWire(False);
    Wire#(Maybe#(Tuple2#(Bool, StopToken)))     w_replay_committed    <- mkDWire(tagged Invalid);

    Wire#(Maybe#(ChannelMessageBits))           w_presented_data_out  <- mkDWire(tagged Invalid);
    Wire#(Bit#(3))                              w_data_out_kind       <- mkDWire(0);
    // kind: 0=none, 1=rob_tile, 2=data_et, 3=rt32_out, 4=io_fallback
    PulseWire                                   pw_data_out_ack       <- mkPulseWire;
    PulseWire                                   pw_auto_retire_pt_res <- mkPulseWire;

    Wire#(Maybe#(ChannelMessageBits))           w_presented_fifo_out  <- mkDWire(tagged Invalid);
    PulseWire                                   pw_fifo_out_ack       <- mkPulseWire;

    Wire#(Maybe#(ChannelMessageBits))           w_presented_tok_out   <- mkDWire(tagged Invalid);
    Wire#(Bit#(3))                              w_tok_out_kind        <- mkDWire(0);
    // kind: 0=none, 1=rag_self, 2=norm_store, 3=par_store, 4=token_et
    PulseWire                                   pw_tok_out_ack        <- mkPulseWire;

    PulseWire                                   pw_cap_final_read     <- mkPulseWire;
    PulseWire                                   pw_cap_pool_final_rd  <- mkPulseWireOR;
    PulseWire                                   pw_cap_par_issue      <- mkPulseWire;
    PulseWire                                   pw_cap_mat_retired    <- mkPulseWire;
    Wire#(UInt#(2))                             w_rem_chunk_refunds   <- mkDWire(0);
    Wire#(UInt#(2))                             w_rem_par_refunds     <- mkDWire(0);
    Wire#(Bool)                                 w_oc_rd_grant         <- mkDWire(False);
    Wire#(Bool)                                 w_oc_wr_grant         <- mkDWire(False);

    // Mode configuration busy / drained predicates
    Bool bank_init_done = (rg_bank_init_wait >= 160);
    Bool cfg_setup_busy = rg_small_releasing || rg_small_checking || (!rg_small_ready && rg_small_alloc_rem != 0);
    Bool mode_drained   = (rg_rob_cnt == 0) && (rg_retire_cnt == 0)
                          && vsc.portMode.mode_exec_empty() && rt32.stage_empty()
                          && !rg_small_releasing && !rg_small_checking && (rg_small_alloc_rem == 0);
    Bool any_cfg_wire   = isValid(w_cfg_small.wget) || isValid(w_cfg_rt.wget)
                          || isValid(w_cfg_reconf.wget) || isValid(w_cfg_shuf.wget);

    // ------------------------------------------------------------------------
    // 4. Continuous Status, Credit & ROB/ET Canonical Bookkeeping Rules
    // ------------------------------------------------------------------------
    (* fire_when_enabled, no_implicit_conditions *)
    rule drive_continuous_ctrl;
        if (!bank_init_done)
            rg_bank_init_wait <= rg_bank_init_wait + 1;
        Bool has_replay_mode_in = ooo_ag.fifo_replay_active() && ooo_ag.ch_io_has_beat();
        Bool mode_store_busy = rg_mode_cfg.active && !rg_small_ready
            && (cfg_setup_busy || isValid(w_ext_mode_data_in.wget) || has_replay_mode_in || isValid(rg_open_page));
        ooo_ag.set_regular_mode_pressure(mode_store_busy);
        ooo_ag.set_prefetch_reserve_cfg(pack(defaultPrefetchReserveCfg()));
        bank_srv.offchip_read_credit_grant(w_oc_rd_grant);
        bank_srv.offchip_write_credit_grant(w_oc_wr_grant);
    endrule

    rule drain_vsc_remote_refunds (vsc.portMode.peek_remote_oc_chunk_refunds() != 0
                                   || vsc.portMode.peek_remote_oc_par_tile_refunds() != 0);
        UInt#(2) cr = vsc.portMode.peek_remote_oc_chunk_refunds();
        UInt#(2) pr = vsc.portMode.peek_remote_oc_par_tile_refunds();
        if (cr != 0) begin
            w_rem_chunk_refunds <= cr;
            vsc.portMode.clear_remote_oc_chunk_refunds();
        end
        if (pr != 0) begin
            w_rem_par_refunds <= pr;
            vsc.portMode.clear_remote_oc_par_tile_refunds();
        end
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_rob_ptrs (pw_rob_clear || isValid(w_rob_enq.wget) || pw_rob_deq
                         || isValid(w_retire_enq.wget) || pw_retire_deq
                         || isValid(w_rt2d_batch_enq.wget) || pw_rt2d_batch_deq
                         || pw_small_chunk_alloc || pw_cap_pool_final_rd
                         || isValid(w_accum_pg_idx_set.wget));
        if (pw_rob_clear) begin
            rg_small_live_cnt  <= 0;
            rg_accum_wr_pg_idx <= 0;
            rg_accum_rd_pg_idx <= 0;
            rg_rob_head        <= 0;
            rg_rob_tail        <= 0;
            rg_rob_cnt         <= 0;
            rg_rob_zero_mask   <= 0;
            rg_retire_head     <= 0;
            rg_retire_tail     <= 0;
            rg_retire_cnt      <= 0;
            rg_rt2d_batch_head <= 0;
            rg_rt2d_batch_tail <= 0;
            rg_rt2d_batch_cnt  <= 0;
        end else begin
            Bit#(32) zmask = rg_rob_zero_mask;
            Bool do_enq = False;
            if (w_rob_enq.wget matches tagged Valid {.meta, .is_zero}) begin
                do_enq = True;
                rob_meta_rf.upd(rg_rob_tail, meta);
                Bit#(32) one32 = 1;
                Bit#(32) tbit  = one32 << rg_rob_tail;
                zmask = is_zero ? (zmask | tbit) : (zmask & ~tbit);
                rg_rob_tail <= rg_rob_tail + 1;
            end
            if (pw_rob_deq) begin
                rg_rob_head <= rg_rob_head + 1;
            end

            Bool do_ret_enq = False;
            if (w_retire_enq.wget matches tagged Valid .ritem) begin
                do_ret_enq = True;
                retire_rf.upd(rg_retire_tail, ritem);
                rg_retire_tail <= rg_retire_tail + 1;
            end
            if (pw_retire_deq) begin
                rg_retire_head <= rg_retire_head + 1;
            end

            Bool do_rtb_enq = False;
            if (w_rt2d_batch_enq.wget matches tagged Valid .bent) begin
                do_rtb_enq = True;
                rt2d_batch_ent_rf.upd(rg_rt2d_batch_tail, bent);
                rg_rt2d_batch_tail <= rg_rt2d_batch_tail + 1;
            end
            if (pw_rt2d_batch_deq) begin
                rg_rt2d_batch_head <= rg_rt2d_batch_head + 1;
            end

            rg_rob_zero_mask  <= zmask;
            rg_rob_cnt        <= rg_rob_cnt + (do_enq ? 1 : 0) - (pw_rob_deq ? 1 : 0);
            rg_retire_cnt     <= rg_retire_cnt + (do_ret_enq ? 1 : 0) - (pw_retire_deq ? 1 : 0);
            rg_rt2d_batch_cnt <= rg_rt2d_batch_cnt + (do_rtb_enq ? 1 : 0) - (pw_rt2d_batch_deq ? 1 : 0);
            rg_small_live_cnt <= rg_small_live_cnt + (pw_small_chunk_alloc ? 1 : 0) - (pw_cap_pool_final_rd ? 1 : 0);
            if (w_accum_pg_idx_set.wget matches tagged Valid {.nwidx, .nridx}) begin
                rg_accum_wr_pg_idx <= nwidx;
                rg_accum_rd_pg_idx <= nridx;
            end
        end
    endrule

    Bool is_ord_seq_probe = !rg_par_active && !rg_mode_cfg.shuffle_enabled
                            && !rg_mode_cfg.passthrough && !rg_rt_active;

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_vpd_probe (pw_rob_clear
                          || isValid(w_probe_align.wget)
                          || isValid(w_probe_adv.wget)
                          || isValid(w_probe_tok_in.wget)
                          || isValid(w_probe_pt_head.wget)
                          || (is_ord_seq_probe && !rg_probe_seq_act && rg_probe_la_cnt != 0));
        if (pw_rob_clear) begin
            rg_vpd_probe_qslot <= 0;
            rg_vpd_probe_valid <= False;
            rg_probe_la_rptr   <= 0;
            rg_probe_la_wptr   <= 0;
            rg_probe_la_cnt    <= 0;
            rg_probe_seq_act   <= False;
            rg_probe_rep_qslot <= 0;
            rg_probe_rep_cnt   <= 0;
        end else begin
            PageSlotId  next_slot  = rg_vpd_probe_slot;
            QSlotTicket next_qslot = rg_vpd_probe_qslot;
            Bool        next_valid = rg_vpd_probe_valid;
            Bool        next_act   = rg_probe_seq_act;
            PageHandle  next_reppg = rg_probe_rep_pg;
            QSlotTicket next_repqs = rg_probe_rep_qslot;
            UInt#(16)   next_repc  = rg_probe_rep_cnt;
            Bool        la_deq     = False;
            Bool        la_enq     = False;

            if (w_probe_align.wget matches tagged Valid {.aslot, .aqs}) begin
                next_slot  = aslot;
                next_qslot = aqs;
                next_valid = True;
            end else if (w_probe_adv.wget matches tagged Valid {.has_nxt, .nslot, .nqs}) begin
                if (has_nxt) begin
                    next_slot  = nslot;
                    next_qslot = nqs;
                    next_valid = True;
                end else if (is_ord_seq_probe) begin
                    UInt#(16) eff_rmax = rg_mode_cfg.small_enabled
                        ? rg_mode_cfg.small_repeats
                        : rg_mode_cfg.internal_repeat;
                    if (eff_rmax > 1 && rg_probe_rep_cnt < eff_rmax) begin
                        next_repc  = rg_probe_rep_cnt + 1;
                        next_slot  = PageSlotId { page: rg_probe_rep_pg, offset: 0 };
                        next_qslot = rg_probe_rep_qslot;
                        next_valid = True;
                    end else if (rg_probe_la_cnt > 0) begin
                        match {.lapg, .laqs} = probe_la_rf.sub(rg_probe_la_rptr[5:0]);
                        la_deq     = True;
                        next_slot  = PageSlotId { page: lapg, offset: 0 };
                        next_qslot = laqs;
                        next_valid = True;
                        next_reppg = lapg;
                        next_repqs = laqs;
                        next_repc  = 1;
                    end else begin
                        next_act   = False;
                        next_repc  = 0;
                        next_valid = False;
                    end
                end else begin
                    next_valid = False;
                end
            end

            if (is_ord_seq_probe && !la_deq && !next_act && rg_probe_la_cnt > 0) begin
                match {.lapg, .laqs} = probe_la_rf.sub(rg_probe_la_rptr[5:0]);
                la_deq     = True;
                next_act   = True;
                next_slot  = PageSlotId { page: lapg, offset: 0 };
                next_qslot = laqs;
                next_valid = True;
                next_reppg = lapg;
                next_repqs = laqs;
                next_repc  = 1;
            end

            if (w_probe_pt_head.wget matches tagged Valid {.ptpg, .ptqs}) begin
                next_slot  = PageSlotId { page: ptpg, offset: 0 };
                next_qslot = ptqs;
                next_valid = True;
            end

            if (w_probe_tok_in.wget matches tagged Valid {.tpg, .tqs}) begin
                UInt#(7) rem_la = rg_probe_la_cnt - (la_deq ? 1 : 0);
                if (!next_act && rem_la == 0) begin
                    next_act   = True;
                    next_slot  = PageSlotId { page: tpg, offset: 0 };
                    next_qslot = tqs;
                    next_valid = True;
                    next_reppg = tpg;
                    next_repqs = tqs;
                    next_repc  = 1;
                end else begin
                    probe_la_rf.upd(rg_probe_la_wptr[5:0], tuple2(tpg, tqs));
                    la_enq = True;
                end
            end

            if (la_deq) rg_probe_la_rptr <= rg_probe_la_rptr + 1;
            if (la_enq) rg_probe_la_wptr <= rg_probe_la_wptr + 1;
            rg_probe_la_cnt    <= rg_probe_la_cnt + (la_enq ? 1 : 0) - (la_deq ? 1 : 0);
            rg_vpd_probe_slot  <= next_slot;
            rg_vpd_probe_qslot <= next_qslot;
            rg_vpd_probe_valid <= next_valid;
            rg_probe_seq_act   <= next_act;
            rg_probe_rep_pg    <= next_reppg;
            rg_probe_rep_qslot <= next_repqs;
            rg_probe_rep_cnt   <= next_repc;
        end
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_et_latches (pw_clr_et_all || pw_set_data_et || pw_clr_data_et
                           || pw_set_token_et || pw_clr_token_et
                           || pw_set_rt_eos || pw_clr_rt_eos || pw_set_tok_closed
                           || pw_new_store_now || pw_last_retired_now);
        if (pw_clr_et_all) begin
            rg_data_et_pending    <= False;
            rg_token_et_pending   <= False;
            rg_rt_eos_pending     <= False;
            rg_tok_stream_closed  <= False;
            rg_last_store_retired <= False;
        end else begin
            if (pw_set_data_et)       rg_data_et_pending <= True;
            else if (pw_clr_data_et)  rg_data_et_pending <= False;

            if (pw_set_token_et)      rg_token_et_pending <= True;
            else if (pw_clr_token_et) rg_token_et_pending <= False;

            if (pw_set_rt_eos)        rg_rt_eos_pending  <= True;
            else if (pw_clr_rt_eos)   rg_rt_eos_pending  <= False;

            if (pw_set_tok_closed)    rg_tok_stream_closed <= True;

            if (pw_new_store_now)         rg_last_store_retired <= False;
            else if (pw_last_retired_now) rg_last_store_retired <= True;
        end
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_par_tok_gate (pw_par_gate_reset || pw_self_tok_acked || pw_self_tok_rcvd
                             || pw_par_mg_launched || (rg_par_active && rg_par_mg_inflight));
        if (pw_par_gate_reset) begin
            rg_par_mg_inflight  <= False;
            rg_par_mg_saw_busy  <= False;
            rg_self_tok_in_loop <= False;
        end else begin
            Bool next_self_loop = rg_self_tok_in_loop;
            if (pw_self_tok_acked)     next_self_loop = True;
            else if (pw_self_tok_rcvd) next_self_loop = False;

            Bool next_inflight = rg_par_mg_inflight;
            Bool next_saw_busy = rg_par_mg_saw_busy;
            if (pw_par_mg_launched) begin
                next_inflight = True;
                next_saw_busy = False;
            end else if (rg_par_active && rg_par_mg_inflight) begin
                if (!rag.can_accept_token()) begin
                    next_saw_busy = True;
                end else if (rg_par_mg_saw_busy && !isValid(rag.pending_self_token()) && !next_self_loop) begin
                    next_inflight = False;
                    next_saw_busy = False;
                end
            end

            rg_par_mg_inflight  <= next_inflight;
            rg_par_mg_saw_busy  <= next_saw_busy;
            rg_self_tok_in_loop <= next_self_loop;
        end
    endrule

    // Forward refilled BankPageFooter responses into VPDescriptorCore Link-TLB & wake chained walkers
    // (Skip vpd installation on empty sentinel replies for speculative requests that raced with retirement!)
    rule install_mode_footer_refill (vsc.portMode.has_mode_footer_rsp());
        PageFooterRspBits rbits = vsc.portMode.peek_mode_footer_rsp();
        PageFooterRsp rsp = unpack(rbits);
        if (rsp.footer.has_link || rsp.footer.terminal_none)
            vpd.install_refilled_footer(rbits);
        vsc.portMode.ack_mode_footer_rsp();
        w_fw_rsp.wset(rsp);
    endrule

    // 8-Slot Parallel Chained Link-TLB Footer Prefetcher:
    //   - Walker 0 maintains a 16-page (128-tile) prefetched horizon ahead of the active read cursor.
    //   - Walkers 1..7 walk up to 7 upcoming chunks in probe_la_rf concurrently across multi-hop RTTs!
    Bit#(7) fw_la_behind = rg_fw_la_ptr - rg_probe_la_rptr;
    Bit#(7) eff_fw_la_ptr = (fw_la_behind[6] == 1'b1) ? rg_probe_la_rptr : rg_fw_la_ptr;
    Bit#(7) fw_la_ahead  = eff_fw_la_ptr - rg_probe_la_rptr;
    Bool    fw_has_unclaimed_la = is_ord_seq_probe
                                  && (eff_fw_la_ptr != rg_probe_la_wptr)
                                  && (unpack(fw_la_ahead) < 7'd6);
    function UInt#(5) fwStepLimit(Integer w);
        return (w == 0) ? 10 : 8;
    endfunction

    Bool    fw_any_step_rdy = (rg_fw_active[0] && !rg_fw_inflight[0] && rg_fw_steps[0] < 10)
                           || (rg_fw_active[1] && !rg_fw_inflight[1] && rg_fw_steps[1] < 8)
                           || (rg_fw_active[2] && !rg_fw_inflight[2] && rg_fw_steps[2] < 8)
                           || (rg_fw_active[3] && !rg_fw_inflight[3] && rg_fw_steps[3] < 8)
                           || (rg_fw_active[4] && !rg_fw_inflight[4] && rg_fw_steps[4] < 8)
                           || (rg_fw_active[5] && !rg_fw_inflight[5] && rg_fw_steps[5] < 8)
                           || (rg_fw_active[6] && !rg_fw_inflight[6] && rg_fw_steps[6] < 8)
                           || (rg_fw_active[7] && !rg_fw_inflight[7] && rg_fw_steps[7] < 8);

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_footer_walkers (pw_rob_clear || pw_clr_et_all
                               || isValid(w_fw_rsp.wget)
                               || isValid(rg_fw_just_rsp)
                               || isValid(w_fw_urgent_miss.wget)
                               || isValid(w_fw_cursor_step.wget)
                               || isValid(w_fw_cursor_hint.wget)
                               || isValid(w_fw_retired_pg.wget)
                               || (fw_la_behind[6] == 1'b1)
                               || fw_has_unclaimed_la
                               || fw_any_step_rdy);
        if (pw_rob_clear || pw_clr_et_all) begin
            for (Integer w = 0; w < 8; w = w + 1) begin
                rg_fw_active[w]   <= False;
                rg_fw_inflight[w] <= False;
                rg_fw_qslot[w]    <= 0;
                rg_fw_steps[w]    <= 0;
                rg_fw_cptr[w]     <= 0;
            end
            rg_fw_la_ptr   <= 0;
            rg_fw_rr       <= 1;
            rg_fw_just_rsp <= tagged Invalid;
        end else begin
            Vector#(8, Bool)        next_act   = readVReg(rg_fw_active);
            Vector#(8, Bool)        next_inf   = readVReg(rg_fw_inflight);
            Vector#(8, PageHandle)  next_pg    = readVReg(rg_fw_page);
            Vector#(8, QSlotTicket) next_qs    = readVReg(rg_fw_qslot);
            Vector#(8, UInt#(5))    next_steps = readVReg(rg_fw_steps);
            Vector#(8, Bit#(7))     next_cptr  = readVReg(rg_fw_cptr);
            Bit#(7)                 next_lptr  = eff_fw_la_ptr;
            UInt#(3)                next_rr    = rg_fw_rr;
            Maybe#(PageHandle)      next_jrsp  = tagged Invalid;

            // 0. Cancel any non-inflight lookahead walker whose chunk already became active or whose page just retired!
            for (Integer w = 1; w < 8; w = w + 1) begin
                Bit#(7) c_diff = next_cptr[w] - rg_probe_la_rptr;
                if (next_act[w] && !next_inf[w] && (c_diff[6] == 1'b1))
                    next_act[w] = False;
            end
            if (w_fw_retired_pg.wget matches tagged Valid .rpg) begin
                for (Integer w = 0; w < 8; w = w + 1) begin
                    if (next_act[w] && !next_inf[w] && next_pg[w] == rpg)
                        next_act[w] = False;
                end
            end

            // 1. Complete arriving PageFooterRsp and chain immediately to footer.next_ref!
            if (w_fw_rsp.wget matches tagged Valid .rsp) begin
                next_jrsp = tagged Valid rsp.page;
                for (Integer w = 0; w < 8; w = w + 1) begin
                    if (next_act[w] && next_inf[w] && next_pg[w] == rsp.page) begin
                        next_inf[w] = False;
                        Bit#(7) c_diff = next_cptr[w] - rg_probe_la_rptr;
                        Bool chunk_still_future = (w == 0) || (c_diff[6] == 1'b0);
                        Bool not_retiring_now   = (w_fw_retired_pg.wget != tagged Valid rsp.footer.next_ref);
                        if (rsp.footer.has_link && chunk_still_future && not_retiring_now
                            && (next_steps[w] + 1 < fwStepLimit(w))) begin
                            next_pg[w]    = rsp.footer.next_ref;
                            next_qs[w]    = 0;
                            next_steps[w] = next_steps[w] + 1;
                        end else begin
                            next_act[w] = False;
                        end
                    end
                end
            end

            // 2. Active cursor updates for Walker 0 (ignore w_fw_urgent_miss when mpg just arrived!)
            if (w_fw_urgent_miss.wget matches tagged Valid {.mpg, .mqs}) begin
                Bool rsp_arriving_now = (next_jrsp == tagged Valid mpg)
                                     || (rg_fw_just_rsp == tagged Valid mpg);
                if (!rsp_arriving_now) begin
                    Bool already_inf = False;
                    for (Integer w = 0; w < 8; w = w + 1) begin
                        if (next_act[w] && next_inf[w] && next_pg[w] == mpg)
                            already_inf = True;
                    end
                    next_act[0]   = True;
                    next_inf[0]   = already_inf;
                    next_pg[0]    = mpg;
                    next_qs[0]    = mqs;
                    next_steps[0] = 0;
                end
            end else if (w_fw_cursor_step.wget matches tagged Valid {.npg, .nqs}) begin
                if (next_act[0]) begin
                    if (next_steps[0] > 0)
                        next_steps[0] = next_steps[0] - 1;
                end else begin
                    next_act[0]   = True;
                    next_inf[0]   = False;
                    next_pg[0]    = npg;
                    next_qs[0]    = nqs;
                    next_steps[0] = 0;
                end
            end else if (w_fw_cursor_hint.wget matches tagged Valid {.hpg, .hqs}) begin
                if (!next_act[0]) begin
                    next_act[0]   = True;
                    next_inf[0]   = False;
                    next_pg[0]    = hpg;
                    next_qs[0]    = hqs;
                    next_steps[0] = 1;
                end
            end

            // 3. Claim next upcoming chunk head from probe_la_rf into a free Walker 1..7
            if (fw_has_unclaimed_la) begin
                Bool claimed = False;
                for (Integer w = 1; w < 8; w = w + 1) begin
                    if (!claimed && !next_act[w]) begin
                        match {.la_pg, .la_qs} = probe_la_rf.sub(eff_fw_la_ptr[5:0]);
                        claimed       = True;
                        next_act[w]   = True;
                        next_inf[w]   = False;
                        next_pg[w]    = la_pg;
                        next_qs[w]    = la_qs;
                        next_steps[w] = 0;
                        next_cptr[w]  = eff_fw_la_ptr;
                        next_lptr     = eff_fw_la_ptr + 1;
                    end
                end
            end

            // 4. Advance or dispatch 1 ready walker (priority to Walker 0, then RR across 1..7)
            Maybe#(UInt#(3)) pick_w = tagged Invalid;
            if (next_act[0] && !next_inf[0] && next_steps[0] < 10) begin
                pick_w = tagged Valid 0;
            end else begin
                UInt#(3) base_w = (rg_fw_rr == 0) ? 1 : rg_fw_rr;
                for (Integer k = 0; k < 7; k = k + 1) begin
                    UInt#(4) sum4 = zeroExtend(base_w - 1) + fromInteger(k);
                    UInt#(3) cand = truncate((sum4 >= 7) ? (sum4 - 7) : sum4) + 1;
                    if (!isValid(pick_w) && next_act[cand] && !next_inf[cand] && next_steps[cand] < 8)
                        pick_w = tagged Valid cand;
                end
            end

            if (pick_w matches tagged Valid .sw) begin
                PageHandle  qpg   = next_pg[sw];
                QSlotTicket qqs   = next_qs[sw];
                UInt#(5)    slim  = (sw == 0) ? 10 : 8;
                Bool        in_qp = isQueuedTicket(qqs);
                UInt#(5)    nstep = in_qp ? next_steps[sw] : (next_steps[sw] + 1);
                match {.hit, .hlink, .npg, .nqs} = vpd.lookup_cached_link(qpg, qqs);
                if (hit) begin
                    if (hlink && (nstep < slim)) begin
                        next_pg[sw]    = npg;
                        next_qs[sw]    = nqs;
                        next_steps[sw] = nstep;
                    end else begin
                        next_act[sw] = False;
                    end
                    if (sw != 0)
                        next_rr = (sw == 7) ? 1 : (sw + 1);
                end else begin
                    Bool dup_inf = False;
                    for (Integer w = 0; w < 8; w = w + 1) begin
                        if (fromInteger(w) != sw && next_act[w] && next_inf[w] && next_pg[w] == qpg)
                            dup_inf = True;
                    end
                    if (dup_inf) begin
                        next_inf[sw] = True;
                        if (sw != 0)
                            next_rr = (sw == 7) ? 1 : (sw + 1);
                    end else if (vsc.portMode.can_request_mode_footer()) begin
                        vsc.portMode.request_mode_footer(qpg);
                        next_inf[sw] = True;
                        if (sw != 0)
                            next_rr = (sw == 7) ? 1 : (sw + 1);
                    end
                end
            end

            writeVReg(rg_fw_active, next_act);
            writeVReg(rg_fw_inflight, next_inf);
            writeVReg(rg_fw_page, next_pg);
            writeVReg(rg_fw_qslot, next_qs);
            writeVReg(rg_fw_steps, next_steps);
            writeVReg(rg_fw_cptr, next_cptr);
            rg_fw_la_ptr   <= next_lptr;
            rg_fw_rr       <= next_rr;
            rg_fw_just_rsp <= next_jrsp;
        end
    endrule

    // ------------------------------------------------------------------------
    // 5. Mode Configuration & SmallPool / 2D-RT Ring Page Management
    // ------------------------------------------------------------------------
    rule apply_mode_cfg_wires (any_cfg_wire);
        PendSmallCfg sm = fromMaybe(rg_latched_small, w_cfg_small.wget);
        Maybe#(RetileTransposeConfig) rtc = isValid(w_cfg_rt.wget) ? fromMaybe(tagged Invalid, w_cfg_rt.wget)
                                                                   : rg_latched_rt;
        rg_latched_small <= sm;
        rg_latched_rt    <= rtc;

        Bool do_full_reconf = isValid(w_cfg_reconf.wget) || isValid(w_cfg_shuf.wget);
        if (do_full_reconf) begin
            PMUModeConfig mc = rg_mode_cfg;
            if (w_cfg_reconf.wget matches tagged Valid .bc) begin
                Bool rel_et = False;
                StopToken r_val = 0;
                if (bc.new_rank matches tagged Valid .rr) begin
                    r_val  = rr;
                    rel_et = isReleaseOnEndTokenRank(rr);
                end
                Bool rt_en   = isValid(rtc);
                Bool rt_1d   = False;
                if (rtc matches tagged Valid .rt) begin
                    Bool is_blk = (rt.mode == Retile_Reblock || rt.mode == Retile_Unblock);
                    Bool rt_a2d = (rt.mode == Retile_AccumRows && rt.rank >= 3);
                    Bool rt_s2d = (rt.mode == Retile_SplitRows && rt.rank == 0);
                    Bool rt_mem = (is_blk && rt.rank >= 2) || rt_a2d || rt_s2d;
                    rt_1d = !rt_mem;
                end
                mc = PMUModeConfig {
                    active: isValid(bc.new_rank) || rt_en,
                    rank: r_val,
                    release_on_et: rel_et,
                    evict_pri: truncate(pack(fromMaybe(0, bc.new_evict_priority))),
                    accum_rank: bc.new_accum_rank,
                    accum_dtype: PMU_DTYPE_BF16,
                    internal_repeat: bc.internal_repeat,
                    repeat_rank: bc.repeat_rank_in,
                    repeat_promotes: bc.repeat_promotes_in,
                    parallel_cfg: bc.parallel_cfg,
                    accum_reduces_t_st: bc.accum_reduces_t_st,
                    token_promotes_t_st: bc.token_promotes_t_st,
                    passthrough: rt_1d ? True : bc.passthrough_in,
                    small_enabled: False, // enabled once small_pool_q finishes pre-allocating
                    small_slots: sm.slots,
                    small_repeats: sm.repeats,
                    small_length: sm.length,
                    shuffle_enabled: False,
                    shuffle_logical_rank: 0,
                    shuffle_num_buckets: 0,
                    shuffle_index_offset: 0,
                    rt_cfg: rtc
                };
            end else begin
                mc.small_slots   = sm.slots;
                mc.small_repeats = sm.repeats;
                mc.small_length  = sm.length;
                mc.rt_cfg        = rtc;
            end

            if (w_cfg_shuf.wget matches tagged Valid {.lrank, .nbuck, .ioff}) begin
                mc.shuffle_enabled      = True;
                mc.shuffle_logical_rank = lrank;
                mc.shuffle_num_buckets  = nbuck;
                mc.shuffle_index_offset = ioff;
                mc.small_enabled        = False;
            end

            // Reuse already-leased pinned local SmallPool pages when possible; only release excess or on disable
            Bool want_small = mc.active && sm.enabled && !mc.shuffle_enabled && !isValid(mc.rt_cfg)
                              && (sm.slots > 0) && (sm.slots <= 128);
            UInt#(8) keep_tgt  = want_small ? truncate(min(128, sm.slots + 6)) : 0;
            Bool need_rel      = (rg_small_leased_cnt > keep_tgt);
            mc.small_enabled   = False;
            rg_small_release_tgt <= keep_tgt;
            rg_small_settle_cnt  <= 0;
            rg_small_releasing   <= need_rel;
            rg_small_checking    <= want_small;
            rg_small_alloc_rem   <= want_small ? truncate(sm.slots) : 0;
            rg_small_ready       <= False;

            Bool rt_mem_now = False;
            if (mc.rt_cfg matches tagged Valid .rt) begin
                Bool is_blk = (rt.mode == Retile_Reblock || rt.mode == Retile_Unblock);
                Bool rt_a2d = (rt.mode == Retile_AccumRows && rt.rank >= 3);
                Bool rt_s2d = (rt.mode == Retile_SplitRows && rt.rank == 0);
                rt_mem_now  = (is_blk && rt.rank >= 2) || rt_a2d || rt_s2d;
            end

            rg_mode_cfg         <= mc;
            rg_ever_configured  <= True;
            rg_par_active       <= isValid(mc.parallel_cfg);
            rg_rt_active        <= isValid(mc.rt_cfg);
            rg_rt_use_mem_stage <= rt_mem_now;
            rg_small_collapses  <= isValid(mc.accum_rank) && (pcNpDrain(fromMaybe(0, mc.accum_rank)) <= 1);

            wag.reconfigure(pack(mc));
            rag.reconfigure(pack(mc));
            vpd.reset_descriptors();
            vsc.portMode.reset_mode_context();
            rt32.configure(isValid(mc.rt_cfg), pack(fromMaybe(unpack(0), mc.rt_cfg)));

            rg_open_page          <= tagged Invalid;
            rg_prev_tail          <= tagged Invalid;
            rg_chunk_head_qslot   <= 0;
            rg_accum_head_qslot   <= 0;
            rg_shuf_has_tail      <= 0;
            rg_top_shuf_mask      <= 0;
            rg_top_shuf_draining  <= False;
            rg_rt2d_alloc_pg      <= 0;
            rg_rt2d_free_pg       <= 0;
            rg_rt2d_wr_vaddr      <= 0;
            rg_rt2d_rd_vaddr      <= 0;
            rg_rt1d_spilled       <= False;
            pw_rob_clear.send();
            rg_last_stored_slot   <= tagged Invalid;
            pw_clr_et_all.send();
            norm_store_tok_q.clear();
            par_store_tok_q.clear();
            pw_par_gate_reset.send();
            rg_latched_par_hst    <= 0;
            rg_has_latched_hst    <= False;
        end else if (isValid(w_cfg_small.wget) && rg_mode_cfg.active) begin
            // Handle configure_small_chunk called after reconfigure in direct unit tests
            PMUModeConfig mc = rg_mode_cfg;
            mc.small_slots   = sm.slots;
            mc.small_repeats = sm.repeats;
            mc.small_length  = sm.length;
            mc.small_enabled = False;
            Bool want_sm     = sm.enabled && (sm.slots > 0) && (sm.slots <= 128)
                               && !mc.shuffle_enabled && !isValid(mc.rt_cfg);
            UInt#(8) keep_tgt2 = want_sm ? truncate(min(128, sm.slots + 6)) : 0;
            rg_small_release_tgt <= keep_tgt2;
            rg_small_settle_cnt  <= 0;
            rg_small_releasing   <= (rg_small_leased_cnt > keep_tgt2);
            rg_small_checking    <= want_sm;
            rg_small_alloc_rem   <= want_sm ? truncate(sm.slots) : 0;
            rg_small_ready       <= False;
            rg_mode_cfg <= mc;
            pw_rob_clear.send();
            wag.reconfigure(pack(mc));
            rag.reconfigure(pack(mc));
        end
    endrule

    // Drain excess SmallPool pages back to VSC and wait for SRAM freelist settle before re-checking
    rule release_old_small_pool (!any_cfg_wire && rg_small_releasing);
        if (rg_small_leased_cnt > rg_small_release_tgt && small_pool_q.notEmpty) begin
            vsc.portMode.free_mode_page(small_pool_q.first);
            small_pool_q.deq();
            rg_small_leased_cnt <= rg_small_leased_cnt - 1;
        end else if (rg_small_settle_cnt < 24) begin
            rg_small_settle_cnt <= rg_small_settle_cnt + 1;
        end else begin
            rg_small_settle_cnt <= 0;
            rg_small_releasing  <= False;
            vsc.portMode.reset_mode_context();
        end
    endrule

    // Check SmallPool local SRAM headroom (counting already-leased pool pages + VSC warm pin page)
    rule check_small_pool_headroom (!any_cfg_wire && !rg_small_releasing && rg_small_checking);
        VSCIOStatusSnap io_snap = unpack(vsc.portIO.io_status_snap());
        UInt#(9) total_avail = io_snap.free_sram_sets + zeroExtend(rg_small_leased_cnt);
        if (total_avail > 0 || bank_init_done) begin
            rg_small_checking <= False;
            if (total_avail >= zeroExtend(rg_small_alloc_rem) && rg_small_alloc_rem != 0) begin
                UInt#(9) phys_target = min(128, min(total_avail, zeroExtend(rg_small_alloc_rem) + 6));
                UInt#(8) need_more   = (phys_target > zeroExtend(rg_small_leased_cnt))
                    ? truncate(phys_target - zeroExtend(rg_small_leased_cnt)) : 0;
                rg_small_alloc_rem <= need_more;
                if (need_more == 0)
                    rg_small_ready <= True;
                PMUModeConfig mc = rg_mode_cfg;
                mc.small_enabled = True;
                rg_mode_cfg <= mc;
                wag.reconfigure(pack(mc));
                rag.reconfigure(pack(mc));
            end else begin
                rg_small_alloc_rem <= 0;
                if (rg_small_leased_cnt != 0) begin
                    rg_small_release_tgt <= 0;
                    rg_small_settle_cnt  <= 0;
                    rg_small_releasing   <= True;
                end
            end
        end
    endrule

    // Stream-allocate pinned local SRAM pages for SmallPool (opens rg_small_ready as soon as 4 pages are buffered, finishing remainder in background!)
    rule alloc_small_pool_pages (!any_cfg_wire && !rg_small_releasing && !rg_small_checking
                                 && !rg_rt_use_mem_stage && !rg_mode_cfg.shuffle_enabled && rg_mode_cfg.small_enabled
                                 && rg_small_alloc_rem != 0 && rg_retire_cnt == 0 && small_pool_q.notFull);
        if (vsc.portMode.can_alloc_mode_mask()[pack(ALLOC_PIN_LOCAL)] == 1'b1) begin
            PageHandle pg <- vsc.portMode.alloc_mode_page(ALLOC_PIN_LOCAL, rg_mode_cfg.evict_pri);
            small_pool_q.enq(pg);
            UInt#(8) nxt_leased = rg_small_leased_cnt + 1;
            rg_small_leased_cnt <= nxt_leased;
            if (rg_small_alloc_rem == 1) begin
                rg_small_alloc_rem <= 0;
                rg_small_ready     <= True;
            end else begin
                rg_small_alloc_rem <= rg_small_alloc_rem - 1;
                if (nxt_leased >= 4)
                    rg_small_ready <= True;
            end
        end else begin
            // If local SRAM was exhausted by concurrent neighbor spill before SmallPool
            // finished leasing:
            //  - If rg_small_ready is already True (stream already active with >=4 pages),
            //    simply stop background leasing without touching wag/rag!
            //  - If !rg_small_ready (still in config_busy()), abort SmallPool cleanly so
            //    SynthBSV_PMU.finish_config_apply can never deadlock.
            VSCIOStatusSnap io_snap = unpack(vsc.portIO.io_status_snap());
            if (bank_init_done && io_snap.free_sram_sets == 0) begin
                rg_small_alloc_rem <= 0;
                if (!rg_small_ready) begin
                    PMUModeConfig mc = rg_mode_cfg;
                    mc.small_enabled = False;
                    rg_mode_cfg <= mc;
                    wag.reconfigure(pack(mc));
                    rag.reconfigure(pack(mc));
                    if (rg_small_leased_cnt != 0) begin
                        rg_small_release_tgt <= 0;
                        rg_small_settle_cnt  <= 0;
                        rg_small_releasing   <= True;
                    end
                end
            end
        end
    endrule

    // Reclaim retired 2D-RT ring pages behind rg_rt2d_rd_vaddr, or remaining ring pages on EOS
    UInt#(11) rt2d_target_free_pg = unpack(pack(rg_rt2d_rd_vaddr)[13:3]);
    Bool rt2d_has_completed_page  = (rg_rt2d_alloc_pg != rg_rt2d_free_pg)
                                    && (unpack(pack(rg_rt2d_free_pg)[10:0]) != rt2d_target_free_pg
                                        || (wag.data_stream_closed() && rg_rt2d_batch_cnt == 0
                                            && rg_rob_cnt == 0 && rg_retire_cnt == 0));
    rule free_completed_rt2d_page (!any_cfg_wire && !rg_small_releasing && rg_rt_use_mem_stage && rt2d_has_completed_page);
        Bit#(11) fidx = pack(rg_rt2d_free_pg)[10:0];
        vsc.portMode.free_mode_page(rt2d_page_ring.sub(fidx));
        rg_rt2d_free_pg <= rg_rt2d_free_pg + 1;
    endrule

    // ------------------------------------------------------------------------
    // 6. Stage A (Earliest in Cycle): Mode Read Issue -> CH_MODE ROB
    //    Executes BEFORE data_in / capacity_final_read so same-cycle local SRAM
    //    refunds feed SynthBSV_PMU.capacityAvailable() without cycles!
    // ------------------------------------------------------------------------
    rule mode_read_issue (!any_cfg_wire && !cfg_setup_busy && rg_mode_cfg.active && rg_rob_cnt < 32 && rag.has_active_read());
        Bit#(8)    h_idx = rag.lookup_head_idx();
        match {.h_slot, .h_qslot} = row_head_rf.sub(h_idx);
        PageSlotId  probe_slot  = rg_vpd_probe_valid ? rg_vpd_probe_slot  : h_slot;
        QSlotTicket probe_qslot = rg_vpd_probe_valid ? rg_vpd_probe_qslot : h_qslot;
        VPTraverseRes vpd_res = unpack(vpd.traverse_next(probe_slot, probe_qslot));

        if (rag.peek_issue(vpd_res.payload_ready, vpd_res.nk, vpd_res.next_page, vpd_res.next_qslot, h_slot, h_qslot) matches tagged Valid .pbits) begin
            ReadIssuePlan plan = unpack(pbits);
            Bit#(11)   seek_vpg     = pack(plan.target_slot.page.vp);
            PageHandle seek_real_pg = rt2d_page_ring.sub(seek_vpg);
            PageHandle rd_chk_pg    = (plan.op == TRAV_SEEK_OFFSET) ? seek_real_pg : plan.target_slot.page;
            Bool       vsc_rd_ready = vsc.portMode.can_issue_mode_read(rd_chk_pg);

            // 6a. 2D RetileTranspose Strided Ring Read
            if (plan.op == TRAV_SEEK_OFFSET) begin
                PageHandle real_pg   = seek_real_pg;
                PageSlotId real_slot = PageSlotId { page: real_pg, offset: plan.target_slot.offset };
                ModeRobMeta meta = ModeRobMeta {
                    slot: real_slot,
                    qslot: 0,
                    free_vp: plan.dealloc_page,
                    pt_resolve: False,
                    par_read: False,
                    matrix_done: False,
                    shuffle_bucket_done: False,
                    is_et_last: plan.is_et_last_beat,
                    head_idx: 0,
                    out_st_override: 0,
                    use_st_override: False,
                    out_tst_override: 0,
                    use_tst_override: False,
                    promote_tst: False,
                    token_rel_st: 0,
                    rt_blk_len: plan.rt_blk_len,
                    rt_split2d_row: plan.rt_split2d_row,
                    rt_t_last: plan.rt_t_last,
                    rt_batch_last: plan.rt_batch_last,
                    rt_rep_last: plan.rt_rep_last
                };
                if (plan.synthetic_zero) begin
                    w_rob_enq.wset(tuple2(meta, True));
                    rag.commit_issue(NEXT_NONE, tagged Invalid, 0, h_slot, h_qslot);
                end else if (vsc_rd_ready) begin
                    vsc.portMode.issue_mode_read(real_slot, rg_rob_tail, False, False, False);
                    w_rob_enq.wset(tuple2(meta, False));
                    rag.commit_issue(NEXT_NONE, tagged Invalid, 0, h_slot, h_qslot);
                end
            end

            // 6b. Linked Modes (Bufferize / Release-on-ET / Repeat / SmallPool / Passthrough / Parallel / Shuffle)
            else begin
                if (!rg_vpd_probe_valid || probe_slot != plan.target_slot || probe_qslot != plan.target_qslot) begin
                    w_probe_align.wset(tuple2(plan.target_slot, plan.target_qslot));
                end else if (!vpd_res.tlb_hit) begin
                    w_fw_urgent_miss.wset(tuple2(plan.target_slot.page, plan.target_qslot));
                end else if (vpd_res.payload_ready) begin
                    if (vpd_res.next_page matches tagged Valid .npg) begin
                        w_fw_cursor_hint.wset(tuple2(npg, vpd_res.next_qslot));
                    end

                    Bool shuf_b_done = rg_mode_cfg.shuffle_enabled && plan.use_st_override;
                    ModeRobMeta meta = ModeRobMeta {
                        slot: plan.target_slot,
                        qslot: plan.target_qslot,
                        free_vp: plan.dealloc_page,
                        pt_resolve: (plan.op == TRAV_PT_RESOLVE),
                        par_read: plan.par_read,
                        matrix_done: plan.is_final_matrix_beat,
                        shuffle_bucket_done: shuf_b_done,
                        is_et_last: plan.is_et_last_beat,
                        head_idx: plan.retire_head_idx,
                        out_st_override: plan.out_st_override,
                        use_st_override: plan.use_st_override,
                        out_tst_override: plan.out_tst_override,
                        use_tst_override: plan.use_tst_override,
                        promote_tst: plan.promote_tst,
                        token_rel_st: plan.token_rel_st,
                        rt_blk_len: 0,
                        rt_split2d_row: 0,
                        rt_t_last: False,
                        rt_batch_last: False,
                        rt_rep_last: False
                    };

                    Bool is_sram      = vsc.portMode.is_onchip_sram(plan.target_slot.page);
                    Bool tail_cap_ok  = !is_sram
                                        || (rg_small_ready && !rg_small_collapses)
                                        || rg_mode_cfg.passthrough || rg_par_active
                                        || !plan.is_final_chunk_read
                                        || (rg_small_ready ? (rg_rob_cnt < 4)
                                                           : (rg_rob_cnt < fromInteger(valueOf(FRAMES_PER_SET))));
                    Bool can_do_issue = ((plan.op == TRAV_PT_RESOLVE) || vsc_rd_ready) && tail_cap_ok;
                    if (can_do_issue) begin
                        if (plan.op == TRAV_PT_RESOLVE) begin
                            w_rob_enq.wset(tuple2(meta, True));
                        end else begin
                            if (is_sram && plan.is_final_chunk_read) begin
                                if (!rg_small_ready)         pw_cap_final_read.send();
                                else if (rg_small_collapses) pw_cap_pool_final_rd.send();
                            end
                            if (is_sram && plan.is_final_par_tile) begin
                                pw_cap_par_issue.send();
                            end
                            vsc.portMode.issue_mode_read(
                                plan.target_slot,
                                rg_rob_tail,
                                plan.dealloc_page && !rg_small_ready,
                                !is_sram && plan.is_final_chunk_read,
                                !is_sram && plan.is_final_par_tile
                            );
                            w_rob_enq.wset(tuple2(meta, False));
                        end

                        rag.commit_issue(vpd_res.nk, vpd_res.next_page, vpd_res.next_qslot, h_slot, h_qslot);

                        // Advance probe_slot in lockstep for II = 1.00
                        Bool sm_force_end = rg_mode_cfg.small_enabled
                            && (rg_small_collapses
                                || (zeroExtend(unpack(plan.target_slot.offset)) + 1 >= rg_mode_cfg.small_length));
                        if (plan.op == TRAV_PT_PREVIEW) begin
                            w_probe_adv.wset(tuple3(True, plan.target_slot, plan.target_qslot));
                        end else if (!sm_force_end && vpd_res.nk == NEXT_FRAME) begin
                            w_probe_adv.wset(tuple3(True, PageSlotId {
                                page: plan.target_slot.page, offset: plan.target_slot.offset + 1
                            }, plan.target_qslot));
                        end else if (!sm_force_end && vpd_res.nk == NEXT_SET &&& vpd_res.next_page matches tagged Valid .npg) begin
                            w_probe_adv.wset(tuple3(True, PageSlotId { page: npg, offset: 0 }, vpd_res.next_qslot));
                            w_fw_cursor_step.wset(tuple2(npg, vpd_res.next_qslot));
                        end else begin
                            w_probe_adv.wset(tuple3(False, unpack(0), 0));
                        end
                    end
                end
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // 7. IO Prefetch Ingest (Dedicated fifo_data_in OR Legacy data_in fallback)
    // ------------------------------------------------------------------------
    rule ingest_io_fifo_beat (ooo_ag.can_put_fifo_beat()
                              && (isValid(w_dedicated_fifo_in.wget) || isValid(w_legacy_fifo_in.wget)));
        if (w_dedicated_fifo_in.wget matches tagged Valid .fbits) begin
            ooo_ag.put_fifo_beat(fbits);
            w_ded_fifo_accepted <= True;
        end else if (w_legacy_fifo_in.wget matches tagged Valid .lbits) begin
            ooo_ag.put_fifo_beat(lbits);
            w_leg_fifo_accepted <= True;
        end
    endrule

    // ------------------------------------------------------------------------
    // 8. Stage B: Mode Write & Ingest Step (External data_in OR FIFO Replay)
    // ------------------------------------------------------------------------
    Bool has_ext_mode_in = isValid(w_ext_mode_data_in.wget);
    Bool has_replay_in   = !has_ext_mode_in && ooo_ag.fifo_replay_active()
                           && w_replay_allowed && ooo_ag.ch_io_has_beat();

    rule mode_write_step (!any_cfg_wire && !cfg_setup_busy && rg_mode_cfg.active
                          && (has_ext_mode_in || has_replay_in));
        Bool from_replay = !has_ext_mode_in;
        ChannelMessageBits cm_bits = 0;
        if (w_ext_mode_data_in.wget matches tagged Valid .ebits) begin
            cm_bits = ebits;
        end else begin
            match {.rep_gid, .rep_is_end, .rep_tt_bits} = ooo_ag.ch_io_peek_beat();
            PMUTaggedTile rep_tt = unpack(rep_tt_bits);
            ChannelMessage rep_cm = ChannelMessage {
                id: rep_gid,
                body: rep_is_end
                    ? tagged Tag_EndToken
                    : tagged Tag_Data tuple3(tagged Tag_Tile rep_tt.t, rep_tt.st, rep_tt.t_st)
            };
            cm_bits = pack(rep_cm);
        end
        ChannelMessage cm = unpack(cm_bits);
        Bool is_data_tile = False;
        StopToken in_st   = 0;
        if (cm.body matches tagged Tag_Data {.d, .st_v, .*} &&& d matches tagged Tag_Tile .*) begin
            is_data_tile = True;
            in_st        = st_v;
        end

        // 8a. 1D RetileTranspose 0-cycle cut-through fast path
        Bool rt_1d_mode = rg_rt_active && !rg_rt_use_mem_stage;
        Bool rt_1d_drained_spill = (rg_rob_cnt == 0) && (rg_retire_cnt == 0)
                                   && !isValid(rg_open_page) && vsc.portMode.mode_vtm_inflight_zero();
        Bool rt_1d_cut_ok = rt_1d_mode && (!rg_rt1d_spilled || rt_1d_drained_spill)
                            && !rg_rt_eos_pending && rt32.can_accept_beat();

        if (rt_1d_mode && rt_1d_cut_ok) begin
            if (rg_rt1d_spilled) rg_rt1d_spilled <= False;
            rg_last_data_gid <= cm.id;
            if (cm.body matches tagged Tag_Data {.d, .st_v, .lt_v} &&& d matches tagged Tag_Tile .t_v) begin
                rt32.put_beat(pack(VTMStreamBeat {
                    ptt: PMUTaggedTile { t: t_v, st: st_v, t_st: lt_v, et: 0 },
                    stream_id: cm.id,
                    blk_len: 0,
                    split2d_row: 0,
                    t_last: False,
                    batch_last: False,
                    rep_last: False,
                    is_eos: False
                }));
            end else begin
                rt32.put_beat(pack(VTMStreamBeat {
                    ptt: unpack(0),
                    stream_id: cm.id,
                    blk_len: 0,
                    split2d_row: 0,
                    t_last: False,
                    batch_last: False,
                    rep_last: False,
                    is_eos: True
                }));
            end
            if (from_replay) begin
                ooo_ag.ch_io_ack_beat();
                w_replay_committed <= tagged Valid tuple2(is_data_tile, in_st);
            end else begin
                w_mode_data_accepted <= True;
            end
        end

        // 8b. General Mode WriteAG -> VSC.portMode + VPDescriptorCore
        else begin
            if (rt_1d_mode && !rt32.can_accept_beat())
                rg_rt1d_spilled <= True;

            WritePlan plan = unpack(wag.peek_step(cm_bits, isValid(rg_open_page)));

            // Mode-level backpressure gates
            Bool shuf_gate_ok = !rg_mode_cfg.shuffle_enabled
                || (!rg_top_shuf_draining
                    && (is_data_tile ? !wag.wants_shuffle_mask()
                                     : (rg_tok_stream_closed && wag.wants_shuffle_mask())));
            Bool par_gate_ok = !rg_par_active || !is_data_tile
                || (plan.kind != WRITE_APPEND_TILE) || !wag.par_matrix_buffered();
            Bool tok_q_ok = !plan.emit_token
                || (rg_par_active ? par_store_tok_q.notFull : norm_store_tok_q.notFull);
            Bool rt2d_q_ok = !rg_rt_use_mem_stage || !plan.push_rt2d_batch || (rg_rt2d_batch_cnt < 16);

            if (shuf_gate_ok && par_gate_ok && tok_q_ok && rt2d_q_ok) begin
                // Single-port pre-muxed VSC value-method queries across all write sub-cases
                PageSlotId raw_exp_slot = fromMaybe(unpack(0), plan.explicit_slot);
                Bit#(11)   raw_vpg      = pack(raw_exp_slot.page.vp);
                PageHandle ring_pg_lu   = rt2d_page_ring.sub(raw_vpg);
                Bit#(7)    shuf_b7      = plan.row_or_bucket_idx[6:0];
                Tuple2#(TaggedPage, FrameOffset) shuf_prev_lu = shuf_prev_tail_rf.sub(shuf_b7);
                match {.open_tpg_lu, .open_off_lu, .open_wr_lu} = fromMaybe(unpack(0), rg_open_page);
                Tuple2#(TaggedPage, FrameOffset) prev_tail_lu = fromMaybe(unpack(0), rg_prev_tail);

                Maybe#(Tuple2#(TaggedPage, FrameOffset)) close_tail_cand = tagged Invalid;
                if (isValid(rg_open_page) && open_wr_lu) begin
                    close_tail_cand = tagged Valid tuple2(open_tpg_lu, open_off_lu - 1);
                end else if (isValid(rg_prev_tail)) begin
                    close_tail_cand = rg_prev_tail;
                end

                PageHandle link_chk_pg = (plan.kind == WRITE_CLOSE_END)
                    ? tpl_1(fromMaybe(unpack(0), close_tail_cand)).page
                    : (rg_mode_cfg.shuffle_enabled ? tpl_1(shuf_prev_lu).page : tpl_1(prev_tail_lu).page);

                PageHandle wr_chk_pg = (plan.kind == WRITE_ACCUM_RMW || plan.kind == WRITE_ACCUM_DRAIN)
                    ? (rg_rt_use_mem_stage ? ring_pg_lu : raw_exp_slot.page)
                    : (rg_rt_use_mem_stage
                        ? ring_pg_lu
                        : (rg_mode_cfg.shuffle_enabled ? raw_exp_slot.page : open_tpg_lu.page));
                let wr_chk_op = (plan.kind == WRITE_ACCUM_RMW || plan.kind == WRITE_ACCUM_DRAIN)
                    ? plan.rmw_op.kind
                    : RMW_OVERWRITE;

                Bool vsc_alloc_ready = (!rg_rt_use_mem_stage && !rg_mode_cfg.shuffle_enabled && rg_mode_cfg.small_enabled && rg_small_ready)
                    ? False
                    : (vsc.portMode.can_alloc_mode_mask()[pack(plan.alloc_policy)] == 1'b1);
                Bool vsc_link_ready  = vsc.portMode.can_link_or_seal_mode_page(link_chk_pg);
                Bool vsc_wr_ready    = vsc.portMode.write_ready(wr_chk_pg, wr_chk_op);

                // Case 1: SmallPool frame-0 register fold OR Shuffle mask==0 drop (0 VSC writes!)
                if (plan.kind == WRITE_SMALL_FOLD || plan.kind == WRITE_DROP_TILE) begin
                    rg_last_data_gid <= cm.id;
                    wag.commit_step(cm_bits, unpack(0), tagged Invalid);
                    if (plan.push_rt2d_batch && rg_mode_cfg.shuffle_enabled) begin
                        rag.push_rt2d_batch(pack(plan.rt2d_batch));
                        if (pack(plan.rt2d_batch.n_tok)[2] == 1)
                            rg_top_shuf_draining <= True;
                    end
                    if (from_replay) begin
                        ooo_ag.ch_io_ack_beat();
                        w_replay_committed <= tagged Valid tuple2(is_data_tile, in_st);
                    end else begin
                        w_mode_data_accepted <= True;
                    end
                end

                // Case 2: Tag_EndToken stream close (WRITE_CLOSE_END)
                else if (plan.kind == WRITE_CLOSE_END) begin
                    Maybe#(Tuple2#(TaggedPage, FrameOffset)) tail_to_seal = close_tail_cand;

                    Bool need_vsc_seal = (plan.close_chunk || plan.seal_partial_page) && isValid(tail_to_seal);
                    if (!need_vsc_seal || vsc_link_ready) begin
                        rg_last_data_gid <= cm.id;
                        if (need_vsc_seal &&& tail_to_seal matches tagged Valid {.tpg, .tidx}) begin
                            vpd.close_open_tail(tpg, tidx);
                            vsc.portMode.link_or_seal_page(
                                tpg.page, tidx, tagged Invalid, True, True, rg_mode_cfg.evict_pri
                            );
                        end
                        if (plan.emit_token && norm_store_tok_q.notFull) begin
                            PMUTokenDescriptor td = plan.token_desc;
                            if (td.payload matches tagged Reference {.rb, .dl}) begin
                                Bit#(64) clean_rb = rb;
                                clean_rb[63:44]   = 0;
                                clean_rb[55:44]   = rg_chunk_head_qslot;
                                td.payload        = tagged Reference tuple2(clean_rb, dl);
                            end
                            norm_store_tok_q.enq(td);
                        end
                        if (plan.push_rt2d_batch && rg_rt_use_mem_stage) begin
                            rag.push_rt2d_batch(pack(plan.rt2d_batch));
                            w_rt2d_batch_enq.wset(plan.rt2d_batch.entries);
                        end
                        wag.commit_step(cm_bits, unpack(0), tagged Invalid);
                        rag.notify_stream_end_loc(rg_last_stored_slot);
                        rg_open_page        <= tagged Invalid;
                        rg_prev_tail        <= tagged Invalid;
                        rg_chunk_head_qslot <= 0;
                        w_accum_pg_idx_set.wset(tuple2(0, 0));

                        if (rg_rt_active) begin
                            pw_set_rt_eos.send();
                        end else begin
                            if (!rg_mode_cfg.passthrough)
                                pw_set_token_et.send();
                            if (!plan.emit_token)
                                pw_close_end_now.send();
                            if (rg_mode_cfg.shuffle_enabled
                                || (!plan.emit_token
                                    && (!isValid(rg_last_stored_slot)
                                        || rg_last_store_retired))) begin
                                pw_set_data_et.send();
                            end
                        end

                        if (from_replay) begin
                            ooo_ag.ch_io_ack_beat();
                            w_replay_committed <= tagged Valid tuple2(False, 0);
                        end else begin
                            w_mode_data_accepted <= True;
                        end
                    end
                end

                // Case 3: In-place Accumulator RMW / Drain / Accum2D MergeRows
                else if (plan.kind == WRITE_ACCUM_RMW || plan.kind == WRITE_ACCUM_DRAIN) begin
                    PageSlotId raw_slot = fromMaybe(unpack(0), plan.explicit_slot);
                    PageSlotId eff_slot = raw_slot;
                    Bool ring_ready     = True;
                    if (rg_rt_use_mem_stage) begin
                        Bit#(11) vpg = pack(raw_slot.page.vp);
                        UInt#(12) ring_dist = rg_rt2d_alloc_pg - rg_rt2d_free_pg;
                        UInt#(11) cur_alloc_low = unpack(pack(rg_rt2d_alloc_pg)[10:0]);
                        // RMW in Accum2D always hits an already-allocated page from strip 0
                        ring_ready = (ring_dist > 0) || (cur_alloc_low != raw_slot.page.vp);
                        eff_slot   = PageSlotId { page: rt2d_page_ring.sub(vpg), offset: raw_slot.offset };
                    end

                    if (ring_ready && vsc_wr_ready) begin
                        rg_last_data_gid <= cm.id;
                        vsc.portMode.write_slot(
                            eff_slot, pack(plan.stamped_tile), pack(plan.rmw_op),
                            False, False, rg_mode_cfg.evict_pri
                        );

                        // Successor cursor for non-2D accum RMW (collision-free ordinal page table, 0 coordinate/VP aliasing!)
                        Maybe#(PageSlotId) nxt_acc = tagged Invalid;
                        if (!rg_rt_use_mem_stage) begin
                            if (plan.kind == WRITE_ACCUM_DRAIN) begin
                                w_accum_pg_idx_set.wset(tuple2(0, 0));
                            end else begin
                                StopToken ar_cur  = fromMaybe(0, rg_mode_cfg.accum_rank);
                                Bool par_l2b_cur  = (fromMaybe(unpack(0), rg_mode_cfg.parallel_cfg).mode == Linear_To_Blocked);
                                StopToken eff_rk  = rg_par_active ? (par_l2b_cur ? 1 : 2) : pcNpSub(ar_cur);
                                StopEval  se_rmw  = processStopToken(in_st, eff_rk);
                                Bool      rew_p   = rg_par_active ? (in_st >= ar_cur - 1) : se_rmw.emit;

                                if (rg_mode_cfg.small_enabled || eff_slot.offset < 7) begin
                                    nxt_acc = tagged Valid PageSlotId {
                                        page: eff_slot.page, offset: eff_slot.offset + 1
                                    };
                                end else begin
                                    nxt_acc = tagged Valid PageSlotId {
                                        page: accum_seq_pg_rf.sub(rg_accum_rd_pg_idx), offset: 0
                                    };
                                end

                                if (rew_p) begin
                                    w_accum_pg_idx_set.wset(tuple2(rg_accum_wr_pg_idx, 0));
                                end else if (rg_par_active && se_rmw.emit) begin
                                    w_accum_pg_idx_set.wset(tuple2(rg_accum_wr_pg_idx, rg_accum_rd_pg_idx + 1));
                                end else if (!rg_mode_cfg.small_enabled && eff_slot.offset == 7) begin
                                    w_accum_pg_idx_set.wset(tuple2(rg_accum_wr_pg_idx, rg_accum_rd_pg_idx + 1));
                                end
                            end
                        end

                        if (plan.emit_token) begin
                            PMUTokenDescriptor td = plan.token_desc;
                            if (rg_par_active &&& td.payload matches tagged Reference {.rb, .dl}) begin
                                if (rb[60] == 1) begin
                                    rg_latched_par_hst <= unpack(rb[59:56]);
                                    rg_has_latched_hst <= True;
                                end
                                Bit#(64) clean_rb = rb;
                                clean_rb[63:44]   = 0;
                                clean_rb[55:44]   = tpl_2(row_head_rf.sub(0));
                                td.payload        = tagged Reference tuple2(clean_rb, dl);
                                par_store_tok_q.enq(td);
                            end else begin
                                if (td.payload matches tagged Reference {.rb, .dl}) begin
                                    Bit#(64) clean_rb = rb;
                                    clean_rb[63:44]   = 0;
                                    clean_rb[55:44]   = rg_accum_head_qslot;
                                    td.payload        = tagged Reference tuple2(clean_rb, dl);
                                end
                                norm_store_tok_q.enq(td);
                            end
                        end
                        if (plan.push_rt2d_batch && rg_rt_use_mem_stage) begin
                            rag.push_rt2d_batch(pack(plan.rt2d_batch));
                            w_rt2d_batch_enq.wset(plan.rt2d_batch.entries);
                        end

                        wag.commit_step(cm_bits, eff_slot, nxt_acc);
                        rg_last_stored_slot   <= tagged Valid eff_slot;
                        pw_new_store_now.send();

                        // Note: Tag_EndToken force-drain step 1 does NOT consume Tag_EndToken yet!
                        Bool consume_input = is_data_tile;
                        if (consume_input) begin
                            if (from_replay) begin
                                ooo_ag.ch_io_ack_beat();
                                w_replay_committed <= tagged Valid tuple2(True, in_st);
                            end else begin
                                w_mode_data_accepted <= True;
                            end
                        end
                    end
                end

                // Case 4: WRITE_APPEND_TILE (2D-RT, Shuffle, SmallPool, Passthrough, Parallel, Bufferize)
                else if (plan.kind == WRITE_APPEND_TILE) begin
                    // 4a. 2D RetileTranspose ring append
                    if (rg_rt_use_mem_stage) begin
                        PageSlotId v_slot = fromMaybe(unpack(0), plan.explicit_slot);
                        Bit#(11)   vpg    = pack(v_slot.page.vp);
                        Bool need_ring_alloc = (vpg == pack(rg_rt2d_alloc_pg)[10:0])
                                               && (v_slot.offset == 0 || rg_rt2d_alloc_pg == rg_rt2d_free_pg);
                        Bool ring_space_ok = (rg_rt2d_alloc_pg - rg_rt2d_free_pg) < 2048;
                        Bool alloc_ok = !need_ring_alloc || (ring_space_ok && vsc_alloc_ready);
                        PageHandle existing_pg = ring_pg_lu;
                        Bool wr_ok = vsc_wr_ready;

                        if (alloc_ok && wr_ok) begin
                            PageHandle use_pg = existing_pg;
                            if (need_ring_alloc) begin
                                PageHandle npg <- vsc.portMode.alloc_mode_page(plan.alloc_policy, rg_mode_cfg.evict_pri);
                                rt2d_page_ring.upd(vpg, npg);
                                rg_rt2d_alloc_pg <= rg_rt2d_alloc_pg + 1;
                                use_pg = npg;
                            end
                            PageSlotId real_slot = PageSlotId { page: use_pg, offset: v_slot.offset };
                            Bool pg_comp = (v_slot.offset == 7) || plan.push_rt2d_batch;
                            vsc.portMode.write_slot(
                                real_slot, pack(plan.stamped_tile), pack(plan.rmw_op),
                                pg_comp, False, rg_mode_cfg.evict_pri
                            );
                            if (plan.push_rt2d_batch) begin
                                rag.push_rt2d_batch(pack(plan.rt2d_batch));
                                w_rt2d_batch_enq.wset(plan.rt2d_batch.entries);
                            end
                            rg_last_data_gid <= cm.id;
                            wag.commit_step(cm_bits, real_slot, tagged Invalid);
                            if (from_replay) begin
                                ooo_ag.ch_io_ack_beat();
                                w_replay_committed <= tagged Valid tuple2(True, in_st);
                            end else begin
                                w_mode_data_accepted <= True;
                            end
                        end
                    end

                    // 4b. Shuffle append (per-bucket linked list + multi-hot fanout)
                    else if (rg_mode_cfg.shuffle_enabled) begin
                        Bit#(7) b7 = shuf_b7;
                        Bool has_prev = (rg_shuf_has_tail[b7] == 1) && !plan.record_row_head;
                        Tuple2#(TaggedPage, FrameOffset) prev_t = shuf_prev_lu;

                        Bool need_alloc = !isValid(plan.explicit_slot);
                        PageSlotId exp_s = raw_exp_slot;
                        Bool alloc_ok = !need_alloc || vsc_alloc_ready;
                        Bool link_ok  = !(need_alloc && has_prev) || vsc_link_ready;
                        Bool wr_ok    = vsc_wr_ready;

                        if (alloc_ok && link_ok && wr_ok) begin
                            TaggedPage cur_tpg = TaggedPage { page: exp_s.page, qslot: tpl_1(prev_t).qslot };
                            FrameOffset cur_off = exp_s.offset;
                            Maybe#(Tuple2#(TaggedPage, FrameOffset)) vpd_link = tagged Invalid;
                            if (need_alloc) begin
                                PageHandle npg   <- vsc.portMode.alloc_mode_page(plan.alloc_policy, rg_mode_cfg.evict_pri);
                                QSlotTicket nqs  <- vpd.init_page_gen(npg);
                                cur_tpg = TaggedPage { page: npg, qslot: nqs };
                                cur_off = 0;
                                if (has_prev) begin
                                    vpd_link = tagged Valid prev_t;
                                    vsc.portMode.link_or_seal_page(
                                        tpl_1(prev_t).page, tpl_2(prev_t),
                                        tagged Valid npg, False, False, rg_mode_cfg.evict_pri
                                    );
                                end
                            end

                            PageSlotId target_slot = PageSlotId { page: cur_tpg.page, offset: cur_off };
                            Bool pg_comp = (cur_off == 7) || plan.close_chunk || plan.seal_partial_page;
                            vpd.write_slot(cur_tpg, cur_off, plan.close_chunk, vpd_link);
                            vsc.portMode.write_slot(
                                target_slot, pack(plan.stamped_tile), pack(plan.rmw_op),
                                pg_comp, plan.close_chunk, rg_mode_cfg.evict_pri
                            );

                            if (plan.record_row_head) begin
                                row_head_rf.upd(plan.row_or_bucket_idx, tuple2(target_slot, cur_tpg.qslot));
                            end
                            shuf_prev_tail_rf.upd(b7, tuple2(cur_tpg, cur_off));
                            Bit#(128) one128 = 1;
                            Bit#(128) bbit   = one128 << b7;

                            RT2DBatchDesc sbd = plan.rt2d_batch;
                            sbd.base_page     = target_slot.page;
                            sbd.entries       = zeroExtend(unpack(target_slot.offset));
                            rag.push_rt2d_batch(pack(sbd));

                            Bool reg_close = (pack(sbd.n_tok)[2] == 1);
                            if (reg_close) begin
                                rg_shuf_has_tail     <= 0;
                                rg_top_shuf_mask     <= rg_top_shuf_mask | bbit;
                                rg_top_shuf_draining <= True;
                            end else begin
                                rg_shuf_has_tail <= rg_shuf_has_tail | bbit;
                                rg_top_shuf_mask <= rg_top_shuf_mask | bbit;
                            end

                            rg_last_data_gid      <= cm.id;
                            rg_last_stored_slot   <= tagged Valid target_slot;
                            pw_new_store_now.send();
                            wag.commit_step(cm_bits, target_slot, tagged Invalid);

                            // Multi-hot fanout only accepts data_in once the final bucket commits!
                            if (!plan.switch_bucket) begin
                                if (from_replay) begin
                                    ooo_ag.ch_io_ack_beat();
                                    w_replay_committed <= tagged Valid tuple2(True, in_st);
                                end else begin
                                    w_mode_data_accepted <= True;
                                end
                            end
                        end
                    end

                    // 4c. Core Linked Append (Bufferize, Release-on-ET, SmallPool, Passthrough, Parallel, Accum Fill)
                    else begin
                        Bool use_pool   = rg_mode_cfg.small_enabled && rg_small_ready;
                        Bool have_open  = isValid(rg_open_page);
                        TaggedPage  open_tpg = open_tpg_lu;
                        FrameOffset open_off = open_off_lu;
                        UInt#(16) small_live_now = rg_small_live_cnt - (pw_cap_pool_final_rd ? 1 : 0);
                        Bool small_slot_ok = small_live_now < rg_mode_cfg.small_slots;
                        Bool alloc_ok   = have_open
                            ? True
                            : (use_pool ? (small_slot_ok && small_pool_q.notEmpty) : vsc_alloc_ready);
                        Bool link_ok    = (have_open || !isValid(rg_prev_tail)) ? True : vsc_link_ready;
                        Bool wr_ok      = vsc_wr_ready;

                        if (alloc_ok && link_ok && wr_ok) begin
                            Bool track_accum_seq = isValid(rg_mode_cfg.accum_rank) && !rg_mode_cfg.small_enabled;
                            Bool has_prev_link   = isValid(rg_prev_tail);
                            TaggedPage  cur_tpg  = open_tpg;
                            FrameOffset cur_off  = open_off;
                            Maybe#(Tuple2#(TaggedPage, FrameOffset)) vpd_link = tagged Invalid;

                            if (!have_open) begin
                                PageHandle npg = ?;
                                if (use_pool) begin
                                    npg = small_pool_q.first;
                                    small_pool_q.deq();
                                    pw_small_chunk_alloc.send();
                                end else begin
                                    PageHandle apg <- vsc.portMode.alloc_mode_page(plan.alloc_policy, rg_mode_cfg.evict_pri);
                                    npg = apg;
                                end
                                QSlotTicket nqs <- vpd.init_page_gen(npg);
                                cur_tpg = TaggedPage { page: npg, qslot: nqs };
                                cur_off = 0;
                                if (rg_prev_tail matches tagged Valid {.pt_tpg, .pt_idx}) begin
                                    vpd_link = tagged Valid tuple2(pt_tpg, pt_idx);
                                    if (track_accum_seq)
                                        accum_seq_pg_rf.upd(rg_accum_wr_pg_idx, npg);
                                    vsc.portMode.link_or_seal_page(
                                        pt_tpg.page, pt_idx,
                                        tagged Valid npg, False, False, rg_mode_cfg.evict_pri
                                    );
                                end
                                if (rg_mode_cfg.passthrough && !isValid(rg_prev_tail)) begin
                                    rag.notify_passthrough_head(npg, cur_tpg.qslot);
                                    w_probe_pt_head.wset(tuple2(npg, cur_tpg.qslot));
                                end
                            end

                            Bool first_tile_of_chunk = !have_open && !isValid(rg_prev_tail);
                            QSlotTicket eff_chunk_qslot = first_tile_of_chunk ? cur_tpg.qslot : rg_chunk_head_qslot;

                            PageSlotId target_slot = PageSlotId { page: cur_tpg.page, offset: cur_off };
                            Bool page_full = (cur_off == 7);
                            Bool pg_comp   = page_full || plan.close_chunk || plan.seal_partial_page;

                            vpd.write_slot(cur_tpg, cur_off, plan.close_chunk, vpd_link);
                            vsc.portMode.write_slot(
                                target_slot, pack(plan.stamped_tile), pack(plan.rmw_op),
                                pg_comp, plan.close_chunk, rg_mode_cfg.evict_pri
                            );

                            if (plan.record_row_head) begin
                                PageHandle h_pg = isValid(rg_prev_tail) || have_open
                                    ? (plan.token_desc.payload matches tagged Reference {.rb_h, .*}
                                        ? unpack(truncate(rb_h)) : cur_tpg.page)
                                    : cur_tpg.page;
                                PageHandle rec_pg = first_tile_of_chunk ? cur_tpg.page : h_pg;
                                row_head_rf.upd(
                                    plan.row_or_bucket_idx,
                                    tuple2(PageSlotId { page: rec_pg, offset: 0 }, eff_chunk_qslot)
                                );
                            end

                            if (isValid(rg_mode_cfg.accum_rank) && plan.close_chunk && !plan.emit_token) begin
                                rg_accum_head_qslot <= eff_chunk_qslot;
                            end

                            if (plan.emit_token) begin
                                PMUTokenDescriptor td = plan.token_desc;
                                if (td.payload matches tagged Reference {.rb, .dl}) begin
                                    if (rg_par_active && rb[60] == 1) begin
                                        rg_latched_par_hst <= unpack(rb[59:56]);
                                        rg_has_latched_hst <= True;
                                    end
                                    Bit#(64) clean_rb = rb;
                                    clean_rb[63:44]   = 0;
                                    if (first_tile_of_chunk && (!rg_par_active || plan.row_or_bucket_idx == 0)) begin
                                        clean_rb = zeroExtend(pack(cur_tpg.page));
                                    end
                                    QSlotTicket tok_qs = rg_par_active
                                        ? ((first_tile_of_chunk && plan.row_or_bucket_idx == 0)
                                            ? eff_chunk_qslot : tpl_2(row_head_rf.sub(0)))
                                        : eff_chunk_qslot;
                                    clean_rb[55:44] = tok_qs;
                                    td.payload = tagged Reference tuple2(clean_rb, dl);
                                end
                                if (rg_par_active) par_store_tok_q.enq(td);
                                else               norm_store_tok_q.enq(td);
                            end

                            // Update open page / prev_tail / chunk head qslot for next tile
                            if (plan.close_chunk) begin
                                rg_open_page        <= tagged Invalid;
                                rg_prev_tail        <= tagged Invalid;
                                rg_chunk_head_qslot <= 0;
                            end else if (page_full) begin
                                rg_open_page <= tagged Invalid;
                                rg_prev_tail <= tagged Valid tuple2(cur_tpg, cur_off);
                                if (first_tile_of_chunk)
                                    rg_chunk_head_qslot <= cur_tpg.qslot;
                            end else begin
                                rg_open_page <= tagged Valid tuple3(cur_tpg, cur_off + 1, True);
                                rg_prev_tail <= tagged Valid tuple2(cur_tpg, cur_off);
                                if (first_tile_of_chunk)
                                    rg_chunk_head_qslot <= cur_tpg.qslot;
                            end

                            if (track_accum_seq) begin
                                if (plan.emit_token) begin
                                    w_accum_pg_idx_set.wset(tuple2(0, 0));
                                end else if (!have_open && has_prev_link) begin
                                    Bit#(13) step_w = plan.close_chunk ? 2 : 1;
                                    w_accum_pg_idx_set.wset(tuple2(rg_accum_wr_pg_idx + step_w, 0));
                                end else if (plan.close_chunk) begin
                                    w_accum_pg_idx_set.wset(tuple2(rg_accum_wr_pg_idx + 1, 0));
                                end
                            end

                            rg_last_data_gid      <= cm.id;
                            rg_last_stored_slot   <= tagged Valid target_slot;
                            pw_new_store_now.send();
                            wag.commit_step(cm_bits, target_slot, tagged Invalid);

                            if (from_replay) begin
                                ooo_ag.ch_io_ack_beat();
                                w_replay_committed <= tagged Valid tuple2(True, in_st);
                            end else begin
                                w_mode_data_accepted <= True;
                            end
                        end
                    end
                end
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // 9. Token Input Acceptance (Ref tokens, Shuffle masks, and Tag_EndToken)
    // ------------------------------------------------------------------------
    rule mode_token_in_step (!any_cfg_wire && !cfg_setup_busy && rg_mode_cfg.active
                             && isValid(w_token_in_offer.wget));
        ChannelMessageBits tbits = fromMaybe(0, w_token_in_offer.wget);
        ChannelMessage cm = unpack(tbits);
        if (cm.body matches tagged Tag_EndToken) begin
            rag.accept_token_end();
            pw_set_tok_closed.send();
            w_token_in_accepted <= True;
        end else if (rg_mode_cfg.shuffle_enabled) begin
            if (!rg_top_shuf_draining && wag.wants_shuffle_mask()
                &&& cm.body matches tagged Tag_Data {.d, .st_v, .*}
                &&& d matches tagged Tag_Tile .mask_tile) begin
                Bit#(128) lmask = truncate(mask_tile >> rg_mode_cfg.shuffle_index_offset);
                wag.accept_shuffle_mask(lmask, st_v);
                w_token_in_accepted <= True;
            end
        end else if (!rg_mode_cfg.passthrough && !rg_rt_active) begin
            if (!wag.accum_reducing() && rag.can_accept_token()
                &&& compactPMUToken(tbits) matches tagged Valid .td_in) begin
                PMUTokenDescriptor td = td_in;
                if (rg_par_active && rg_has_latched_hst
                    &&& td.payload matches tagged Reference {.rb, .dl}) begin
                    Bit#(1)  b_one  = 1;
                    Bit#(5)  hst5   = { b_one, pack(rg_latched_par_hst) };
                    Bit#(64) mod_rb = rb;
                    mod_rb[60:56]   = hst5;
                    td.payload      = tagged Reference tuple2(mod_rb, dl);
                end
                rag.accept_token(pack(td));
                if (is_ord_seq_probe &&& td.payload matches tagged Reference {.rb_p, .*}) begin
                    QSlotTicket tqs = rb_p[55:44];
                    Bit#(64) crb_p  = rb_p;
                    crb_p[63:44]    = 0;
                    PageHandle tpg  = unpack(truncate(crb_p));
                    w_probe_tok_in.wset(tuple2(tpg, tqs));
                end
                pw_self_tok_rcvd.send();
                w_token_in_accepted <= True;
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // 10. Stage-3 RetileTranspose Feeding (when ROB drains into rt32)
    // ------------------------------------------------------------------------
    Bool rob_head_is_zero = (rg_rob_zero_mask[rg_rob_head] == 1);
    Bool rob_head_ready   = (rg_rob_cnt > 0)
                            && (rob_head_is_zero || vsc.portMode.mode_resp_valid(rg_rob_head));
    PMUTaggedTile vsc_rob_head_tile = unpack(vsc.portMode.mode_resp_peek(rg_rob_head));

    function PMUTaggedTile reconstructRobTile(ModeRobMeta meta, Bool is_zero);
        PMUTaggedTile tt = is_zero ? unpack(0) : vsc_rob_head_tile;
        if (meta.use_st_override)
            tt.st = meta.out_st_override;
        if (meta.use_tst_override)
            tt.t_st = meta.out_tst_override;
        else if (!meta.par_read)
            tt.t_st = pcDrainTileSt(rg_mode_cfg.token_promotes_t_st, meta.promote_tst, rg_mode_cfg.rank, meta.token_rel_st, tt.t_st);
        return tt;
    endfunction

    ModeRobMeta rob_head_meta = rob_meta_rf.sub(rg_rob_head);

    rule feed_rt32_from_rob (rg_rt_active && rob_head_ready && rg_retire_cnt < 4
                             && (rob_head_meta.pt_resolve || rt32.can_accept_beat()));
        ModeRobMeta meta = rob_head_meta;
        if (meta.pt_resolve) begin
            pw_rob_deq.send();
            w_retire_enq.wset(TopRetireItem {
                entry: ModeRetireEntry {
                    page: meta.slot.page,
                    qslot: meta.qslot,
                    free_vp: meta.free_vp,
                    head_idx: 1, // bit0 marks pt_resolve explicit VSC free needed
                    matrix_done: False,
                    shuffle_bucket_done: False,
                    is_et_last: meta.is_et_last
                },
                slot: meta.slot,
                check_slot_last: False,
                is_par_last: False,
                rt2d_batch_done: False
            });
        end else begin
            PMUTaggedTile tt = reconstructRobTile(meta, rob_head_is_zero);
            rt32.put_beat(pack(VTMStreamBeat {
                ptt: tt,
                stream_id: rg_last_data_gid,
                blk_len: meta.rt_blk_len,
                split2d_row: meta.rt_split2d_row,
                t_last: meta.rt_t_last,
                batch_last: meta.rt_batch_last,
                rep_last: meta.rt_rep_last,
                is_eos: False
            }));
            if (!rob_head_is_zero)
                vsc.portMode.mode_resp_ack(rg_rob_head);
            pw_rob_deq.send();
            w_retire_enq.wset(TopRetireItem {
                entry: ModeRetireEntry {
                    page: meta.slot.page,
                    qslot: meta.qslot,
                    free_vp: !rg_rt_use_mem_stage && meta.free_vp,
                    head_idx: 0,
                    matrix_done: False,
                    shuffle_bucket_done: False,
                    is_et_last: False
                },
                slot: meta.slot,
                check_slot_last: False,
                is_par_last: False,
                rt2d_batch_done: rg_rt_use_mem_stage && meta.free_vp
            });
        end
    endrule

    rule feed_rt32_trailing_eos (rg_rt_active && rg_rt_eos_pending
                                 && rg_rob_cnt == 0 && rg_retire_cnt == 0
                                 && (!rg_rt_use_mem_stage || rg_rt2d_batch_cnt == 0)
                                 && rt32.can_accept_beat());
        rt32.put_beat(pack(VTMStreamBeat {
            ptt: unpack(0),
            stream_id: rg_last_data_gid,
            blk_len: 0,
            split2d_row: 0,
            t_last: False,
            batch_last: False,
            rep_last: False,
            is_eos: True
        }));
        pw_clr_rt_eos.send();
    endrule

    // ------------------------------------------------------------------------
    // 11. Output Presentation & Ack Rules (data_out, fifo_data_out, token_out)
    // ------------------------------------------------------------------------
    rule prepare_fifo_data_out (!ooo_ag.fifo_replay_active() && ooo_ag.ch_io_has_beat());
        match {.io_gid, .io_is_end, .io_tt_bits} = ooo_ag.ch_io_peek_beat();
        PMUTaggedTile io_tt = unpack(io_tt_bits);
        ChannelMessage io_cm = ChannelMessage {
            id: io_gid,
            body: io_is_end
                ? tagged Tag_EndToken
                : tagged Tag_Data tuple3(tagged Tag_Tile io_tt.t, io_tt.st, io_tt.t_st)
        };
        w_presented_fifo_out <= tagged Valid pack(io_cm);
    endrule

    rule commit_fifo_data_out_ack (!ooo_ag.fifo_replay_active()
                                   && (pw_fifo_out_ack || (!rg_mode_cfg.active && !rg_ever_configured && pw_data_out_ack)));
        ooo_ag.ch_io_ack_beat();
    endrule

    Bool has_data_out_cand = (!rg_mode_cfg.active)
        ? (!rg_ever_configured && !ooo_ag.fifo_replay_active() && ooo_ag.ch_io_has_beat())
        : (rg_rt_active
            ? rt32.has_output()
            : ((rob_head_ready && rg_retire_cnt < 4)
               || (rg_rob_cnt == 0 && rg_retire_cnt == 0 && rg_data_et_pending
                   && (!rg_mode_cfg.shuffle_enabled || !rg_token_et_pending))));

    rule prepare_mode_data_out (has_data_out_cand);
        if (!rg_mode_cfg.active) begin
            // Standalone PMUFifoContextsTest fallback when Mode has never been configured
            if (!rg_ever_configured && !ooo_ag.fifo_replay_active() && ooo_ag.ch_io_has_beat()) begin
                match {.io_gid, .io_is_end, .io_tt_bits} = ooo_ag.ch_io_peek_beat();
                PMUTaggedTile io_tt = unpack(io_tt_bits);
                ChannelMessage io_cm = ChannelMessage {
                    id: io_gid,
                    body: io_is_end
                        ? tagged Tag_EndToken
                        : tagged Tag_Data tuple3(tagged Tag_Tile io_tt.t, io_tt.st, io_tt.t_st)
                };
                w_presented_data_out <= tagged Valid pack(io_cm);
                w_data_out_kind      <= 4;
            end
        end else if (rg_rt_active) begin
            if (rt32.has_output()) begin
                w_presented_data_out <= tagged Valid rt32.peek_output();
                w_data_out_kind      <= 3;
            end
        end else if (rob_head_ready && rg_retire_cnt < 4) begin
            ModeRobMeta meta = rob_meta_rf.sub(rg_rob_head);
            if (meta.pt_resolve) begin
                pw_auto_retire_pt_res.send();
            end else begin
                PMUTaggedTile tt = reconstructRobTile(meta, rob_head_is_zero);
                ChannelMessage out_cm = ChannelMessage {
                    id: gid0,
                    body: tagged Tag_Data tuple3(tagged Tag_Tile tt.t, tt.st, tt.t_st)
                };
                w_presented_data_out <= tagged Valid pack(out_cm);
                w_data_out_kind      <= 1;
            end
        end else if (rg_rob_cnt == 0 && rg_retire_cnt == 0 && rg_data_et_pending
                     && (!rg_mode_cfg.shuffle_enabled || !rg_token_et_pending)) begin
            ChannelMessage et_cm = ChannelMessage { id: gid0, body: tagged Tag_EndToken };
            w_presented_data_out <= tagged Valid pack(et_cm);
            w_data_out_kind      <= 2;
        end
    endrule

    rule commit_rt32_data_out_ack (rg_mode_cfg.active && rg_rt_active && pw_data_out_ack);
        rt32.ack_output();
    endrule

    rule commit_mode_data_out_ack (rg_mode_cfg.active && !rg_rt_active && (pw_data_out_ack || pw_auto_retire_pt_res));
        if (pw_auto_retire_pt_res) begin
            ModeRobMeta meta = rob_meta_rf.sub(rg_rob_head);
            pw_rob_deq.send();
            w_retire_enq.wset(TopRetireItem {
                entry: ModeRetireEntry {
                    page: meta.slot.page,
                    qslot: meta.qslot,
                    free_vp: meta.free_vp,
                    head_idx: 1, // bit0=1 -> pt_resolve needs explicit free_mode_page
                    matrix_done: False,
                    shuffle_bucket_done: False,
                    is_et_last: meta.is_et_last
                },
                slot: meta.slot,
                check_slot_last: !meta.par_read && meta.free_vp,
                is_par_last: False,
                rt2d_batch_done: False
            });
        end else if (w_data_out_kind == 1) begin
            ModeRobMeta meta = rob_meta_rf.sub(rg_rob_head);
            if (!rob_head_is_zero)
                vsc.portMode.mode_resp_ack(rg_rob_head);
            pw_rob_deq.send();
            w_retire_enq.wset(TopRetireItem {
                entry: ModeRetireEntry {
                    page: meta.slot.page,
                    qslot: meta.qslot,
                    free_vp: meta.free_vp,
                    head_idx: meta.head_idx,
                    matrix_done: meta.matrix_done,
                    shuffle_bucket_done: meta.shuffle_bucket_done,
                    is_et_last: meta.par_read
                        ? (meta.matrix_done && wag.data_stream_closed())
                        : meta.is_et_last
                },
                slot: meta.slot,
                check_slot_last: !meta.par_read && meta.free_vp,
                is_par_last: meta.par_read && meta.matrix_done,
                rt2d_batch_done: False
            });
        end else if (w_data_out_kind == 2) begin
            pw_clr_data_et.send();
        end
    endrule

    // Drain payload-free retire_rf (GH #18 decoupled retirement)
    rule drain_retire_q (!rg_small_releasing && rg_retire_cnt != 0);
        TopRetireItem item = retire_rf.sub(rg_retire_head);
        ModeRetireEntry ret = item.entry;
        pw_retire_deq.send();

        if (item.rt2d_batch_done && rg_rt2d_batch_cnt != 0) begin
            rg_rt2d_rd_vaddr <= rg_rt2d_rd_vaddr + truncate(rt2d_batch_ent_rf.sub(rg_rt2d_batch_head));
            pw_rt2d_batch_deq.send();
        end

        if (ret.free_vp) begin
            w_fw_retired_pg.wset(ret.page);
            if (rg_small_ready) begin
                if (small_pool_q.notFull)
                    small_pool_q.enq(ret.page);
                if (!rg_small_collapses)
                    pw_cap_pool_final_rd.send();
                vpd.notify_page_retired(ret.page, ret.qslot);
            end else begin
                // For pt_resolve (head_idx == 1 in passthrough/rt1d), VSC had no issue_mode_read
                if ((rg_mode_cfg.passthrough || rg_rt_active) && ret.head_idx == 1) begin
                    vsc.portMode.free_mode_page(ret.page);
                end
                vpd.notify_page_retired(ret.page, ret.qslot);
            end
        end

        if (ret.matrix_done && rg_par_active && !rg_mode_cfg.shuffle_enabled) begin
            rag.on_retire(pack(ret));
            wag.accept_shuffle_mask(0, 0);
            pw_cap_mat_retired.send();
            pw_par_gate_reset.send();
            rg_has_latched_hst <= False;
        end else if (ret.shuffle_bucket_done && rg_mode_cfg.shuffle_enabled) begin
            rag.on_retire(pack(ret));
            Bit#(128) one128 = 1;
            Bit#(128) rem = rg_top_shuf_mask & ~(one128 << ret.head_idx[6:0]);
            rg_top_shuf_mask <= rem;
            if (rem == 0)
                rg_top_shuf_draining <= False;
        end

        Bool still_last_stored = item.is_par_last
            || (item.check_slot_last && !pw_new_store_now
                && (rg_last_stored_slot == tagged Valid item.slot));
        if (still_last_stored) begin
            pw_last_retired_now.send();
        end

        if (ret.is_et_last
            || (still_last_stored && (wag.data_stream_closed() || pw_close_end_now))) begin
            pw_set_data_et.send();
        end
    endrule

    // Token Output Presentation & Ack
    Bool par_accum_mode = rg_par_active && isValid(rg_mode_cfg.accum_rank);
    Bool par_store_visible = par_store_tok_q.notEmpty
                             && (!rg_par_mg_inflight && rag.can_accept_token() && !rg_self_tok_in_loop);
    Bool tok_stream_quiet = !wag.accum_reducing()
                            && !(rg_par_active && wag.par_matrix_buffered())
                            && !(rg_mode_cfg.shuffle_enabled && rg_top_shuf_draining);

    rule prepare_mode_token_out (rg_mode_cfg.active
                                 && (isValid(rag.pending_self_token())
                                     || norm_store_tok_q.notEmpty
                                     || par_store_tok_q.notEmpty
                                     || rg_token_et_pending));
        if (rg_mode_cfg.shuffle_enabled) begin
            if (rag.pending_self_token() matches tagged Valid .sbits) begin
                w_presented_tok_out <= tagged Valid expandPMUToken(unpack(sbits));
                w_tok_out_kind      <= 1;
            end else if (!rg_top_shuf_draining && rg_token_et_pending) begin
                ChannelMessage et_cm = ChannelMessage { id: gid0, body: tagged Tag_EndToken };
                w_presented_tok_out <= tagged Valid pack(et_cm);
                w_tok_out_kind      <= 4;
            end
        end else if (rg_par_active) begin
            if (rag.pending_self_token() matches tagged Valid .sbits) begin
                w_presented_tok_out <= tagged Valid expandPMUToken(unpack(sbits));
                w_tok_out_kind      <= 1;
            end else if (par_store_visible) begin
                w_presented_tok_out <= tagged Valid expandPMUToken(par_store_tok_q.first);
                w_tok_out_kind      <= 3;
            end else if (!par_store_tok_q.notEmpty && rg_token_et_pending && tok_stream_quiet) begin
                ChannelMessage et_cm = ChannelMessage { id: gid0, body: tagged Tag_EndToken };
                w_presented_tok_out <= tagged Valid pack(et_cm);
                w_tok_out_kind      <= 4;
            end
        end else begin
            if (norm_store_tok_q.notEmpty) begin
                w_presented_tok_out <= tagged Valid expandPMUToken(norm_store_tok_q.first);
                w_tok_out_kind      <= 2;
            end else if (rg_token_et_pending && tok_stream_quiet) begin
                ChannelMessage et_cm = ChannelMessage { id: gid0, body: tagged Tag_EndToken };
                w_presented_tok_out <= tagged Valid pack(et_cm);
                w_tok_out_kind      <= 4;
            end
        end
    endrule

    rule commit_mode_token_out_ack (pw_tok_out_ack);
        if (w_tok_out_kind == 1) begin
            rag.ack_self_token();
            if (rg_par_active)
                pw_self_tok_acked.send();
        end else if (w_tok_out_kind == 2) begin
            norm_store_tok_q.deq();
        end else if (w_tok_out_kind == 3) begin
            par_store_tok_q.deq();
            if (!par_accum_mode) begin
                pw_par_mg_launched.send();
            end
        end else if (w_tok_out_kind == 4) begin
            pw_clr_token_et.send();
        end
    endrule

    // ------------------------------------------------------------------------
    // 12. Exported MemoryBackendIfc / BSV_PMU_IFC Methods
    // ------------------------------------------------------------------------
`ifdef RTL_FREEZE
    interface memory_masters = ?;
    method Bool memory_pending() = !mode_drained;
    method Bool memory_error()   = False;
`else
    method Bool fifo_replay_active() = ooo_ag.fifo_replay_active();
    method Maybe#(Tuple2#(Bool, StopToken)) fifo_replay_meta();
        if (ooo_ag.fifo_replay_active() && ooo_ag.ch_io_has_beat()) begin
            match {.*, .is_end, .tt_bits} = ooo_ag.ch_io_peek_beat();
            PMUTaggedTile tt = unpack(tt_bits);
            return tagged Valid tuple2(!is_end, is_end ? 0 : tt.st);
        end else begin
            return tagged Invalid;
        end
    endmethod
    method Action fifo_replay_allow(Bool allowed);
        w_replay_allowed <= allowed;
    endmethod
    method Bool fifo_replay_accepted() = isValid(w_replay_committed);
    method Maybe#(Tuple2#(Bool, StopToken)) fifo_replay_commit() = w_replay_committed;

    interface PMUFifoContextIfc fifo_context = ooo_ag.fifo_context;

    interface RecvCommit fifo_data_in;
        method Action datain(ChannelMessageBits bits);
            w_dedicated_fifo_in.wset(bits);
        endmethod
        method Bool accept() = w_ded_fifo_accepted;
    endinterface

    interface SendCommit fifo_data_out;
        method Maybe#(ChannelMessageBits) dataout() = w_presented_fifo_out;
        method Action ack() = pw_fifo_out_ack.send();
    endinterface
`endif

    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits);
            if (rg_mode_cfg.active || isValid(ooo_ag.fifo_context.input_owner())) begin
                ChannelMessage cm = unpack(bits);
                if (ooo_ag.fifo_context.input_owner() matches tagged Valid .f_sid
                    &&& cm.id.sid == f_sid
                    &&& !isValid(w_dedicated_fifo_in.wget)) begin
                    w_legacy_fifo_in.wset(bits);
                end else begin
                    w_ext_mode_data_in.wset(bits);
                end
            end
        endmethod
        method Bool accept() = w_leg_fifo_accepted || w_mode_data_accepted;
    endinterface

    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits);
            if (rg_mode_cfg.active)
                w_token_in_offer.wset(bits);
        endmethod
        method Bool accept() = w_token_in_accepted;
    endinterface

    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout() = w_presented_data_out;
        method Action ack() = pw_data_out_ack.send();
    endinterface

    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout() = w_presented_tok_out;
        method Action ack() = pw_tok_out_ack.send();
    endinterface

    interface out_req_space = mesh_rtr.out_req_space;
    interface out_rsp_space = mesh_rtr.out_rsp_space;
    interface out_dealloc   = mesh_rtr.out_dealloc;
    interface out_upd       = mesh_rtr.out_upd;
    interface out_accum_ack = mesh_rtr.out_accum_ack;
    interface out_req_data  = mesh_rtr.out_req_data;

    interface in_req_space  = mesh_rtr.in_req_space;
    interface in_rsp_space  = mesh_rtr.in_rsp_space;
    interface in_dealloc    = mesh_rtr.in_dealloc;
    interface in_upd        = mesh_rtr.in_upd;
    interface in_accum_ack  = mesh_rtr.in_accum_ack;
    interface in_req_data   = mesh_rtr.in_req_data;

    interface noc_out       = mesh_rtr.noc_out;
    interface noc_in        = mesh_rtr.noc_in;

    method Action reconfigure(
            Maybe#(StopToken) new_rank,
            Maybe#(UInt#(8)) new_evict_priority,
            Maybe#(StopToken) new_accum_rank,
            UInt#(16) internal_repeat,
            StopToken repeat_rank_in,
            Bool repeat_promotes_in,
            Maybe#(ParallelConfig) parallel_cfg,
            Bool accum_reduces_t_st_level,
            Bool token_promotes_t_st_level,
            Bool passthrough_in) if (mode_drained);
        w_cfg_reconf.wset(PendBaseCfg {
            new_rank: new_rank,
            new_evict_priority: new_evict_priority,
            new_accum_rank: new_accum_rank,
            internal_repeat: internal_repeat,
            repeat_rank_in: repeat_rank_in,
            repeat_promotes_in: repeat_promotes_in,
            parallel_cfg: parallel_cfg,
            accum_reduces_t_st: accum_reduces_t_st_level,
            token_promotes_t_st: token_promotes_t_st_level,
            passthrough_in: passthrough_in
        });
    endmethod

    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length) if (mode_drained);
        w_cfg_small.wset(PendSmallCfg {
            enabled: enabled,
            slots: truncate(slots),
            repeats: repeats,
            length: length
        });
    endmethod

`ifndef RTL_FREEZE
    method Action configure_retile_transpose(Maybe#(RetileTransposeConfig) cfg) if (mode_drained);
        w_cfg_rt.wset(cfg);
    endmethod
`endif

    method Action set_default();
        noAction;
    endmethod

    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset) if (mode_drained);
        w_cfg_shuf.wset(tuple3(logical_rank, num_buckets, index_offset));
    endmethod

    method UInt#(32) capacity_chunks_retired() =
        (pw_cap_final_read ? 1 : 0) + (pw_cap_pool_final_rd ? 1 : 0) + zeroExtend(w_rem_chunk_refunds);

    method Bool capacity_final_read() = pw_cap_final_read;

    method UInt#(2) capacity_parallel_tiles_read() =
        (pw_cap_par_issue ? 1 : 0) + w_rem_par_refunds;

    method Bool capacity_pool_active() = rg_small_ready;
    method Bool capacity_matrix_retired() = pw_cap_mat_retired;
    method Bool capacity_parallel() = rg_par_active;
    method Bool config_busy() = !bank_init_done || cfg_setup_busy || !rt32.stage_empty();

    method Bool is_active() =
        cfg_setup_busy || w_mode_data_accepted || w_leg_fifo_accepted
        || w_ded_fifo_accepted || w_token_in_accepted
        || isValid(w_presented_data_out) || isValid(w_presented_tok_out);

    method Action print_stats() = bank_srv.print_bank_stats();

    method Bool has_remote_output() = mesh_rtr.has_remote_output();

    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
        w_set_ooo_origin.wset(tuple2(x, y));
        bank_srv.set_spill_origin(x, y, cross_dirs);
        mesh_rtr.set_spill_origin(x, y, cross_dirs);
        vsc.set_spill_origin(x, y, cross_dirs);
    endmethod

    method Bool offchip_read_credit_wanted()  = bank_srv.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = bank_srv.offchip_write_credit_wanted();

    method Action offchip_read_credit_grant(Bool g);
        w_oc_rd_grant <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        w_oc_wr_grant <= g;
    endmethod

endmodule

endpackage
