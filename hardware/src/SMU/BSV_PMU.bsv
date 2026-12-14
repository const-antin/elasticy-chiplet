`ifdef RTL_FREEZE
package BSV_PMU;

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import Connectable::*;
import CommitIfc::*;
import RegFile::*;
import BRAM::*;
import DirectBRAM2Port::*;
import ConfigReg::*;
import Parameters::*;
`ifdef RTL_FREEZE
import FreezeAXI::*;
import FreezePMUMemory::*;
`endif
import Types::*;
import PMUTypes::*;
import PMUFreeList::*;
import VPFreeList::*;
import Configs::*;

`include "DebugFlags.bsv"

`define PMU_L1(args) if (`DEBUG_PMU_L1 != 0) $display args
`define PMU_L2(args) if (`DEBUG_PMU_L2 != 0) $display args

interface BSV_PMU_IFC;
`ifdef RTL_FREEZE
    interface Vector#(4, FreezeAXIMaster) memory_masters;
    method Bool memory_pending();
    method Bool memory_error();
`endif
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits))      out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  out_req_data;

    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits))      in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  in_req_data;

    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;

    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority, Maybe#(StopToken) new_accum_rank, UInt#(16) internal_repeat, StopToken repeat_rank_in, Bool repeat_promotes_in, Maybe#(ParallelConfig) parallel_cfg, Bool accum_reduces_t_st_level, Bool token_promotes_t_st_level, Bool passthrough_in);
    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length);
    method Action set_default();
    // Select shuffle after ordinary reconfigure has installed the physical rank.
    // token_in carries global multihot masks; token_out emits local one-hot
    // bucket masks. Local bucket b represents global index index_offset + b.
    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset);
    // Ordinary ownership ends at the final deallocating storage read, and
    // parallel accumulation at matrix retirement. Passthrough holds none. Page
    // frees may still be queued or in transit to a neighbour afterwards.
    method UInt#(32) capacity_chunks_retired();
    // Same-cycle view of an ordinary stream's final local storage read.
    method Bool capacity_final_read();
    // Parallel (retile) tiles leaving storage on their final read this cycle.
    method UInt#(2) capacity_parallel_tiles_read();
    method Bool capacity_pool_active();
    method Bool capacity_matrix_retired();
    method Bool capacity_parallel();
    method Bool is_active();
    method Action print_stats();
    // Non-consuming status for local-only integrations.
    method Bool has_remote_output();
    // Chip-wide spill coordinates: one model per DAM node class, so the node's
    // neighbor-grid origin and cross-node neighbours arrive at relocation.
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);

endinterface

// A hosted page receives frame stores in order. Track committed payloads
// separately from chain completion: bounded release-on-End reads may finish
// at an interior frame before a successor or EOS store arrives.
typedef struct {
    Maybe#(PMUFrameId) last_committed;
    Bool complete;
} HostedPageProgress deriving (Bits, Eq, FShow);

typedef 2 FIFO_CAP;

typedef TMul#(OFFCHIP_SETS, OFFCHIP_FRPS) OC_TOTAL_ENTRIES;
typedef TLog#(OC_TOTAL_ENTRIES) OC_ADDR_W;

typedef TMul#(SETS, FRAMES_PER_SET) ON_TOTAL_ENTRIES;
typedef TLog#(ON_TOTAL_ENTRIES) ON_ADDR_W;
// Includes the page-count sentinel after filling every on-chip set.
// A performance preference only: allow two page times plus pipeline startup
// for a prior result to reclaim SRAM, then permit off-chip allocation anyway.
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
typedef enum { ACCUM_OWNER_IDLE, ACCUM_OWNER_LATENCY, ACCUM_OWNER_READ,
               ACCUM_OWNER_RESPONSE, ACCUM_OWNER_WRITE, ACCUM_OWNER_DONE }
    AccumOwnerState deriving (Bits, Eq, FShow);

typedef struct {
    Bool is_accum_fill;
    Bool singleton_accum_term;
    StopToken store_st;
    StopEval stop;
    Bool emit_now;
} PMUStoreControl deriving (Bits, Eq, FShow);

// Share this pure priority encoder across its callers; no state or rule changes.
(* noinline *)
function UInt#(7) firstShuffleBucket(Bit#(128) mask);
    UInt#(7) result = 0;
    for (Integer i = 127; i >= 0; i = i - 1)
        if (mask[i] == 1) result = fromInteger(i);
    return result;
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
    return (a > b) ? a - b : 0;
endfunction

// dfsim buffer.rs materialize_drains: when the token loop promotes a logical
// level, drained tiles at/above the buffer's logical floor (rank - 2) are
// lifted to rank + token_st - 2 (dealloc pass) / rank - 2 (replay pass).
function TileSt drainTileSt(Bool promotes, Bool dealloc, StopToken rank, StopToken token_st, TileSt t_st_in);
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

typedef TAdd#(TLog#(FRAMES_PER_SET), 1) LB_CNT_W;

interface PMULoadBuffer#(type t);
    interface FIFOF#(t) fifo;
    method Bool hasReadSpace;
endinterface

module mkCRegSizedFIFOF(PMULoadBuffer#(t))
    provisos (Bits#(t, tsz));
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

    // An earlier response may enqueue in the same cycle as a new read issues.
    // Allow room for both without depending combinationally on dequeue/ack.
    method Bool hasReadSpace = (cnt < fromInteger(n - 1));

    interface FIFOF fifo;
    method Bool notFull  = (cnt < fromInteger(n));
    method Bool notEmpty = (cnt > 0);

    method t first if (cnt > 0);
        return storage.sub(rHead);
    endmethod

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

// Bypass delivery retains the existing uncontended response latency. Track
// occupancy separately so request admission does not read a FIFO guard that
// must execute before response enqueue, opposite to retire-before-issue.
module mkNeighborReplyBuffer(PMULoadBuffer#(t)) provisos (Bits#(t, tsz));
    FIFOF#(t) queue <- mkSizedBypassFIFOF(2);
    Reg#(UInt#(2)) occupied <- mkReg(0);
    PulseWire enqueued <- mkPulseWire;
    PulseWire dequeued <- mkPulseWire;
    rule account (enqueued || dequeued);
        occupied <= occupied + (enqueued ? 1 : 0) - (dequeued ? 1 : 0);
    endrule
    // An older response may enqueue in this cycle. Leave room for it and
    // the one newly admitted SRAM read even while the link is blocked.
    method Bool hasReadSpace = occupied == 0;
    interface FIFOF fifo;
        method Bool notFull = queue.notFull;
        method Bool notEmpty = queue.notEmpty;
        method t first = queue.first;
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

module mkBSV_PMU#(
        PMUCoord px_local,
        PMUCoord py_local,
        Vector#(NUM_DIRS, Bool) neighbors_local,
        Bit#(4) stage_position)(BSV_PMU_IFC);

    // Config registers: set once before any traffic, so no schedule edges.
    Reg#(PMUCoord) rg_spill_origin_x <- mkConfigReg(0);
    Reg#(PMUCoord) rg_spill_origin_y <- mkConfigReg(0);
    Reg#(Bit#(NUM_DIRS)) rg_cross_neighbors <- mkConfigReg(0);
    PMUCoord px = px_local + rg_spill_origin_x;
    PMUCoord py = py_local + rg_spill_origin_y;
    Vector#(NUM_DIRS, Bool) neighbors = unpack(pack(neighbors_local) | rg_cross_neighbors);

`ifdef RTL_FREEZE
    Reg#(Bool) rg_internal_error <- mkReg(False);
    Vector#(TAdd#(32,AccumWindow),PulseWire) pw_internal_errors <- replicateM(mkPulseWireOR);
    Bool internal_error_now = False;
    for (Integer fault = 0; fault < valueOf(TAdd#(32,AccumWindow)); fault = fault + 1)
        internal_error_now = internal_error_now || pw_internal_errors[fault];
    rule latch_internal_error(internal_error_now);
        rg_internal_error <= True;
    endrule
`endif
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(16)) rg_small_repeats <- mkReg(1);
    Reg#(UInt#(16)) rg_small_read_iteration <- mkConfigReg(1);
    Reg#(Bool) rg_small_requested <- mkReg(False);
    Reg#(Bool) rg_small_setup <- mkReg(False);
    Reg#(Bool) rg_small_checked <- mkReg(False);
    Reg#(Bool) rg_small_ready <- mkReg(False);
    Reg#(Bool) rg_small_releasing <- mkReg(False);
    Reg#(PMUSetCount) rg_small_slots <- mkReg(0);
    Reg#(PMUSetCount) rg_small_count <- mkReg(0);
    Reg#(PMUSetId) rg_small_release_idx <- mkReg(0);
    Reg#(PMUFrameId) rg_small_store_idx <- mkReg(0);
    Reg#(UInt#(16)) rg_small_length <- mkReg(2);
    Reg#(Tile) rg_small_sum <- mkReg(0);
    Reg#(UInt#(2)) rg_small_read_wait <- mkReg(0);
    FIFOF#(VPStorageLoc) small_free <- mkSizedFIFOF(valueOf(SETS));
    RegFile#(Bit#(SETS_LOG), Tuple2#(VirtualPointer, PMUSetId)) small_reservations <- mkRegFileFull;


    Reg#(Maybe#(VPStorageLoc)) rg_last_written         <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUReadReq))   rg_next_to_dequeue      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_pending_load    <- mkConfigReg(tagged Invalid);
    // A retirement continuation can already be in the outgoing request FIFO
    // while its ordinary pending cursor is still registered for one cycle.
    Reg#(Bool) rg_retirement_request_sent <- mkReg(False);
    // Issuing may cross several short chunks before their last beats retire.
    // Keep the newest issue context separate from the retirement cursor, and
    // count every crossed boundary (a Boolean loses crossings under backpressure).
    Reg#(Maybe#(PMUReadReq)) rg_chained_issue_context <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(8)) rg_chained_chunks <- mkConfigReg(0);
    PulseWire pw_chunk_chained <- mkPulseWire;
    PulseWire pw_chained_chunk_retired <- mkPulseWire;
    // Page whose read phase8 last issued. On-chip local reads self-chain across
    // pages (phase8 follows mem_np itself), so by the time do_ack sees the last
    // frame the successor is already on its way; re-arming it there would request
    // the same page twice. Plain Reg on purpose: a CReg/wire here would order
    // do_ack against phase8 in both directions and BSC would drop a rule.
    Reg#(Maybe#(VPStorageLoc)) rg_last_issued_page     <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_neighbor_load   <- mkConfigReg(tagged Invalid);
    Reg#(Bit#(TLog#(NUM_DIRS))) rg_neighbor_load_dir    <- mkConfigReg(0);
    Reg#(Maybe#(VPStorageLoc)) rg_oc_nbr_loc           <- mkConfigReg(tagged Invalid);
    Reg#(PMUCoord)              rg_oc_nbr_ox            <- mkConfigReg(0);
    Reg#(PMUCoord)              rg_oc_nbr_oy            <- mkConfigReg(0);
    Reg#(Bool) rg_oc_nbr_discard_successor <- mkReg(False);
    // Backpressure parks retain paid admission. An unresolved metadata read
    // consumes a physical attempt and must acquire fresh credit before retry.
    Reg#(Bool) rg_oc_nbr_retry_credit <- mkReg(False);
    Reg#(Maybe#(TokenOut))      rg_pending_token_out[2] <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(TokenOut))      rg_par_pending_token    <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_free            <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_prefetch_free        <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPReference))  rg_prefetch_vp_ref      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPReference))  rg_head                 <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                  rg_space_req_in_flight  <- mkConfigReg(False);

    Reg#(Maybe#(VPReference))  rg_current_vp_ref       <- mkConfigReg(tagged Invalid);

    // Internal repeat: eliminates token round-trip for repeat_count
    Reg#(UInt#(16)) rg_internal_repeat_max <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_internal_repeat_ctr <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_loads_initiated <- mkConfigReg(0);
    Reg#(VPStorageLoc) rg_repeat_base <- mkRegU;
    Reg#(StopToken) rg_repeat_st <- mkConfigReg(0);
    Reg#(Bool) rg_repeat_dealloc <- mkConfigReg(False);
    Reg#(StopToken) rg_repeat_rank <- mkConfigReg(0);
    Reg#(Bool) rg_repeat_promotes <- mkConfigReg(False);

    // t_st (logical tile stop) behavior flags, mirroring dfsim BufferNode
    Reg#(Bool) rg_accum_reduces_t_st <- mkConfigReg(False);
    Reg#(Bool) rg_token_promotes_t_st <- mkConfigReg(False);

    // Passthrough (cut-through streaming) mode. When set, the PMU self-drains stored
    // streams to data_out without an external read token, ignoring stop-token/rank/
    // repeat/parallel/accum transforms; only end-token semantics are preserved.
    // The store side appends every tile to one continuous linked list (no per-chunk
    // emit); the read side self-triggers from rg_head and follows the list. It
    // emits the not-yet-linked tail's payload (a preview) but does not follow or
    // retire the tail until it is linked or rg_pt_end_stored is set. The stream
    // ends once the end token has been stored (rg_pt_end_stored).
    Reg#(Bool) rg_passthrough <- mkConfigReg(False);
    // True once a self-triggered passthrough read is in flight (prevents re-trigger).
    Reg#(Bool) rg_pt_reading <- mkReg(False);
    // True once the end-token tile of the current passthrough stream has been stored,
    // so a NEXT_NONE link marks the real end rather than a still-growing tail.
    Reg#(Bool) rg_pt_end_stored <- mkReg(False);
    // The frame at rg_next_pending_load was the write tail and has been previewed:
    // its payload has been read and emitted, and the reader waits on that frame for
    // its link. The next read of the frame resolves and retires it (pt_resolve).
    // Without the preview, a passthrough on a Scan feedback path deadlocks: its
    // data_in End can only arrive after the tail has gone around the loop (GH #80).
    Reg#(Bool) rg_pt_tail_sent <- mkReg(False);

    // Blocking bufferize (GH issue #8): buffer the whole input stream as ONE
    // chunk and release it only when the data-input end token arrives
    // (bufferize(r=inf)). Selected by the sentinel rank (rank == maxBound,
    // see isReleaseOnEndTokenRank in Configs.bsv); derived in reconfigure.
    // Tiles keep their natural stop levels through the buffer; the rank plays
    // no role in chunking or terminator reconstruction.
    Reg#(Bool) rg_release_on_et <- mkConfigReg(False);

    // ================================================================
    // End-token transport (new ChannelMessageBody)
    // ================================================================
    // The end token is no longer a field on the last data/token beat: it arrives
    // as its own Tag_EndToken message AFTER the last element. So the PMU latches
    // "this input stream has closed" when that beat lands, and re-emits its own
    // standalone Tag_EndToken on each output after that output's final real beat.
    Reg#(Bool) rg_data_stream_closed  <- mkConfigReg(False);
    Reg#(Bool) rg_token_stream_closed <- mkConfigReg(False);
    // Snapshot of rg_last_written taken on the data-side end-token beat, i.e. the
    // location of the final stored tile. The read side needs this to tell the last
    // read of the LAST chunk from the last read of every other chunk: `dealloc`
    // marks both, and the per-tile et bit used to do that narrowing.
    Reg#(Maybe#(VPStorageLoc)) rg_et_last_loc <- mkConfigReg(tagged Invalid);
    // Location of the most recent store, tracked separately from rg_last_written
    // because the emit path clears that one. When a chunk closes in band (max-rank
    // stop token) the trailing end-token beat arrives AFTER rg_last_written has
    // already been invalidated, so snapshotting it there would lose the location
    // and the outgoing end token would never be emitted.
    Reg#(Maybe#(VPStorageLoc)) rg_last_stored_loc <- mkConfigReg(tagged Invalid);
    // A source may close after its final read has already retired. Parallel
    // streams retire only at the full matrix's last repeat, regardless of
    // physical storage order. Clear on every store to avoid stale retirement.
    Reg#(Bool) rg_last_store_retired[2] <- mkCReg(2, False);
    // One-shot pending outgoing end tokens, presented as an extra beat by
    // data_out / token_out once that port's final real message has been acked.
    Reg#(Bool) rg_data_et_pending[2]  <- mkCReg(2, False);
    Reg#(Bool) rg_token_et_pending[2] <- mkCReg(2, False);
    // Release-on-end-token closes its single chunk on EITHER a max-rank stop token
    // (in band, straight out of processStopToken -- with rank == maxBound the
    // natural st >= rank test IS st == maxBound) OR the trailing end token.
    // Latched so a stream carrying both signals releases exactly once.
    Reg#(Bool) rg_release_closed <- mkConfigReg(False);
    // Enough of the last store to close the chunk from the end-token beat, which
    // carries no tile of its own. Release-on-end-token is plain-bufferize only
    // (no accum/parallel/repeat/passthrough -- see Configs.bsv), so only the
    // non-parallel non-accum emit path ever needs this.
    Reg#(StopToken) rg_last_store_st   <- mkConfigReg(0);
    Reg#(TileSt)    rg_last_store_t_st <- mkConfigReg(0);

    // Parallel read/write state
    Reg#(Bool) rg_parallel_active <- mkConfigReg(False);
    Reg#(UInt#(8)) rg_parallel_n <- mkConfigReg(1);
    Reg#(UInt#(8)) rg_parallel_m <- mkConfigReg(1);
    Reg#(UInt#(8)) rg_par_rows_per_mgroup <- mkConfigReg(1);
    Reg#(UInt#(8)) rg_par_cols_per_chunk <- mkConfigReg(1);
    Reg#(Bool) rg_parallel_linear_to_blocked <- mkConfigReg(True);
    Vector#(128, Reg#(VPStorageLoc)) vr_all_row_heads <- replicateM(mkConfigReg(unpack(0)));
    Reg#(Bool) rg_shuffle <- mkConfigReg(False);
    Reg#(StopToken) rg_shuffle_logical_rank <- mkConfigReg(0);
    Reg#(ShuffleOffset) rg_shuffle_index_offset <- mkConfigReg(0);
    Reg#(Bit#(128)) rg_shuffle_mask <- mkReg(0);
    Reg#(Bool) rg_shuffle_mask_present <- mkReg(False);
    Reg#(Bool) rg_shuffle_group_open <- mkReg(False);
    Reg#(StopToken) rg_shuffle_index_st <- mkReg(0);
    Reg#(UInt#(8)) rg_shuffle_num_buckets <- mkConfigReg(128);
    Reg#(Maybe#(ChannelMessageBits)) rg_shuffle_index_out <- mkReg(tagged Invalid);
    Reg#(Bool) rg_shuffle_announced <- mkReg(False);
    PulseWire pw_shuffle_index_ack <- mkPulseWire;
    Reg#(Bit#(128)) rg_shuffle_remaining <- mkReg(0);
    Reg#(Bit#(128)) rg_shuffle_valid <- mkReg(0);
    Reg#(UInt#(7)) rg_shuffle_bucket <- mkReg(0);
    Reg#(Bool) rg_shuffle_context <- mkReg(False);
    Reg#(Bool) rg_shuffle_draining <- mkReg(False);
    Reg#(Bool) rg_shuffle_reading <- mkReg(False);
    Reg#(Bool) rg_shuffle_logical_start <- mkReg(True);
    Reg#(Bool) rg_shuffle_segment_start <- mkReg(True);
    Reg#(Bool) rg_shuffle_in_final_tile <- mkReg(False);
    PulseWire pw_shuffle_enter_final <- mkPulseWire;
    PulseWire pw_shuffle_reset_final <- mkPulseWire;
    rule update_shuffle_final_tile;
        if (pw_shuffle_reset_final) rg_shuffle_in_final_tile <= False;
        else if (pw_shuffle_enter_final) rg_shuffle_in_final_tile <= True;
    endrule
    Reg#(VPStorageLoc) rg_shuffle_read_tail <- mkRegU;
    Reg#(VPStorageLoc) rg_shuffle_read_final_tile <- mkRegU;
    Reg#(StopToken) rg_shuffle_out_st <- mkReg(0);
    Reg#(TileSt) rg_shuffle_out_t_st <- mkReg(0);
    Reg#(StopToken) rg_shuffle_region_st <- mkReg(0);
    Reg#(TileSt) rg_shuffle_region_t_st <- mkReg(0);
    Vector#(128, Reg#(VPStorageLoc)) vr_shuffle_tails <- replicateM(mkRegU);
    Vector#(128, Reg#(VPStorageLoc)) vr_shuffle_final_tile <- replicateM(mkRegU);

    // A self-loop token may arrive in the cycle that its final head is stored.
    Wire#(Maybe#(Tuple2#(UInt#(7), VPStorageLoc))) w_new_row_head <- mkDWire(tagged Invalid);
    function VPStorageLoc snapshotRowHead(UInt#(7) index);
        VPStorageLoc head = vr_all_row_heads[index];
        if (w_new_row_head matches tagged Valid {.written_index, .written_head}
            &&& written_index == index)
            head = written_head;
        return head;
    endfunction
    Reg#(UInt#(8)) rg_all_row_head_count <- mkConfigReg(0);
    Reg#(UInt#(TLog#(TAdd#(MAX_PARALLEL_HEADS, 1)))) rg_par_head_in_mgroup <- mkConfigReg(0);
    Reg#(Vector#(MAX_PARALLEL_HEADS, VPStorageLoc)) rg_parallel_heads <- mkConfigReg(replicate(unpack(0)));
    Reg#(UInt#(8)) rg_parallel_mgroup_idx <- mkConfigReg(0);
    // One matrix (m m-groups) fully stored, awaiting read drain. While set,
    // phase7_store is gated off so input backpressures: this keeps the read's
    // head-table footprint (vr_all_row_heads, 128 entries) and the monotonic read
    // index bounded to a single matrix regardless of total stream length.
    Reg#(Bool) rg_par_matrix_buffered <- mkConfigReg(False);
    // Read state captured at the start of the current repeat SECTION (the unit
    // delimited by st >= rg_repeat_rank). On a section boundary with repeats
    // remaining, the read replays from this snapshot. Snapshotted whenever a new
    // section begins.
    Reg#(Vector#(MAX_PARALLEL_HEADS, VPStorageLoc)) rg_sect_start_heads <- mkConfigReg(replicate(unpack(0)));
    Reg#(UInt#(8)) rg_sect_start_chunk_col <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_sect_start_mgroup <- mkConfigReg(0);
    // True when the next sub-block read begins a fresh repeat section; consumed
    // (and the section-start snapshot taken) when that sub-block is launched.
    Reg#(Bool) rg_par_new_section <- mkConfigReg(True);
    // Latched matrix-boundary metadata for the matrix in flight, captured ONCE at
    // store time from the final m-group's emitted token (phase7_store, when
    // rg_parallel_mgroup_idx+1 >= rg_parallel_m). The store sees the input stream
    // in order, so this token's stop level (se.new_st) carries the matrix's
    // outer-dimension boundary and its et carries the stream end. Sourcing both
    // from the store (rather than the read trigger) makes them immune to every
    // read-side synthetic path that would otherwise drive st/et = 0: matrix-level
    // (rank>=4) replays, m-group self-issue (rank-3 multi-m-group transitions),
    // and chunk self-loops. Re-summed onto / stamped on the matrix terminator of
    // the last repeat. Both reset per matrix when the read drains it.
    Reg#(EndToken) rg_par_matrix_et <- mkConfigReg(0);
    // Reduced outer-dimension stop level for the matrix terminator (se.new_st of
    // the final m-group's store token). outer_boost = max(0, this - eff_rank).
    Reg#(StopToken) rg_par_matrix_head_st <- mkConfigReg(0);

    // Parallel read FSM state
    Reg#(UInt#(8)) rg_pr_chunk_col <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_pr_row_in_mgroup <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_pr_tile_in_chunk <- mkConfigReg(0);
    Reg#(Bool) rg_pr_reading <- mkConfigReg(False);
    Reg#(UInt#(8)) rg_pr_read_mgroup_idx <- mkConfigReg(0);
    Reg#(Vector#(MAX_PARALLEL_HEADS, VPStorageLoc)) rg_pr_saved_heads <- mkConfigReg(replicate(unpack(0)));
    Reg#(Bool) rg_pr_need_row_switch <- mkConfigReg(False);
    Reg#(VPStorageLoc) rg_pr_saved_cursor <- mkConfigReg(unpack(0));
    Reg#(UInt#(8)) rg_pr_saved_tile_in_chunk <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_pr_saved_row_in_mgroup <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_pr_saved_chunk_col <- mkConfigReg(0);
    Reg#(UInt#(8)) rg_pr_saved_mgroup_idx <- mkConfigReg(0);
    Reg#(Bool) rg_pr_saved_reading <- mkConfigReg(False);
    // (The matrix outer-dimension stop level and stream end token are now latched
    // once at store time into rg_par_matrix_head_st / rg_par_matrix_et, so the old
    // read-side per-m-group capture registers are gone.)

    // Token lookahead: accept next token while current stream is being read
    Reg#(Maybe#(VPStorageLoc)) rg_token_lookahead_loc <- mkConfigReg(tagged Invalid);
    Reg#(StopToken) rg_token_lookahead_st <- mkConfigReg(0);
    Reg#(Bool) rg_token_lookahead_dealloc <- mkConfigReg(False);
    // Producers/consumers signal events; only commit_lookahead changes the
    // registered slot. This preserves concurrent acceptance and read issuance.
    Wire#(Maybe#(PMUReadReq)) w_accepted_lookahead <- mkDWire(tagged Invalid);
    PulseWire pw_lookahead_consumed <- mkPulseWireOR;

    Reg#(StopToken) rg_rank  <- mkConfigReg(1);
    Reg#(Maybe#(UInt#(8))) rg_priority <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(StopToken)) rg_accum_rank  <- mkConfigReg(tagged Invalid);
    Reg#(Bool)              rg_accum_filled <- mkConfigReg(False);
    Reg#(Bool) rg_accum_singleton_ready <- mkConfigReg(False);
    // Accumulation follows stored virtual chains. Physical
    // addresses are resolved at issue, never retained across page movement.
    Reg#(VPStorageLoc) rg_accum_cursor <- mkConfigReg(unpack(0));
    Reg#(VPStorageLoc) rg_accum_tail <- mkConfigReg(unpack(0));
    Reg#(AccumReclaimWait) rg_accum_reclaim_grace <- mkReg(0);
    PulseWire pw_accum_result_published <- mkPulseWire;
    Reg#(VPReference) rg_accum_head <- mkConfigReg(unpack(0));
    // Layout heads are already required by the parallel read engine. Traverse
    // virtual links within a head, then select the next layout head; no table
    // proportional to the number of physical SRAM pages is needed.
    Reg#(UInt#(7)) rg_accum_head_index <- mkConfigReg(0);
    Reg#(UInt#(7)) rg_accum_first_head_index <- mkConfigReg(0);
    Reg#(Bool)              rg_accum_reducing <- mkConfigReg(False);
    // True while RMW'd partial results sit below the drain threshold with no drain
    // yet. The trailing end token flushes them (force_drain_accum_on_close); the
    // old code detected this from an et bit on the triggering tile.
    Reg#(Bool)              rg_accum_dirty <- mkConfigReg(False);
    // After a parallel-accum drain the reduced matrix lives across all m m-groups
    // in vr_all_row_heads. The fill suppresses per-m-group store tokens (it would
    // need m token slots, but only ~2 exist), so the read cannot lean on the
    // store to advance m-groups. Instead the drain emits ONE trigger token and
    // this flag tells do_ack to self-issue the next m-group head (same path as a
    // rank-4 replay) until the matrix is fully drained. Generalizes accum+B2L to
    // arbitrary m.
    Reg#(Bool)              rg_par_accum_read <- mkConfigReg(False);

    // On-chip tile data: BRAM (1-cycle read latency)
    BRAM_Configure bram_cfg = defaultValue;
    bram_cfg.memorySize = valueOf(ON_TOTAL_ENTRIES);
    bram_cfg.latency    = 1;
    BRAM2Port#(Bit#(ON_ADDR_W), Bit#(SizeOf#(PMUTaggedTile))) mem_bram <- mkBRAM2Server(bram_cfg);

    // On-chip metadata: RegFile (combinational reads)
    // Freeing a page clears its first link. Keep first-frame links in a
    // separate bank so that clear can overlap stores to other frame links.
    // The body bank retains the address width; its first-frame slots are unused.
    RegFile#(Bit#(SETS_LOG), NextKind) mem_nk_head <- mkRegFileFull;
    RegFile#(Bit#(ON_ADDR_W), NextKind) mem_nk_body <- mkRegFileFull;

    // A newly leased page must not expose a previous occupant's tail link.
    // Keep invalidation separate from the link-memory write port: granting a
    // page can then overlap publication of another page's predecessor link.
    Reg#(Bit#(SETS)) rg_hosted_tail_pending <- mkReg(0);
    Wire#(Bit#(SETS)) w_invalidate_hosted_tail <- mkDWire(0);
    Wire#(Bit#(SETS)) w_publish_hosted_tail <- mkDWire(0);

    rule update_hosted_tail_pending;
        rg_hosted_tail_pending <= (rg_hosted_tail_pending & ~w_publish_hosted_tail)
                                 | w_invalidate_hosted_tail;
    endrule

    function Bool isHeadLink(Bit#(ON_ADDR_W) addr);
        return addr % fromInteger(valueOf(FRAMES_PER_SET)) == 0;
    endfunction
    function Bit#(SETS_LOG) headLinkIndex(Bit#(ON_ADDR_W) addr);
        return truncate(addr >> valueOf(TLog#(FRAMES_PER_SET)));
    endfunction
    function NextKind readNextKind(Bit#(ON_ADDR_W) addr);
        Bool pending_tail = addr % fromInteger(valueOf(FRAMES_PER_SET))
                                == fromInteger(valueOf(FRAMES_PER_SET) - 1)
                            && rg_hosted_tail_pending[headLinkIndex(addr)] == 1;
        return pending_tail ? NEXT_PENDING
            : isHeadLink(addr) ? mem_nk_head.sub(headLinkIndex(addr))
                              : mem_nk_body.sub(addr);
    endfunction
    function Action writeNextKind(Bit#(ON_ADDR_W) addr, NextKind kind);
        action
            if (addr % fromInteger(valueOf(FRAMES_PER_SET))
                    == fromInteger(valueOf(FRAMES_PER_SET) - 1))
                w_publish_hosted_tail <= 1 << headLinkIndex(addr);
            (* split *)
            if (isHeadLink(addr))
                mem_nk_head.upd(headLinkIndex(addr), kind);
            else
                mem_nk_body.upd(addr, kind);
        endaction
    endfunction
    RegFile#(Bit#(TLog#(SETS)), VPReference)  mem_np   <- mkRegFileFull;
    // Payloads and NEXT_SET updates travel on independent networks. A link
    // may arrive before its predecessor's terminal store, which publishes
    // NEXT_NONE. Hold the update until that store has committed (issue #72).
    // Reset on each local page grant, including reuse of a physical set.
    RegFile#(Bit#(SETS_LOG), HostedPageProgress) hosted_page_progress <- mkRegFileFull;
    RegFile#(Bit#(TLog#(OFFCHIP_SETS)), Maybe#(PMUFrameId))
        offchip_hosted_last_committed <- mkRegFileFull;
    PMUFreeList#(SETS) freelist <- mkPMUOnChipFreeList;

`ifdef RTL_FREEZE
    FreezeTaggedMemory#(Bit#(OC_ADDR_W)) ext_tile <- mkFreezeTaggedMemory;
    FreezeMemory#(Bit#(OC_ADDR_W), NextKind) ext_kind <- mkFreezeMemory;
    FreezeMemory#(Bit#(TLog#(OFFCHIP_SETS)), VPReference) ext_page <- mkFreezeMemory;
    let oc_bram = ext_tile.memory;
    let oc_nk_bram = ext_kind.memory;
    let oc_np_bram = ext_page.memory;
    Bool external_writes_pending = ext_tile.write_pending || ext_kind.write_pending || ext_page.write_pending;
    Bool external_pending = ext_tile.pending || ext_kind.pending || ext_page.pending;
    Bool external_error = ext_tile.error || ext_kind.error || ext_page.error;
`else
    // Off-chip storage: all BRAM
    BRAM_Configure oc_bram_cfg = defaultValue;
    oc_bram_cfg.memorySize = valueOf(OC_TOTAL_ENTRIES);
    BRAM2Port#(Bit#(OC_ADDR_W), PMUTaggedTile) oc_bram <- mkBRAM2Server(oc_bram_cfg);

    BRAM_Configure oc_nk_cfg = defaultValue;
    oc_nk_cfg.memorySize = valueOf(OC_TOTAL_ENTRIES);
    oc_nk_cfg.latency = 1;
    BRAM2Port#(Bit#(OC_ADDR_W), NextKind) oc_nk_bram <- mkBRAM2Server(oc_nk_cfg);

    BRAM_Configure oc_np_cfg = defaultValue;
    oc_np_cfg.memorySize = valueOf(OFFCHIP_SETS);
    oc_np_cfg.latency = 1;
    BRAM2Port#(Bit#(TLog#(OFFCHIP_SETS)), VPReference) oc_np_bram <- mkBRAM2Server(oc_np_cfg);
`endif
    PMUFreeList#(OFFCHIP_SETS) oc_freelist <- mkPMUOffChipFreeList;

    // VP layer: 3 shadow RegFiles (store+eviction, load+neighbor, link+dealloc)
    RegFile#(Bit#(VP_SZ), Maybe#(VPMapping)) v2p_A <- mkRegFile(0, fromInteger(valueOf(TOTAL_VP_SPACE) - 1));
    RegFile#(Bit#(VP_SZ), Maybe#(VPMapping)) v2p_B <- mkRegFile(0, fromInteger(valueOf(TOTAL_VP_SPACE) - 1));
    RegFile#(Bit#(VP_SZ), Maybe#(VPMapping)) v2p_C <- mkRegFile(0, fromInteger(valueOf(TOTAL_VP_SPACE) - 1));

    // Cached v2p results to reduce read ports
    Reg#(VPMapping) rg_oc_nbr_cached_map     <- mkRegU;
    Reg#(UInt#(8)) rg_nbr_frames_left <- mkReg(0);
    Reg#(UInt#(8)) rg_oc_nbr_frames_left <- mkReg(0);
    Reg#(VPMapping) rg_nbr_saved_map          <- mkRegU;
    Reg#(VPMapping) rg_prefetch_free_map      <- mkReg(unpack(0));

    Reg#(Bool) rg_v2p_inited <- mkReg(False);
    Reg#(Bit#(VP_SZ)) rg_v2p_init_idx <- mkReg(0);

    Reg#(Bool) rg_ec_inited <- mkReg(False);
    Reg#(Bit#(SETS_LOG)) rg_ec_init_idx <- mkReg(0);

    VPFreeListIfc#(TOTAL_VP_SPACE) vp_freelist <- mkPMUVPFreeList;

    Wire#(Maybe#(Tuple2#(Bit#(VP_SZ), Maybe#(VPMapping)))) w_v2p_write_req <- mkDWire(tagged Invalid);

    function Action v2p_write(Bit#(VP_SZ) addr, Maybe#(VPMapping) val);
        action
            w_v2p_write_req <= tagged Valid tuple2(addr, val);
        endaction
    endfunction

    // Eviction tracking: single RegFile (merged ec_A/ec_B)
    RegFile#(Bit#(SETS_LOG), EvictListEntry) ec_A <- mkRegFileFull;
    // EC contents outlive a physical lease. Accumulator fill pages, unused
    // offers and passthrough pages never join a list: their retirement must
    // not unlink metadata left by an earlier owner of the same SRAM set.
    RegFile#(Bit#(SETS_LOG), Maybe#(VirtualPointer)) ec_member <- mkRegFileFull;

    Wire#(Maybe#(Tuple2#(Bit#(SETS_LOG), EvictListEntry))) w_ec_write_req <- mkDWire(tagged Invalid);

    function Bit#(SETS_LOG) ec_idx(PMUSetId s) = truncate(pack(s));

    function Action ec_write(PMUSetId idx, EvictListEntry val);
        action
            w_ec_write_req <= tagged Valid tuple2(ec_idx(idx), val);
        endaction
    endfunction

    function EvictListEntry ec_read_A(PMUSetId idx) = ec_A.sub(ec_idx(idx));
    Vector#(NUM_EVICT_RANKS, Reg#(Maybe#(PMUSetId))) evict_head <- replicateM(mkReg(tagged Invalid));
    FIFOF#(EcPatchBits) fifo_ec_patch <- mkSizedFIFOF(4);
    Reg#(Maybe#(EcPatchBits)) rg_ec_patch_overflow <- mkReg(tagged Invalid);
    FIFOF#(PMUSetId)                            fifo_evict_remove   <- mkSizedFIFOF(2);
    FIFOF#(Tuple3#(PMUSetId, EvictRank, VirtualPointer)) fifo_nbr_evict_insert <- mkSizedFIFOF(2);

    // Eviction state machine
    Reg#(Bool)           rg_evicting       <- mkReg(False);
    Reg#(PMUSetId)       rg_evict_src_set  <- mkReg(0);
    Reg#(PMUSetId)       rg_evict_dst_set  <- mkReg(0);
    Reg#(VirtualPointer) rg_evict_vp       <- mkReg(0);
    Reg#(VirtualPointer) rg_evict_nf_vp    <- mkReg(0);
    Reg#(PMUFrameId)     rg_evict_idx      <- mkReg(0);
    Reg#(UInt#(4))       rg_evict_phase    <- mkReg(0);

    UInt#(4) evict_max_phase = fromInteger(valueOf(FRAMES_PER_SET) - 1);

    // BRAM read pipeline registers -- load path
    Reg#(Bool)                  rg_load_bram_pending[2] <- mkCReg(2, False);
    Reg#(NextKind)              rg_load_saved_nk     <- mkRegU;
    Reg#(Maybe#(VPStorageLoc))  rg_load_saved_nxt    <- mkRegU;
    Reg#(VPStorageLoc)          rg_load_saved_loc    <- mkRegU;
    Reg#(Bool)                  rg_load_saved_dealloc <- mkRegU;
    Reg#(Bool)                  rg_load_saved_next_issued <- mkReg(False);
    Reg#(StopToken)             rg_load_saved_st     <- mkRegU;
    Reg#(Bool)                  rg_load_saved_pt_preview <- mkReg(False);
    Reg#(Bool)                  rg_load_saved_pt_resolve <- mkReg(False);

    // BRAM read pipeline registers -- eviction path
    Reg#(Bool)     rg_evict_bram_pending <- mkReg(False);
    Reg#(NextKind) rg_evict_saved_nk     <- mkRegU;

    // BRAM read pipeline registers -- neighbor load path
    // Retire the old response before admitting its replacement. Saved request
    // registers retain the old metadata for the response rule's reads while
    // the request rule writes the next context at the end of the cycle.
    Reg#(Bool)                  rg_nbr_bram_pending[2] <- mkCReg(2, False);
    Reg#(NextKind)              rg_nbr_saved_nk      <- mkRegU;
    Reg#(VPStorageLoc)          rg_nbr_saved_loc     <- mkRegU;
    Reg#(PMUReqDataMsg)         rg_nbr_saved_msg     <- mkRegU;
    Reg#(Bit#(2))               rg_nbr_saved_dir     <- mkRegU;

    // BRAM read pipeline registers -- accumulation RMW path
    Reg#(Bool)              rg_accum_bram_pending[2] <- mkCReg(2, False);
    Reg#(Bit#(ON_ADDR_W))  rg_accum_bram_addr[2]    <- mkCRegU(2);
    Reg#(Tile)              rg_accum_incoming_tile[2] <- mkCRegU(2);
    Reg#(Maybe#(PMUTaggedTile)) rg_accum_forwarded[2] <- mkCReg(2, tagged Invalid);
    Reg#(StopToken)         rg_accum_saved_st     <- mkRegU;
    Reg#(TileSt)            rg_accum_saved_t_st   <- mkRegU;
    Reg#(EndToken)          rg_accum_saved_et     <- mkRegU;
    Reg#(Bool)              rg_accum_is_drain[2]     <- mkCReg(2, False);

    // Issuer waits and owner execution are independent: reciprocal requests
    // cannot prevent either PMU from serving its peer.
    Reg#(Bit#(2)) rg_accum_issue_slot <- mkReg(0);
    Reg#(Bit#(2)) rg_accum_retire_slot <- mkReg(0);
    Vector#(AccumWindow, Reg#(Maybe#(AccumPending))) vr_accum_pending <- replicateM(mkReg(tagged Invalid));
    // The entries are the occupancy state. A separate late-port count would
    // make End admission depend combinationally on completion retirement.
    Bool rg_accum_waiting = False;
    for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
        rg_accum_waiting = rg_accum_waiting || isValid(vr_accum_pending[i]);
    Vector#(AccumWindow, Reg#(Maybe#(PMUAccumCompletion))) vr_accum_completed <- replicateM(mkReg(tagged Invalid));
    Reg#(Bool) rg_accum_cursor_blocked <- mkReg(False);
    Reg#(UInt#(32)) cnt_accum_overlap <- mkReg(0);
    Reg#(AccumOwnerState) rg_accum_owner_state <- mkReg(ACCUM_OWNER_IDLE);
    Reg#(PMUNocMsg) rg_owner_request <- mkRegU;
    Reg#(VPMapping) rg_owner_mapping <- mkRegU;
    Reg#(PMUTaggedTile) rg_owner_result <- mkRegU;
    Reg#(Maybe#(VPStorageLoc)) rg_owner_next <- mkRegU;
    Reg#(UInt#(8)) rg_owner_latency <- mkReg(0);
    Reg#(Bool) rg_owner_local <- mkReg(False);
    Reg#(Bool) rg_owner_prefer_remote <- mkReg(True);
    Reg#(Bool) rg_owner_yield <- mkReg(False);
    // At most four SRAM operations per burst, then admit ordinary memory work.
    // The next request is explicit and already queued; never predict a link.
    Reg#(UInt#(3)) rg_owner_burst <- mkReg(0);
    Reg#(Maybe#(PMUTaggedTile)) rg_owner_forwarded <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) cnt_owner_pipelined <- mkReg(0);
    Reg#(UInt#(32)) cnt_owner_forwarded <- mkReg(0);
    FIFOF#(PMUNocBits) accum_local_work <- mkFIFOF;
    FIFOF#(PMUNocBits) accum_remote_work <- mkPipelineFIFOF;
    FIFOF#(PMUAccumCompletionBits) accum_local_done <- mkSizedFIFOF(valueOf(AccumWindow));
    FIFOF#(PMUAccumCompletionBits) accum_remote_done <- mkSizedFIFOF(valueOf(AccumOwnerCapacity));

    // Emit cooldown and pending nk_none
    Reg#(Maybe#(Bit#(ON_ADDR_W))) rg_pending_nk_none_on[2] <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(Bit#(OC_ADDR_W))) rg_pending_nk_none_oc[2] <- mkCReg(2, tagged Invalid);

    // GH #2 (second wedge): a deferred nk-NONE is only safe while its frame
    // is the chain tail. The pending register is normally refreshed by the
    // next store of the SAME kind (on-/off-chip) before it drains, but a
    // cross-kind successor (e.g. next page allocated off-chip because the
    // on-chip quota is full) refreshes only the other register, leaving a
    // stale pending that later drains ON TOP of the successor's NEXT_SET
    // patch and severs the VP chain mid-chunk (reader falls off the end;
    // the chunk's remaining tiles are stored but unreachable). Whenever a
    // NEXT_SET/NEXT_FRAME patch is applied to a frame, cancel any pending
    // NONE aimed at that same frame.
    // (Read and write the same CReg port: the drain rules that use port 0
    // statically conflict with every caller, so port 1's start-of-rule view
    // equals port 0's here, and mixed-port access within one rule is not
    // composable in parallel.)
    function Action cancelPendingNkNoneOn(Bit#(ON_ADDR_W) a) = action
        if (rg_pending_nk_none_on[1] matches tagged Valid .pa &&& pa == a) begin
            rg_pending_nk_none_on[1] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_CANCEL_ON addr=%0d", $time, px, py, a));
        end
    endaction;
    function Action cancelPendingNkNoneOc(Bit#(OC_ADDR_W) a) = action
        if (rg_pending_nk_none_oc[1] matches tagged Valid .pa &&& pa == a) begin
            rg_pending_nk_none_oc[1] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_CANCEL_OC addr=%0d", $time, px, py, a));
        end
    endaction;
    Reg#(Bool) rg_emit_cooldown <- mkConfigReg(False);

    // Asserted the cycle an accumulator writeback (RMW read-modify-write) commits
    // to portA, so a same-cycle accum read is deferred and never sees stale data.
    PulseWire w_accum_wb     <- mkPulseWire;
    Wire#(Maybe#(Tuple2#(Bit#(ON_ADDR_W), PMUTaggedTile))) w_accum_forward
        <- mkDWire(tagged Invalid);

    function Maybe#(PMUTaggedTile) accumForwardedValue(Bit#(ON_ADDR_W) addr);
        if (w_accum_forward matches tagged Valid {.written_addr, .value}
            &&& written_addr == addr)
            return tagged Valid value;
        else
            return tagged Invalid;
    endfunction

    PulseWire w_restoring    <- mkPulseWire;
    Wire#(Bool) w_reconfiguring <- mkDWire(False);

    Reg#(Bool)          oc_read_active   <- mkConfigReg(False);
    Reg#(UInt#(8))      oc_read_lat_rem  <- mkReg(0);

    Reg#(Bool) rg_oc_rd_want_snap <- mkConfigReg(False);
    Reg#(Bool) rg_oc_wr_want_snap <- mkConfigReg(False);

`ifdef RTL_FREEZE
    Bool oc_rd_grant_w = !external_writes_pending;
    Bool oc_wr_grant_w = True;
`else
    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);
`endif

    PMULoadBuffer#(LoadBufEntryBits) load_queue <- mkCRegSizedFIFOF;
    FIFOF#(LoadBufEntryBits) load_buf = load_queue.fifo;

    // Ordinary capacity returns at a stream's final deallocating storage read:
    // the local BRAM issue, or arrival in load_buf for off-chip and neighbour
    // pages. The remaining beats are bounded by load_buf and need no further
    // input, only ordinary output progress.
    PulseWire pw_capacity_final_read <- mkPulseWire;
    PulseWire pw_capacity_pool_final_read <- mkPulseWire;
    PulseWire pw_capacity_final_loaded <- mkPulseWire;
    // Retile reads interleave rows and blocks, so parallel capacity is
    // returned per tile as each final-pass read leaves storage: locally at
    // issue, and for off-chip or neighbour pages on arrival in load_buf.
    PulseWire pw_capacity_parallel_issue <- mkPulseWire;
    PulseWire pw_capacity_parallel_arrival <- mkPulseWire;
    function Action enqLoadBuf(LoadBufEntry e);
        action
            load_buf.enq(pack(e));
            if (!rg_shuffle && !rg_passthrough && !e.par_read
                && e.dealloc && !isValid(e.next))
                pw_capacity_final_loaded.send();
        endaction
    endfunction
`ifdef STORAGE_CAPACITY_TRACE
    rule trace_capacity_final_loaded (pw_capacity_final_loaded);
        $display("[%0t] STORAGE_FINAL_LOADED[%0d,%0d]", $time, px, py);
    endrule
`endif

    FIFOF#(LinkUpdBits) link_upd_fifo <- mkSizedFIFOF(4);

    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) fifo_in_req_space  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) fifo_in_rsp_space  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  fifo_in_dealloc    <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      fifo_in_upd        <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUAccumCompletionBits))      fifo_in_accum_ack        <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  fifo_in_req_data   <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));

    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) fifo_out_req_space <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) fifo_out_rsp_space <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  fifo_out_dealloc   <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      fifo_out_upd       <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUAccumCompletionBits))      fifo_out_accum_ack       <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  fifo_out_req_data  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));

    FIFOF#(PMUNocBits) noc_in_fifo  <- mkSizedFIFOF(valueOf(FIFO_CAP));
    FIFOF#(PMUNocBits) noc_out_fifo <- mkSizedFIFOF(valueOf(FIFO_CAP));
    // At most one neighbor burst is outstanding. A subsequent page/row is
    // requested only after consuming this burst's final response. Reserve a
    // full burst so held application output cannot block atomic ack ingress.
    FIFOF#(PMUNocBits) noc_load_responses <- mkSizedBypassFIFOF(
        max(valueOf(FRAMES_PER_SET), valueOf(OFFCHIP_FRPS)));
    // Reserve before a neighbor BRAM read. Its response releases memory even
    // when the shared outgoing NoC is blocked; bypass preserves normal timing.
    // Admission reserves space for the old response and its replacement
    // without a combinational dependency on the outgoing NoC handshake.
    PMULoadBuffer#(PMUNocBits) neighbor_reply_queue <- mkNeighborReplyBuffer;
    FIFOF#(PMUNocBits) neighbor_replies = neighbor_reply_queue.fifo;

    FIFOF#(VPReference) fifo_pending_remote_dealloc <- mkFIFOF;
    FIFOF#(VPReference) fifo_ack_remote_dealloc    <- mkFIFOF;

    FIFOF#(VirtualPointer)                   fifo_pending_ack_dealloc  <- mkSizedFIFOF(2);
    FIFOF#(VirtualPointer)                   fifo_pending_vp_free      <- mkSizedFIFOF(2);
    FIFOF#(VirtualPointer)                   fifo_staged_dealloc       <- mkPipelineFIFOF;

    // ================================================================
    // Performance counters (read by print_stats / $display only)
    // ================================================================
    Reg#(UInt#(16)) cnt_tiles_stored_onchip    <- mkReg(0);
    Reg#(UInt#(16)) cnt_tiles_sent_neighbor     <- mkReg(0);
    Reg#(UInt#(16)) cnt_tiles_recv_neighbor     <- mkReg(0);
    Reg#(UInt#(16)) cnt_tiles_loaded      <- mkReg(0);

    Reg#(UInt#(16)) cnt_lines_written     <- mkReg(0);
    Reg#(UInt#(16)) cnt_lines_read        <- mkReg(0);
    Reg#(UInt#(16)) cnt_local_lines_written   <- mkReg(0);
    Reg#(UInt#(16)) cnt_local_lines_read      <- mkReg(0);
    Reg#(UInt#(16)) cnt_offchip_lines_written <- mkReg(0);
    Reg#(UInt#(16)) cnt_offchip_lines_read    <- mkReg(0);
    Reg#(UInt#(16)) cnt_offchip_tiles_written <- mkReg(0);
    Reg#(UInt#(16)) cnt_offchip_tiles_read    <- mkReg(0);
    Reg#(UInt#(16)) cnt_neighbor_lines_written <- mkReg(0);
    Reg#(UInt#(16)) cnt_neighbor_lines_read    <- mkReg(0);

    Reg#(UInt#(16)) cnt_sets_allocated    <- mkReg(0);
    Reg#(UInt#(16)) cnt_sets_freed        <- mkReg(0);
    Reg#(UInt#(16)) cnt_oc_sets_allocated <- mkReg(0);
    Reg#(UInt#(16)) cnt_oc_sets_freed     <- mkReg(0);
    Reg#(UInt#(16)) cnt_oc_sets_freed_repoll <- mkReg(0);
    Reg#(UInt#(16)) cnt_evictions              <- mkReg(0);
    Reg#(UInt#(16)) cnt_evicted_tiles_written  <- mkReg(0);

    Reg#(UInt#(16)) cnt_tokens_in         <- mkReg(0);
    Reg#(UInt#(16)) cnt_tokens_out        <- mkReg(0);
    Reg#(UInt#(16)) cnt_data_out          <- mkReg(0);
    Reg#(UInt#(16)) cnt_total_cycles      <- mkReg(0);
    Reg#(UInt#(16)) cnt_peak_onchip_sets  <- mkReg(0);
    Reg#(UInt#(16)) cnt_peak_offchip_sets <- mkReg(0);
    Reg#(UInt#(16)) cnt_vp_stall_cycles   <- mkReg(0);

`ifdef STORAGE_CAPACITY_TRACE
    Reg#(UInt#(16)) capacity_last_on <- mkReg(maxBound);
    Reg#(UInt#(16)) capacity_last_oc <- mkReg(maxBound);
    rule trace_capacity_physical (configured == CONFIGURED && rg_v2p_inited && rg_ec_inited);
        UInt#(16) on_used = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(16) oc_used = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        if (on_used != capacity_last_on || oc_used != capacity_last_oc)
            $display("[%0t] STORAGE_PHYSICAL[%0d,%0d] onchip=%0d offchip=%0d",
                     $time, px, py, on_used, oc_used);
        capacity_last_on <= on_used;
        capacity_last_oc <= oc_used;
    endrule
`endif

    rule count_cycles if (`PMU_PERF_COUNTERS_DISPLAY != 0);
        cnt_total_cycles <= cnt_total_cycles + 1;
        UInt#(16) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(16) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        if (onchip_in_use > cnt_peak_onchip_sets)
            cnt_peak_onchip_sets <= onchip_in_use;
        if (offchip_in_use > cnt_peak_offchip_sets)
            cnt_peak_offchip_sets <= offchip_in_use;
        // Post-mortem snapshot. The watchdog kills the sim after 5000 idle
        // cycles, so a 4096-cycle period guarantees at least one full state dump
        // lands inside the dead window -- the last one printed IS the wedge
        // state. Every field here is something that can block the read or write
        // path; dumping them all beats guessing which one to probe next (GH #2).
        if (`DEBUG_PMU_STATS != 0 && pack(cnt_total_cycles)[11:0] == 0) begin
            $display("PMU_SNAP[%0d,%0d] cc=%0d onchip=%0d/%0d oc_tiles_w=%0d oc_tiles_r=%0d evicted=%0d",
                     px, py, cnt_total_cycles, onchip_in_use, valueOf(SETS),
                     cnt_offchip_tiles_written, cnt_offchip_tiles_read, cnt_evicted_tiles_written);
            $display("  load_state: next_pending=%0d next_deq=%0d tiles_loaded=%0d data_out=%0d",
                     isValid(rg_next_pending_load), isValid(rg_next_to_dequeue),
                     cnt_tiles_loaded, cnt_data_out);
            // Occupancy alone cannot say whose data fills a unit: sets and VPs
            // are shared between its own stream and pages it hosts for
            // neighbours, and serving a hosted page back to its owner never
            // touches tiles_loaded. Sample the ownership split too, or a unit
            // busy serving neighbours is indistinguishable from one that has
            // swallowed its own stream and stalled (GH #2).
            $display("  traffic: own_on=%0d own_oc=%0d spilled_to_nbr=%0d hosted_for_nbr=%0d nbr_lines_served=%0d",
                     cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                     cnt_tiles_sent_neighbor, cnt_tiles_recv_neighbor,
                     cnt_neighbor_lines_read);
            // Only scheduling-neutral reads here: plain Regs and ConfigRegs.
            // Reading a CReg port or a FIFO's notEmpty/notFull from this rule
            // orders it against the pipeline in both directions and BSC drops
            // phase8_issue_load_rsp (G0021), which silently kills every load.
            $display("  rd_block: oc_active=%0d lat=%0d nbram=%0d ebram=%0d evicting=%0d nbr_load=%0d dir=%0d oc_nbr=%0d",
                     pack(oc_read_active), oc_read_lat_rem,
                     pack(rg_nbr_bram_pending[0]), pack(rg_evict_bram_pending),
                     pack(rg_evicting), pack(isValid(rg_next_neighbor_load)),
                     rg_neighbor_load_dir, pack(isValid(rg_oc_nbr_loc)));
            if (rg_next_to_dequeue matches tagged Valid .q)
                $display("  deq_want: vp=%0d idx=%0d owner=(%0d,%0d) dealloc=%0d st=%0d",
                         q.vp, q.idx, q.x, q.y, pack(q.dealloc), q.st);
            if (rg_next_pending_load matches tagged Valid .p)
                $display("  pend_load: vp=%0d idx=%0d owner=(%0d,%0d)", p.vp, p.idx, p.x, p.y);
            if (rg_last_issued_page matches tagged Valid .li)
                $display("  last_issued: vp=%0d idx=%0d owner=(%0d,%0d)", li.vp, li.idx, li.x, li.y);
            $display("  alloc: setfree=%0d vpfree=%0d next_free=%0d space_inflight=%0d",
                     freelist.num_free(), vp_freelist.num_free(),
                     pack(isValid(rg_next_free)), pack(rg_space_req_in_flight));
        end
    endrule

    rule detect_vp_exhaustion if (`PMU_PERF_COUNTERS_DISPLAY != 0
                                  && !isValid(rg_next_free)
                                  && vp_freelist.is_empty());
        cnt_vp_stall_cycles <= cnt_vp_stall_cycles + 1;
        if (`DEBUG_PMU_WATCH != 0 && pack(cnt_vp_stall_cycles)[7:0] == 0)
            $display("[%0t] WARNING PMU[%0d,%0d] VP EXHAUSTION: stalled %0d cycles, oc_free=%0d",
                     $time, px, py, cnt_vp_stall_cycles, oc_freelist.num_free());
    endrule

    // ================================================================
    // Fatal: the unit has nowhere left to put incoming data.
    //
    // Running at 100% is normal -- a rank-N buffer holds an entire stream until
    // its rank-N close arrives and the reader drains it in one go. What is not
    // recoverable is holding every local page (on-chip AND off-chip), having no
    // neighbor willing to host a spill, and reading nothing back: from there the
    // unit can neither store nor free, and the fabric wedges. Left undetected
    // this surfaces only when the interconnect watchdog trips millions of cycles
    // later, naming no culprit -- GH #2 burned a 24h run to identify by hand the
    // one PMU that had run dry. Report it where it happens instead.
    // ================================================================
    Integer oom_stall_cycles = 20000;
    Reg#(UInt#(32)) rg_oom_ctr         <- mkReg(0);
    Reg#(UInt#(16)) rg_oom_last_loaded <- mkReg(0);

    rule detect_storage_exhausted (configured == CONFIGURED);
        Bool no_space = !isValid(rg_next_free)
                     && vp_freelist.is_empty()
                     && freelist.is_empty()
                     && oc_freelist.is_empty();
        // A slow consumer can legitimately pin a buffer at full for a long
        // stretch, so only a window in which nothing at all is read back counts
        // as terminal.
        Bool draining = (cnt_tiles_loaded != rg_oom_last_loaded);
        if (draining) rg_oom_last_loaded <= cnt_tiles_loaded;

        if (no_space && !draining) begin
            rg_oom_ctr <= rg_oom_ctr + 1;
            if (rg_oom_ctr == fromInteger(oom_stall_cycles)) begin
                UInt#(16) oom_onchip_used  = fromInteger(valueOf(SETS))
                                           - extend(freelist.num_free());
                UInt#(16) oom_offchip_used = fromInteger(valueOf(OFFCHIP_SETS))
                                           - extend(oc_freelist.num_free());
                $display("");
                $display("[%0t] PMU[%0d,%0d] FATAL: OUT OF STORAGE", $time, px, py);
                $display("  Held every on-chip set, every off-chip page and every virtual page");
                $display("  for %0d cycles, with no neighbor granting a spill and no tile read back.",
                         oom_stall_cycles);
                $display("  buffer rank           : %0d", rg_rank);
                $display("  on-chip sets used     : %0d / %0d",
                         oom_onchip_used, valueOf(SETS));
                $display("  off-chip pages used   : %0d / %0d",
                         oom_offchip_used, valueOf(OFFCHIP_SETS));
                $display("  virtual pages free    : %0d", vp_freelist.num_free());
                $display("  tiles served to reader: %0d", cnt_tiles_loaded);
                // Split by ownership: a unit can be full of its own stream or of
                // pages it is hosting for neighbours that spilled onto it, and
                // the two mean very different things. Occupancy alone cannot
                // tell them apart (GH #2: the wedged unit looked like it had
                // swallowed 5x its stream, which this breakdown would settle).
                $display("  tiles stored, own      : %0d on-chip + %0d off-chip (off-chip read back: %0d)",
                         cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                         cnt_offchip_tiles_read);
                $display("  tiles spilled to nbrs  : %0d", cnt_tiles_sent_neighbor);
                $display("  tiles hosted for nbrs  : %0d", cnt_tiles_recv_neighbor);
                $display("  This unit is holding more than the fabric can store. If it has served");
                $display("  no tiles at all, suspect its rank: a rank-N buffer releases nothing");
                $display("  until a stop token of level N closes, so if its producer closes groups");
                $display("  below N it will hoard every group instead of draining one at a time");
                $display("  (GH #2: rank 4 fed by a producer closing at st=3).");

`ifdef RTL_FREEZE
                        pw_internal_errors[0].send();
`else
                        $finish(1);
`endif

            end
        end else
            rg_oom_ctr <= 0;
    endrule


    Reg#(UInt#(8)) rg_space_resps_pending     <- mkReg(0);
    Reg#(Bool)     rg_got_space_yes           <- mkConfigReg(False);
    Reg#(Maybe#(Bit#(2))) rg_space_found_dir  <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(8)) rg_repoll_timer            <- mkConfigReg(0);

    Wire#(Maybe#(ChannelMessage)) w_data_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_data_in_accept <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) w_token_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_token_in_accept <- mkDWire(False);

    function Bool isBusyStoring();
        Bool data_pending = isValid(w_data_in_msg);
        Bool partial = False;
        if (rg_next_free matches tagged Valid .nf &&& nf.idx != 0)
            partial = True;
        return (!rg_small_ready && data_pending) || partial;
    endfunction

    // ================================================================
    // VP shadow RegFile initialization
    // ================================================================
    rule init_v2p (!rg_v2p_inited);
        let idx = rg_v2p_init_idx;
        v2p_A.upd(idx, tagged Invalid);
        v2p_B.upd(idx, tagged Invalid);
        v2p_C.upd(idx, tagged Invalid);
        if (idx == fromInteger(valueOf(TOTAL_VP_SPACE) - 1))
            rg_v2p_inited <= True;
        rg_v2p_init_idx <= idx + 1;
    endrule

    rule apply_v2p_write (rg_v2p_inited &&& w_v2p_write_req matches tagged Valid .wr);
        v2p_A.upd(tpl_1(wr), tpl_2(wr));
        v2p_B.upd(tpl_1(wr), tpl_2(wr));
        v2p_C.upd(tpl_1(wr), tpl_2(wr));
    endrule

    EvictListEntry ec_default = EvictListEntry {
        vp: 0, rank: 0, next_set: tagged Invalid, prev_set: tagged Invalid
    };

    rule init_ec (!rg_ec_inited);
        let idx = rg_ec_init_idx;
        ec_A.upd(idx, ec_default);
        ec_member.upd(idx, tagged Invalid);
        if (idx == fromInteger(valueOf(SETS) - 1))
            rg_ec_inited <= True;
        rg_ec_init_idx <= idx + 1;
    endrule

    rule apply_ec_write (rg_ec_inited &&& w_ec_write_req matches tagged Valid .wr);
        ec_A.upd(tpl_1(wr), tpl_2(wr));
    endrule

    // ================================================================
    // VP resolution helpers (per-copy)
    // ================================================================
    function Maybe#(VPMapping) v2p_read_A(VirtualPointer vp) = v2p_A.sub(pack(vp));
    function Maybe#(VPMapping) v2p_read_B(VirtualPointer vp) = v2p_B.sub(pack(vp));
    function Maybe#(VPMapping) v2p_read_C(VirtualPointer vp) = v2p_C.sub(pack(vp));

    function VPMapping resolveA(VirtualPointer vp) = fromMaybe(unpack(0), v2p_read_A(vp));
    function VPMapping resolveB(VirtualPointer vp) = fromMaybe(unpack(0), v2p_read_B(vp));

    // Shared VP resolution wires
    VPMapping w_nf_vp_map = resolveA(fromMaybe(unpack(0), rg_next_free).vp);
    VPMapping w_lw_vp_map = resolveA(fromMaybe(unpack(0), rg_last_written).vp);
    VPMapping w_pending_load_vp_map = resolveB(fromMaybe(unpack(0), rg_next_pending_load).vp);

    Bool owner_next_remote = accum_remote_work.notEmpty
        && (!accum_local_work.notEmpty || rg_owner_prefer_remote);
    PMUNocMsg owner_next_request = unpack(0);
    if (owner_next_remote) owner_next_request = unpack(accum_remote_work.first);
    else if (accum_local_work.notEmpty) owner_next_request = unpack(accum_local_work.first);
    Bool owner_pipeline_slot = rg_accum_owner_state == ACCUM_OWNER_RESPONSE
        && rg_owner_mapping.kind == LOC_ONCHIP && rg_owner_burst < 3;
    Bool owner_lookup_reserved = (rg_accum_owner_state == ACCUM_OWNER_IDLE || owner_pipeline_slot)
        && !rg_owner_yield && (accum_local_work.notEmpty || accum_remote_work.notEmpty);
    // Multiplex the existing cursor lookup; the mapping bank has five ports.
    let w_accum_vp_entry = v2p_read_C(owner_lookup_reserved
        ? owner_next_request.body.loc.vp : rg_accum_cursor.vp);
    VPMapping w_accum_vp_map = fromMaybe(unpack(0), w_accum_vp_entry);
    VPMapping w_accum_tail_map = fromMaybe(unpack(0), v2p_read_C(rg_accum_tail.vp));

    // Owner reads, owner pipeline admission, and resident RMW admission are
    // mutually exclusive. Share their metadata port just as they share BRAM B.
    Bool owner_metadata_read = rg_accum_owner_state == ACCUM_OWNER_READ;
    VPStorageLoc accum_metadata_loc = owner_metadata_read ? rg_owner_request.body.loc
        : owner_lookup_reserved ? owner_next_request.body.loc : rg_accum_cursor;
    VPMapping accum_metadata_map = owner_metadata_read ? rg_owner_mapping : w_accum_vp_map;
    NextKind accum_metadata_kind = readNextKind(onAddr(accum_metadata_map.set, accum_metadata_loc.idx));
    VPReference accum_metadata_next = mem_np.sub(truncate(pack(accum_metadata_map.set)));

    function Action installShuffleCursor(Maybe#(VPStorageLoc) cursor);
        action
            if (cursor matches tagged Valid .loc)
                rg_next_free <= tagged Valid loc;
            else if (rg_prefetch_free matches tagged Valid .pf) begin
                rg_next_free <= tagged Valid pf;
                rg_current_vp_ref <= rg_prefetch_vp_ref;
                rg_prefetch_free <= tagged Invalid;
                rg_prefetch_vp_ref <= tagged Invalid;
            end else
                rg_next_free <= tagged Invalid;
        endaction
    endfunction

    // Restore a bucket's append cursor. Virtual pointers remain stable when a
    // completed page is evicted; never cache its physical set number here.
    function Action selectShuffleBucket(UInt#(7) bucket, Bool keep_unused_page, Bool new_segment);
        action
            rg_shuffle_bucket <= bucket;
            rg_shuffle_context <= True;
            if (rg_shuffle_valid[bucket] == 1) begin
                VPStorageLoc tail_loc = vr_shuffle_tails[bucket];
                LocKind kind = vpLocIsLocal(tail_loc, px, py) ? resolveA(tail_loc.vp).kind : LOC_ONCHIP;
                rg_head <= tagged Valid vpLocToRef(vr_all_row_heads[bucket]);
                rg_last_written <= tagged Valid tail_loc;
                installShuffleCursor(!new_segment && tail_loc.idx < frpsMaxIdx(kind)
                    ? tagged Valid makeVPLoc(tail_loc.x, tail_loc.y, tail_loc.vp, tail_loc.idx + 1)
                    : tagged Invalid);
            end else begin
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                if (!keep_unused_page || !isValid(rg_next_free) || fromMaybe(?, rg_next_free).idx != 0)
                    installShuffleCursor(tagged Invalid);
            end
        endaction
    endfunction

    rule shuffle_accept_mask (rg_shuffle && !rg_shuffle_draining && !rg_shuffle_mask_present
            && !rg_space_req_in_flight && !rg_evicting && !w_reconfiguring
            &&& w_token_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.payload, .st, .t_st}
            &&& payload matches tagged Tag_Tile .bits);
        // Select the 128-bit global index window before validating local width.
        // An empty local window drops this item, including global masks whose
        // selected indices all belong to another shuffle's offset window.
        Bit#(128) mask = truncate(bits >> rg_shuffle_index_offset);
        if ((mask >> rg_shuffle_num_buckets) != 0)

`ifdef RTL_FREEZE
                        pw_internal_errors[1].send();
`else
                        $fatal(1, "shuffle mask exceeds configured bucket count");
`endif

        rg_shuffle_mask_present <= True;
        rg_shuffle_group_open <= True;
        rg_shuffle_index_st <= st;
        rg_shuffle_mask <= mask;
        rg_shuffle_remaining <= mask;
        UInt#(7) bucket = firstShuffleBucket(mask);
        if (mask != 0) selectShuffleBucket(bucket, True, True);
        rg_shuffle_segment_start <= True;
        w_token_in_accept <= True;
    endrule

    // Keep mask publication and acknowledgement outside ordinary PMU rules.
    // Start the read only after the consumer has accepted its bucket selector.
    rule shuffle_announce_bucket (rg_shuffle && rg_shuffle_draining && !rg_shuffle_reading
            && !rg_shuffle_announced && !isValid(rg_shuffle_index_out));
        UInt#(7) bucket = firstShuffleBucket(rg_shuffle_valid);
        Bool final_bucket = (rg_shuffle_valid & ~(1 << bucket)) == 0;
        StopToken stop = final_bucket ? rg_shuffle_region_st - (rg_rank - 1) : 0;
        TileSt tile_stop = final_bucket ? rg_shuffle_region_t_st - (rg_shuffle_logical_rank - 1) : 0;
        Bit#(128) mask = 1 << bucket;
        rg_shuffle_index_out <= tagged Valid pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(mask), stop, tile_stop),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
        });
    endrule

    rule shuffle_ack_index (pw_shuffle_index_ack);
        if (isValid(rg_shuffle_index_out)) begin
            rg_shuffle_index_out <= tagged Invalid;
            rg_shuffle_announced <= True;
        end else
            rg_token_et_pending[1] <= False;
    endrule

    rule shuffle_drop_item (rg_shuffle && rg_shuffle_mask_present && rg_shuffle_mask == 0
            && !rg_shuffle_draining && !w_reconfiguring
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.payload, .st, .t_st}
            &&& payload matches tagged Tag_Tile .bits);
        w_data_in_accept <= True;
        rg_shuffle_logical_start <= st >= rg_rank - rg_shuffle_logical_rank;
        if (st >= rg_rank - 1) begin
            if (st - (rg_rank - 1) != rg_shuffle_index_st)

`ifdef RTL_FREEZE
                        pw_internal_errors[2].send();
`else
                        $fatal(1, "shuffle input and index stop levels do not match");
`endif

            rg_shuffle_mask_present <= False;
        end
        if (st >= rg_rank) begin
            if (st == maxBound || t_st == maxBound)

`ifdef RTL_FREEZE
                        pw_internal_errors[3].send();
`else
                        $fatal(1, "shuffle stop level overflow");
`endif

            if (rg_shuffle_valid == 0)

`ifdef RTL_FREEZE
                        pw_internal_errors[4].send();
`else
                        $fatal(1, "entirely empty shuffle groups are unsupported");
`endif

            rg_shuffle_draining <= True;
            rg_shuffle_region_st <= st;
            rg_shuffle_region_t_st <= t_st;
            rg_shuffle_context <= False;
        end
    endrule

    rule shuffle_begin_bucket (rg_shuffle && rg_shuffle_draining && !rg_shuffle_reading && rg_shuffle_announced
            && !isValid(rg_next_to_dequeue) && !isValid(rg_next_pending_load)
            && !rg_emit_cooldown && !isValid(rg_pending_nk_none_on[0])
            && !isValid(rg_pending_nk_none_oc[0]));
        UInt#(7) bucket = firstShuffleBucket(rg_shuffle_valid);
        VPStorageLoc head_loc = vr_all_row_heads[bucket];
        rg_shuffle_bucket <= bucket;
        rg_shuffle_reading <= True;
        pw_shuffle_reset_final.send();
        rg_shuffle_read_tail <= vr_shuffle_tails[bucket];
        rg_shuffle_read_final_tile <= vr_shuffle_final_tile[bucket];
        Bool final_bucket = (rg_shuffle_valid & ~(1 << bucket)) == 0;
        rg_shuffle_out_st <= final_bucket ? rg_shuffle_region_st + 1 : rg_rank;
        rg_shuffle_out_t_st <= final_bucket ? rg_shuffle_region_t_st + 1 : rg_shuffle_logical_rank;
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: head_loc.x, y: head_loc.y, vp: head_loc.vp, idx: head_loc.idx,
            dealloc: True, st: 0 };
        rg_next_pending_load <= tagged Valid head_loc;
    endrule

    // ================================================================
    // Apply buffered reconfiguration
    // ================================================================
    // ================================================================
    // Apply link updates
    // ================================================================
    // A matching patch must resolve after the eviction publishes its new
    // mapping. Reg reads still see the old mapping in do_eviction_complete's
    // cycle, so retain this FIFO entry while the matching eviction is active.
    rule apply_link_update (link_upd_fifo.notEmpty
            && (!rg_evicting || linkUpdatePrevVP(link_upd_fifo.first) != rg_evict_vp));
        LinkUpdLocal u = unpack(link_upd_fifo.first);
        link_upd_fifo.deq;
        let prev_entry = v2p_read_C(u.prev_vp);
        if (!isValid(prev_entry))

`ifdef RTL_FREEZE
                        pw_internal_errors[5].send();
`else
                        $fatal(1, "PMU[%0d,%0d] apply_link_update: unmapped VP %0d", px, py, u.prev_vp);
`endif

        VPMapping prev_map = fromMaybe(unpack(0), prev_entry);
        if (prev_map.kind == LOC_OFFCHIP) begin
            // A pending NONE for this frame must not outlive the patch
            // (same clobber hazard as the local store path, GH #2).
            cancelPendingNkNoneOc(ocAddr(prev_map.set, u.prev_idx));
            oc_nk_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: ocAddr(prev_map.set, u.prev_idx), datain: u.kind
            });
            if (u.kind == NEXT_SET)
                oc_np_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: truncate(pack(prev_map.set)), datain: u.next_ref
                });
        end else begin
            cancelPendingNkNoneOn(onAddr(prev_map.set, u.prev_idx));
            writeNextKind(onAddr(prev_map.set, u.prev_idx), u.kind);

            if (u.kind == NEXT_SET) begin
                mem_np.upd(truncate(pack(prev_map.set)), u.next_ref);
            end
        end
    endrule

    rule drain_emit_nk_none (rg_emit_cooldown);
        if (rg_pending_nk_none_on[0] matches tagged Valid .addr) begin
            writeNextKind(addr, NEXT_NONE);
            rg_pending_nk_none_on[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_EMIT_ON addr=%0d", $time, px, py, addr));
        end
        if (rg_pending_nk_none_oc[0] matches tagged Valid .addr) begin
            oc_nk_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: addr, datain: NEXT_NONE
            });
            rg_pending_nk_none_oc[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_EMIT_OC addr=%0d", $time, px, py, addr));
        end
        rg_emit_cooldown <= False;
    endrule

    (* preempts = "drain_emit_nk_none, apply_link_update" *)
    (* preempts = "apply_link_update, apply_pending_nk_none" *)
    rule apply_pending_nk_none (!rg_emit_cooldown
                                && (isValid(rg_pending_nk_none_on[0]) || isValid(rg_pending_nk_none_oc[0])));
        if (rg_pending_nk_none_on[0] matches tagged Valid .addr) begin
            writeNextKind(addr, NEXT_NONE);
            rg_pending_nk_none_on[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_APPLY_ON addr=%0d", $time, px, py, addr));
        end
        if (rg_pending_nk_none_oc[0] matches tagged Valid .addr) begin
            oc_nk_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: addr, datain: NEXT_NONE
            });
            rg_pending_nk_none_oc[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_APPLY_OC addr=%0d", $time, px, py, addr));
        end
    endrule

    // ================================================================
    // Drain overflow register into patch FIFO (from start_eviction's 2nd patch)
    // ================================================================
    rule drain_ec_patch_overflow (rg_ec_patch_overflow matches tagged Valid .bits);
        fifo_ec_patch.enq(bits);
        rg_ec_patch_overflow <= tagged Invalid;
    endrule

    // ================================================================
    // Apply deferred evict_chain field patches (prev_set and/or next_set)
    // ================================================================
    rule apply_ec_patch (fifo_ec_patch.notEmpty);
        EcPatch patch = unpack(fifo_ec_patch.first);
        fifo_ec_patch.deq;
        EvictListEntry entry = ec_read_A(patch.target);
        ec_write(patch.target, EvictListEntry {
            vp: entry.vp, rank: entry.rank,
            next_set: isValid(patch.new_next_set) ? fromMaybe(?, patch.new_next_set) : entry.next_set,
            prev_set: isValid(patch.new_prev_set) ? fromMaybe(?, patch.new_prev_set) : entry.prev_set
        });
    endrule

    // rule full_fifo_evict_print;
    //     $display("PMU[%0d,%0d] fifo_evict_remove: %0d", px, py, !fifo_evict_remove.notFull);
    // endrule

    // ================================================================
    // Eagerly unlink a freed on-chip set from the eviction chain
    // ================================================================
    (* preempts = "apply_evict_remove, apply_ec_patch" *)
    (* preempts = "apply_evict_remove, drain_ec_patch_overflow" *)
    rule apply_evict_remove (fifo_evict_remove.notEmpty
            && !fifo_ec_patch.notEmpty && !isValid(rg_ec_patch_overflow));
        PMUSetId s = fifo_evict_remove.first;
        fifo_evict_remove.deq;
        EvictListEntry entry = ec_read_A(s);
        if (ec_member.sub(ec_idx(s)) != tagged Valid entry.vp)

`ifdef RTL_FREEZE
                        pw_internal_errors[6].send();
`else
                        $fatal(1, "eviction removal lost membership");
`endif


        if (!isValid(entry.prev_set))
            evict_head[entry.rank] <= entry.next_set;
        else begin
            PMUSetId prev = fromMaybe(?, entry.prev_set);
            EvictListEntry prev_entry = ec_read_A(prev);
            ec_write(prev, EvictListEntry {
                vp: prev_entry.vp, rank: prev_entry.rank,
                next_set: entry.next_set, prev_set: prev_entry.prev_set
            });
        end

        if (entry.next_set matches tagged Valid .nxt)
            fifo_ec_patch.enq(pack(EcPatch {
                target: nxt,
                new_prev_set: tagged Valid entry.prev_set,
                new_next_set: tagged Invalid
            }));
        ec_member.upd(ec_idx(s), tagged Invalid);
        // Retain the physical lease until its old links have been unlinked.
        freelist.free_safe(s);
    endrule

    // ================================================================
    // Insert neighbor-stored sets into eviction chain (deferred)
    // ================================================================
    (* preempts = "apply_evict_remove, apply_nbr_evict_insert" *)
    (* preempts = "apply_nbr_evict_insert, apply_ec_patch" *)
    (* preempts = "apply_nbr_evict_insert, drain_ec_patch_overflow" *)
    rule apply_nbr_evict_insert (fifo_nbr_evict_insert.notEmpty);
        let tup = fifo_nbr_evict_insert.first;
        fifo_nbr_evict_insert.deq;
        PMUSetId phys_set = tpl_1(tup);
        StopToken evict_rank = unpack(extend(pack(tpl_2(tup))));
        VirtualPointer vp = tpl_3(tup);
        if (evict_rank < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
            if (isValid(ec_member.sub(ec_idx(phys_set)))
                || evict_head[evict_rank] == tagged Valid phys_set)

`ifdef RTL_FREEZE
                        pw_internal_errors[7].send();
`else
                        $fatal(1, "duplicate neighbor eviction membership");
`endif

            ec_member.upd(ec_idx(phys_set), tagged Valid vp);
            ec_write(phys_set, EvictListEntry {
                vp: vp,
                rank: evict_rank,
                next_set: evict_head[evict_rank],
                prev_set: tagged Invalid
            });
            if (evict_head[evict_rank] matches tagged Valid .old_head)
                fifo_ec_patch.enq(pack(EcPatch {
                    target: old_head,
                    new_prev_set: tagged Valid (tagged Valid phys_set),
                    new_next_set: tagged Invalid
                }));
            evict_head[evict_rank] <= tagged Valid phys_set;
        end
    endrule

    // ================================================================
    // Free pending VPs
    // ================================================================
    rule drain_pending_vp_free (fifo_pending_vp_free.notEmpty);
                            //    &&& (!isValid(rg_next_free) ||
                            //         fromMaybe(?, rg_next_free).vp != fifo_pending_vp_free.first));
        VirtualPointer vp = fifo_pending_vp_free.first;
        // $display("[%0t] DBG PMU[%0d,%0d] VP_FREE: vp=%0d", $time, px, py, vp);
        vp_freelist.free_safe(vp);
        v2p_write(pack(vp), tagged Invalid);
        fifo_pending_vp_free.deq;
    endrule

    // rule display_vp_free (fifo_pending_vp_free.notEmpty);
    //     $display("[%0t] DBG PMU[%0d,%0d] VP_FREE IS NOT EMPTY: vp=%0d", $time, px, py, fifo_pending_vp_free.first);
    // endrule

    // The first reclaimed SRAM page may already be reserved by prefetch.
    // Promote it rather than filling an unused slow-tier spare first.
    rule accum_promote_prefetch (isValid(rg_accum_rank) && !rg_evicting
            && !w_reconfiguring && !w_restoring
            &&& rg_next_free matches tagged Valid .spare
            &&& spare.idx == 0
            &&& (!vpLocIsLocal(spare, px, py) || w_nf_vp_map.kind == LOC_OFFCHIP)
            &&& rg_prefetch_free matches tagged Valid .resident
            &&& rg_prefetch_free_map.kind == LOC_ONCHIP);
        if (vpLocIsLocal(spare, px, py)) begin
            oc_freelist.free_safe(w_nf_vp_map.set);
            fifo_pending_vp_free.enq(spare.vp);
        end else
            fifo_pending_remote_dealloc.enq(vpLocToRef(spare));
        rg_next_free <= tagged Valid resident;
        rg_current_vp_ref <= rg_prefetch_vp_ref;
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
    endrule

    // Return an unused off-chip spare when ordinary local allocation can resume.
    (* preempts = "accum_promote_prefetch, phase6b_prefer_onchip" *)
    rule phase6b_prefer_onchip ((!rg_small_requested || rg_small_ready) &&& !w_reconfiguring &&& rg_next_free matches tagged Valid .nf
                                &&& nf.idx == 0
                                &&& vpLocIsLocal(nf, px, py)
                                &&& w_nf_vp_map.kind == LOC_OFFCHIP
                                &&& !freelist.is_empty()
                                &&& !isValid(rg_next_to_dequeue));
        VPMapping nf_map = w_nf_vp_map;
        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP->ONCHIP: returning unused offchip set=%0d",
                 $time, px, py, nf_map.set));
        oc_freelist.free_safe(nf_map.set);
        rg_next_free <= tagged Invalid;
        rg_current_vp_ref <= tagged Invalid;
        // $display("[%0t] DBG PMU[%0d,%0d] VP_ENQ(prefer_onchip): vp=%0d", $time, px, py, nf.vp);
        fifo_pending_vp_free.enq(nf.vp);
    endrule

    function StopToken effectiveEvictRank() = isValid(rg_priority) ? unpack(truncate(pack(fromMaybe(0, rg_priority)))) : rg_rank;

    // NON-PARALLEL accumulator boundaries, mirroring dfsim accum_ingest
    // (buffer.rs): the CONFIGURED accum_rank is one above the stop-token
    // levels being compared. drain_at = max(ar-1, 1) (finalize + emit
    // st-1), subpiece_at = drain_at-1 (rewind the RMW cursor). The same
    // config value feeds both dfsim and this PMU (downtiler emits it
    // once), so the thresholds MUST match dfsim's or the two simulators
    // fold different levels: with the old drain-at-ar convention an
    // op_accum PMU (rank=2, accum_rank=4) never saw its st=3 group
    // closes and RMW-collapsed the whole stream into one group (GH
    // batch regression: elasticy wrote 4 tiles where dfsim wrote 16).
    // Scoped to the non-parallel path; parallel (PmuThenScatter) accum
    // uses `ar` directly for its drain threshold.
    function StopToken npDrain(StopToken ar) = (ar >= 2) ? (ar - 1) : 1; // dfsim drain_at
    function StopToken npSub(StopToken ar)   = (ar >= 3) ? (ar - 2) : 0; // dfsim subpiece_at

    // Does the pooled accumulator collapse a whole chunk onto ONE result tile?
    //
    // accum_rank 2 -> npDrain == 1: the chunk close is itself the drain, so the
    //   chunk reduces to a single tile. The pool sums it in rg_small_sum and
    //   writes that one tile at frame 0; nothing else in the PMU is involved.
    // accum_rank 3 -> npDrain == 2: the chunk close only ends the FILL pass and
    //   the drain sits one level up, so a whole chunk of partial sums stays
    //   live. For framing, link chaining and read chaining the pool must then
    //   treat the set exactly like an ordinary buffered chunk; the existing
    //   phase7_accum_rmw_* / phase7_accum_drain_* rules reduce it in place.
    //
    // Guarding the pool's one-tile assumptions on this (rather than on
    // isValid(rg_accum_rank)) is what lets grouped accumulation reuse the
    // reservation without changing the accumulate machinery itself.
    Bool small_accum_collapses = isValid(rg_accum_rank)
                                 && npDrain(fromMaybe(0, rg_accum_rank)) <= 1;

    // ================================================================
    // Store tile
    // ================================================================
    // During the previous chunk's link-finalization cycle, a fresh local
    // nonterminal first tile needs only the data port. Keep this rule separate
    // so it has no potential metadata-bank or cooldown-register writes.
    rule phase7_store_during_cooldown (!rg_small_requested &&&
            rg_emit_cooldown && !rg_evicting && !w_reconfiguring && !w_restoring
            && !rg_shuffle
            && !isValid(rg_accum_rank) && !rg_parallel_active && !rg_passthrough
            && !rg_release_on_et && !rg_data_stream_closed
            && !isValid(rg_last_written) && !isValid(rg_head)
            &&& rg_next_free matches tagged Valid .loc
            &&& loc.idx == 0 &&& vpLocIsLocal(loc, px, py)
            &&& w_nf_vp_map.kind == LOC_ONCHIP
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
            &&& inner_data matches tagged Tag_Tile .tile_data
            &&& st_val < rg_rank);
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: onAddr(w_nf_vp_map.set, 0),
            datain: pack(PMUTaggedTile { t: tile_data, st: st_val, t_st: t_st_val, et: 0 })
        });
        rg_pending_nk_none_on[1] <= tagged Valid onAddr(w_nf_vp_map.set, 0);
        rg_last_stored_loc <= tagged Valid loc;
        rg_last_store_retired[1] <= False;
        rg_last_written <= tagged Valid loc;
        rg_head <= tagged Valid vpLocToRef(loc);
        rg_next_free <= tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, 1);
        rg_last_store_st <= st_val;
        rg_last_store_t_st <= t_st_val;
        cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
        w_data_in_accept <= True;
        `PMU_L1(("[%0t] PMU[%0d,%0d] STORE_COOLDOWN_OVERLAP vp=%0d", $time, px, py, loc.vp));
    endrule

    rule small_check_capacity (rg_small_setup && !rg_small_checked && !w_reconfiguring);
        if (freelist.num_free() >= rg_small_slots
            && vp_freelist.num_free() >= zeroExtend(rg_small_slots))
        begin
            rg_small_checked <= True;
            // The pool issues repeats as chained reads, retaining per-read metadata.
            rg_internal_repeat_max <= 0;
        end
        else begin
            rg_small_requested <= False;
            rg_small_setup <= False;
        end
    endrule

    rule small_reserve (rg_small_setup && rg_small_checked && !w_reconfiguring);
        let phys <- freelist.alloc();
        let virt <- vp_freelist.alloc();
        if (phys matches tagged Valid .ps &&& virt matches tagged Valid .vp) begin
            v2p_write(pack(vp), tagged Valid VPMapping {kind: LOC_ONCHIP, set: ps});
            mem_nk_head.upd(truncate(pack(ps)), small_accum_collapses ? NEXT_NONE : NEXT_FRAME);
            mem_nk_body.upd(onAddr(ps, truncate(rg_small_length - 1)), NEXT_NONE);
            // The small pool initializes its links directly and may reuse a
            // formerly leased page. It no longer has a pending hosted tail.
            w_publish_hosted_tail <= 1 << pack(ps);
            small_free.enq(makeVPLoc(px, py, vp, 0));
            small_reservations.upd(truncate(pack(rg_small_count)), tuple2(vp, ps));
            rg_small_count <= rg_small_count + 1;
            cnt_sets_allocated <= cnt_sets_allocated + 1;
            if (rg_small_count + 1 == rg_small_slots) begin
                rg_small_setup <= False;
                rg_small_ready <= True;
            end
        end else
`ifdef RTL_FREEZE
                        pw_internal_errors[8].send();
`else
                        $fatal(1, "small-chunk reservation lost capacity during setup");
`endif

    endrule

    rule small_store (rg_small_ready && !rg_small_releasing && !w_reconfiguring && !w_restoring
                  &&& !(isValid(rg_accum_rank) && rg_accum_filled)
                  &&& w_data_in_msg matches tagged Valid .cm
                  &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                  &&& inner_data matches tagged Tag_Tile .tile_data
                  &&& (rg_small_store_idx != truncate(rg_small_length - 1) || !isValid(rg_pending_token_out[0])));
        VPStorageLoc head = small_free.first;
        VPMapping mapping = resolveA(head.vp);
        PMUFrameId idx = rg_small_store_idx;
        Bool last = idx == truncate(rg_small_length - 1);
        StopEval se = processStopToken(st_val, rg_rank);
        if (se.emit != last)

`ifdef RTL_FREEZE
                        pw_internal_errors[9].send();
`else
                        $fatal(1, "small-chunk size_hint mismatch: boundary=%0d idx=%0d length=%0d", se.emit, idx, rg_small_length);
`endif

        // collapse: accum_rank 2, the chunk reduces to one tile here.
        // fill:     accum_rank 3, store the chunk verbatim and let the ordinary
        //           accumulate rules reduce it in place across the group. The
        //           fill must store exactly what phase7_store would have
        //           (store_st = st_val), because phase7_accum_rmw_rsp carries
        //           old_tt.st through every subsequent chunk.
        Bool collapse = small_accum_collapses;
        Bool fill     = isValid(rg_accum_rank) && !collapse;
        Tile value = collapse && idx != 0 ? add_tile(rg_small_sum, tile_data) : tile_data;
        StopToken stored_st = collapse ? (last ? st_val - 1 : se.new_st)
                                       : (fill ? st_val : se.new_st);
        TileSt stored_t_st = collapse && rg_accum_reduces_t_st ? satSubTileSt(t_st_val, 1) : t_st_val;
        PMUFrameId stored_idx = collapse ? 0 : idx;
        PMUTaggedTile tt = PMUTaggedTile {t: value, st: stored_st, t_st: stored_t_st, et: 0};
        if (!collapse || last) begin
            mem_bram.portA.request.put(BRAMRequest {write: True, responseOnWrite: False,
                address: onAddr(mapping.set, stored_idx), datain: pack(tt)});
            rg_last_stored_loc <= tagged Valid makeVPLoc(px, py, head.vp, stored_idx);
            rg_last_store_retired[1] <= False;
            rg_last_store_st <= stored_st;
            rg_last_store_t_st <= stored_t_st;
            cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
        end
        rg_small_sum <= value;
        w_data_in_accept <= True;
        rg_small_store_idx <= last ? 0 : idx + 1;
        if (rg_data_stream_closed) begin
            rg_data_stream_closed <= False;
            rg_et_last_loc <= tagged Invalid;
            rg_release_closed <= False;
        end
        if (last) begin
            small_free.deq;
            if (fill) begin
                rg_accum_cursor <= head;
                rg_accum_tail <= vpRefToLoc(vpLocToRef(head), stored_idx);
                rg_accum_dirty <= True;
                rg_accum_head   <= vpLocToRef(head);
                rg_accum_filled <= True;
            end else begin
                rg_pending_token_out[0] <= tagged Valid TokenOut {
                    head: vpLocToRef(head), st: stored_st, t_st: stored_t_st, et: 0};
                cnt_tokens_out <= cnt_tokens_out + 1;
            end
            cnt_lines_written <= cnt_lines_written + 1;
            cnt_local_lines_written <= cnt_local_lines_written + 1;
        end
    endrule

    // Keep readiness and execution on the same stop/emit calculation. In
    // particular, parallel fill, singleton accumulation, passthrough, shuffle,
    // and release-on-End do not all consume the ordinary token slot alike.
    function PMUStoreControl storeControl(StopToken st);
        Bool accum_active = isValid(rg_accum_rank);
        StopToken ar = fromMaybe(0, rg_accum_rank);
        Bool fill = accum_active && !rg_accum_filled && !rg_parallel_active
                    && st < npDrain(ar);
        Bool singleton = accum_active && !rg_accum_filled
                         && st >= (rg_parallel_active ? ar : npDrain(ar));
        StopToken store_st = singleton ? st - 1 : st;
        StopToken eff_rank = rg_parallel_active
            ? (rg_parallel_linear_to_blocked ? 1 : 2)
            : (accum_active ? npSub(ar) : rg_rank);
        StopEval se = processStopToken(store_st, eff_rank);
        if (rg_release_on_et)
            se = StopEval { new_st: store_st, emit: se.emit && !rg_release_closed };
        return PMUStoreControl {
            is_accum_fill: fill, singleton_accum_term: singleton,
            store_st: store_st, stop: se,
            emit_now: se.emit && !rg_passthrough && !rg_shuffle
        };
    endfunction

    function Bool storeRemoteUpdateReady(VPStorageLoc loc);
        Bool ready = True;
        if (rg_last_written matches tagged Valid .prev) begin
            if (loc.idx == 0 && !vpLocIsLocal(prev, px, py)) begin
                let dir = routingDirection(px, py, prev.x, prev.y);
                ready = False;
                if (dir matches tagged Valid .d)
                    ready = fifo_out_upd[pack(d)].notFull;
            end
        end
        return ready;
    endfunction

    // GH #77: a rule that fires without committing still wins arbitration.
    // Do not let a blocked store starve eviction patches or deferred NEXT_NONE
    // writes, which can backpressure deallocation and output retirement.
    // Method readiness remains implicit; off-chip demand is registered
    // independently in snapshot_oc_wr_credit_wanted, not derived from this grant.
    function Bool storeCanCommit(StopToken st, VPStorageLoc loc);
        PMUStoreControl ctl = storeControl(st);
        Bool token_ready = !(ctl.emit_now && !ctl.is_accum_fill
                             && isValid(rg_pending_token_out[0]));
        Bool destination_ready = vpLocIsLocal(loc, px, py)
            ? (w_nf_vp_map.kind == LOC_ONCHIP || oc_wr_grant_w)
            : noc_out_fifo.notFull;
        return token_ready && storeRemoteUpdateReady(loc) && destination_ready;
    endfunction

    (* preempts = "phase7_store, phase6b_prefer_onchip" *)
    // Retired pages must leave the eviction chain even under continuous stores.
    // Otherwise the removal queue fills and backpressures read retirement.
    (* descending_urgency = "apply_evict_remove, phase7_store" *)
    (* preempts = "phase7_store, apply_nbr_evict_insert" *)
    (* descending_urgency = "phase7_store, apply_ec_patch" *)
    (* preempts = "phase7_store, drain_ec_patch_overflow" *)
    (* preempts = "phase7_store, apply_pending_nk_none" *)
    (* preempts = "accum_promote_prefetch, phase7_store" *)
    rule phase7_store (rg_accum_owner_state == ACCUM_OWNER_IDLE &&& !rg_small_requested &&& w_data_in_msg matches tagged Valid .cm
                       &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                       &&& inner_data matches tagged Tag_Tile .tile_data
                       &&& rg_next_free matches tagged Valid .nf_guard
                       &&& storeCanCommit(st_val, nf_guard)
                       &&& !(isValid(rg_accum_rank) && !rg_parallel_active
                            && nf_guard.idx == 0
                            && (!vpLocIsLocal(nf_guard, px, py) || w_nf_vp_map.kind == LOC_OFFCHIP)
                            && rg_accum_reclaim_grace != 0)
                       &&& !rg_evicting
                       &&& !rg_emit_cooldown
                       &&& !(isValid(rg_accum_rank) && rg_accum_filled)
                       &&& !(rg_parallel_active && rg_par_matrix_buffered)
                       &&& (!rg_shuffle || (rg_shuffle_mask != 0 && !rg_shuffle_draining))
                       &&& !w_reconfiguring &&& !w_restoring);
        Tile store_tile = tile_data;
        PMUStoreControl control = storeControl(st_val);

        Bool accum_active    = isValid(rg_accum_rank);
        StopToken accum_ar   = fromMaybe(0, rg_accum_rank);
        Bool accum_fill_pass = accum_active && !rg_accum_filled;
        Bool par_accum       = accum_active && rg_parallel_active;
        // Parallel (PmuThenScatter) accum: the fill pass must run through the
        // normal head-capture/store path so vr_all_row_heads is populated for the
        // B2L read, and fill "completes" only at the matrix terminator (not at
        // every sub-block). So is_accum_fill -- which selects the dedicated
        // fill-complete branch and the virtual RMW traversal -- is restricted
        // to the non-parallel path. Parallel fill-pass set recording and the
        // matrix-terminator -> rg_accum_filled transition are handled explicitly.
        Bool is_accum_fill = control.is_accum_fill;
        // Matrix terminator of the fill copy: the level just below the reduce
        // axis (accum_rank). For parallel accum this is where the fill completes.
        Bool par_accum_matrix_term = par_accum && accum_fill_pass
                                     && st_val + 1 >= fromMaybe(0, rg_accum_rank);

        // Singleton accumulation group: a reduced dimension with a single
        // sub-piece whose terminator closes the accum dim directly
        // (st_val >= accum_rank). The fill never "completes" (rg_accum_filled
        // stays False, since that requires a sub-piece boundary with
        // st < accum_rank), so the reducing drain rule
        // (phase7_accum_drain_req, guarded on rg_accum_filled) never fires and
        // the terminator falls through to this plain store/emit path. dfsim's
        // accum_ingest collapses such groups unconditionally; mirror its
        // reduction here so the singleton level is actually removed: apply the
        // same stop-token transform as phase7_accum_drain_{req,rsp}
        // (st -> st - accum_rank + 2; and, when the accumulator collapses a
        // logical dim, t_st -> t_st - 1). Without this the singleton level
        // survives downstream (observed [1,2,16,1,2,2] not reduced to
        // [1,2,16,2,2], which then mismatches a BinaryMap operand and $fatals).
        // Singleton accumulation group: a reduced axis with a single sub-piece
        // whose terminator closes the accum dim directly (st_val >= accum_rank).
        // The fill never "completes" (rg_accum_filled stays False), so the
        // reducing drain (phase7_accum_drain_req) never fires and the terminator
        // falls through this plain store/emit path. Collapse the reduced level
        // here so a size-1 axis reduces just like a size>1 one: reduce the rank
        // by one (st -> st_val - 1) and, when this accumulator collapses a
        // logical dim, t_st -> t_st - 1.
        // Non-parallel singleton uses the oracle drain boundary (max(ar-1,1));
        // the parallel (PmuThenScatter) path keeps its drain-at-rank threshold so
        // its B2L fill st=2 (matrix close) is NOT mistaken for a singleton close.
        Bool singleton_accum_term = control.singleton_accum_term;
        StopToken store_st = control.store_st;
        TileSt store_t_st = (singleton_accum_term && rg_accum_reduces_t_st)
                                ? satSubTileSt(t_st_val, 1)
                                : t_st_val;

        VPStorageLoc loc = nf_guard;
        PMUTaggedTile tt = PMUTaggedTile { t: store_tile, st: store_st, t_st: store_t_st, et: 0 };
        // Parallel PMUs must capture a head at the reblock head-unit boundary,
        // not at the configured bufferize rank: a row (st>=1) for linear->blocked
        // and a sub-block (st>=2) for blocked->linear. Using the configured rank
        // (e.g. 3) under-captures heads and the strided read deadlocks.
        StopEval se = control.stop;
        // Release-on-end-token (GH #8): the whole stream is one chunk. Tiles keep
        // their natural stop levels; the chunk closes on EITHER trigger. Keep the
        // emit that processStopToken just computed -- with eff_rank == maxBound it
        // is exactly the "st == maxBound" max-rank arm -- and let the trailing
        // Tag_EndToken beat supply the other arm (phase7_close_on_end_token).
        // Overwriting se wholesale here used to discard the max-rank arm.
        // Passthrough is one continuous stream, not rank-sized chunks.
        // Preserve natural boundaries on both store and read paths.
        tt.st = rg_passthrough ? store_st : se.new_st;
        // Singleton reduce group: collapse exactly one level on the terminator
        // (oracle out_st = in_st - 1), independent of eff_rank's re-reduction.
        if (singleton_accum_term) tt.st = (st_val >= 1) ? (st_val - 1) : 0;

        // Passthrough appends one continuous linked list: never "emit" a chunk (so the
        // stream is not chopped into per-rank sub-streams and never gates on the token
        // slot). set_complete then follows only the natural set-full boundary below.
        Bool emit_now = control.emit_now;
        if (rg_shuffle) begin
            tt.st = min(st_val, rg_rank - 1);
            tt.t_st = min(t_st_val, rg_shuffle_logical_rank - 1);
        end

        Bool token_blocked = emit_now && !is_accum_fill && isValid(rg_pending_token_out[0]);
        Bool is_local = vpLocIsLocal(loc, px, py);
        VPMapping loc_map = is_local ? w_nf_vp_map
                                     : VPMapping { kind: LOC_ONCHIP, set: 0 };

        Bool remote_upd_ok = storeRemoteUpdateReady(loc);

        Bool updated_mem = False;

        if (!token_blocked && remote_upd_ok && is_local) begin
            if (loc_map.kind == LOC_ONCHIP) begin
                mem_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: onAddr(loc_map.set, loc.idx),
                    datain: pack(tt)
                });
                rg_pending_nk_none_on[1] <= tagged Valid onAddr(loc_map.set, loc.idx);

                if (loc.idx > 0) begin
                    writeNextKind(onAddr(loc_map.set, loc.idx - 1), NEXT_FRAME);
                end else if (rg_last_written matches tagged Valid .lw) begin
                    if (vpLocIsLocal(lw, px, py)) begin
                        VPMapping lw_map = w_lw_vp_map;
                        if (lw_map.kind == LOC_ONCHIP) begin
                            writeNextKind(onAddr(lw_map.set, lw.idx), NEXT_SET);
                            mem_np.upd(truncate(pack(lw_map.set)), vpLocToRef(loc));
                            `PMU_L1(("[%0t] PMU[%0d,%0d] LINK_SET on->on: prev vp=%0d idx=%0d set=%0d -> next vp=%0d",
                                     $time, px, py, lw.vp, lw.idx, lw_map.set, loc.vp));
                        end else begin
                            // Off-chip predecessor of an on-chip page: this
                            // store refreshes only the ON-chip pending, so a
                            // stale OFF-chip pending for lw's frame must be
                            // cancelled or it clobbers this NEXT_SET later.
                            cancelPendingNkNoneOc(ocAddr(lw_map.set, lw.idx));
                            oc_nk_bram.portA.request.put(BRAMRequest {
                                write: True, responseOnWrite: False,
                                address: ocAddr(lw_map.set, lw.idx), datain: NEXT_SET
                            });
                            oc_np_bram.portA.request.put(BRAMRequest {
                                write: True, responseOnWrite: False,
                                address: truncate(pack(lw_map.set)), datain: vpLocToRef(loc)
                            });
                        end
                    end else begin
                        let udir = routingDirection(px, py, lw.x, lw.y);
                        if (udir matches tagged Valid .udd)
                            fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, lw, vpLocToRef(loc), lw.x, lw.y)));
                    end
                end

                updated_mem = True;
            end else begin
                if (oc_wr_grant_w) begin
                    oc_bram.portA.request.put(BRAMRequest {
                        write: True, responseOnWrite: False,
                        address: ocAddr(loc_map.set, loc.idx), datain: tt
                    });
                    rg_pending_nk_none_oc[1] <= tagged Valid ocAddr(loc_map.set, loc.idx);

                    if (loc.idx > 0) begin
                        oc_nk_bram.portA.request.put(BRAMRequest {
                            write: True, responseOnWrite: False,
                            address: ocAddr(loc_map.set, loc.idx - 1), datain: NEXT_FRAME
                        });
                    end else if (rg_last_written matches tagged Valid .lw) begin
                        if (vpLocIsLocal(lw, px, py)) begin
                            VPMapping lw_map = w_lw_vp_map;
                            if (lw_map.kind == LOC_ONCHIP) begin
                                // On-chip predecessor of an OFF-chip page:
                                // this is the on->off quota-full transition.
                                // This store refreshes only the OFF-chip
                                // pending; cancel the stale ON-chip pending
                                // for lw's frame or its deferred NONE later
                                // clobbers this NEXT_SET (GH #2 wedge #2).
                                cancelPendingNkNoneOn(onAddr(lw_map.set, lw.idx));
                                writeNextKind(onAddr(lw_map.set, lw.idx), NEXT_SET);
                                mem_np.upd(truncate(pack(lw_map.set)), vpLocToRef(loc));
                                `PMU_L1(("[%0t] PMU[%0d,%0d] LINK_SET on->oc: prev vp=%0d idx=%0d set=%0d -> next vp=%0d",
                                         $time, px, py, lw.vp, lw.idx, lw_map.set, loc.vp));
                            end else begin
                                oc_nk_bram.portA.request.put(BRAMRequest {
                                    write: True, responseOnWrite: False,
                                    address: ocAddr(lw_map.set, lw.idx), datain: NEXT_SET
                                });
                                oc_np_bram.portA.request.put(BRAMRequest {
                                    write: True, responseOnWrite: False,
                                    address: truncate(pack(lw_map.set)), datain: vpLocToRef(loc)
                                });
                            end
                        end else begin
                            let udir = routingDirection(px, py, lw.x, lw.y);
                            if (udir matches tagged Valid .udd)
                                fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, lw, vpLocToRef(loc), lw.x, lw.y)));
                        end
                    end

                    updated_mem = True;
                end
            end
        end else if (!token_blocked && remote_upd_ok && !is_local && noc_out_fifo.notFull) begin
            noc_out_fifo.enq(pack(msgStore(px, py, loc, tt, tagged Invalid, loc.x, loc.y, rg_shuffle ? st_val >= rg_rank - 1 : emit_now, effectiveEvictRank())));
            if (loc.idx == 0 &&& rg_last_written matches tagged Valid .lw) begin
                if (vpLocIsLocal(lw, px, py)) begin
                    VPMapping lw_map = w_lw_vp_map;
                    if (lw_map.kind == LOC_ONCHIP) begin
                        // Remote successor: no local pending is refreshed at
                        // all, so cancel a stale one of either kind.
                        cancelPendingNkNoneOn(onAddr(lw_map.set, lw.idx));
                        writeNextKind(onAddr(lw_map.set, lw.idx), NEXT_SET);
                        mem_np.upd(truncate(pack(lw_map.set)), vpLocToRef(loc));
                        `PMU_L1(("[%0t] PMU[%0d,%0d] LINK_SET on->remote: prev vp=%0d idx=%0d set=%0d -> next vp=%0d owner=(%0d,%0d)",
                                 $time, px, py, lw.vp, lw.idx, lw_map.set, loc.vp, loc.x, loc.y));
                    end else begin
                        cancelPendingNkNoneOc(ocAddr(lw_map.set, lw.idx));
                        oc_nk_bram.portA.request.put(BRAMRequest {
                            write: True, responseOnWrite: False,
                            address: ocAddr(lw_map.set, lw.idx), datain: NEXT_SET
                        });
                        oc_np_bram.portA.request.put(BRAMRequest {
                            write: True, responseOnWrite: False,
                            address: truncate(pack(lw_map.set)), datain: vpLocToRef(loc)
                        });
                    end
                end else begin
                    let udir = routingDirection(px, py, lw.x, lw.y);
                    if (udir matches tagged Valid .udd)
                        fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, lw, vpLocToRef(loc), lw.x, lw.y)));
                end
            end
            updated_mem = True;
        end

        if (updated_mem) begin
            Bit#(128) shuffle_remaining = rg_shuffle_remaining & ~(1 << rg_shuffle_bucket);
            w_data_in_accept <= !rg_shuffle || shuffle_remaining == 0;
            if (rg_shuffle) begin
                UInt#(7) bucket = rg_shuffle_bucket;
                Bit#(128) bit_mask = 1 << bucket;
                Bit#(128) remaining = rg_shuffle_remaining & ~bit_mask;
                if (rg_shuffle_valid[bucket] == 0)
                    vr_all_row_heads[bucket] <= loc;
                vr_shuffle_tails[bucket] <= loc;
                if (rg_shuffle_logical_start)
                    vr_shuffle_final_tile[bucket] <= loc;
                rg_shuffle_valid <= rg_shuffle_valid | bit_mask;
                if (remaining == 0) begin
                    rg_shuffle_segment_start <= False;
                    rg_shuffle_logical_start <= st_val >= rg_rank - rg_shuffle_logical_rank;
                    if (st_val >= rg_rank - 1) begin
                        if (st_val - (rg_rank - 1) != rg_shuffle_index_st)

`ifdef RTL_FREEZE
                        pw_internal_errors[10].send();
`else
                        $fatal(1, "shuffle input and index stop levels do not match");
`endif

                        rg_shuffle_mask_present <= False;
                        rg_shuffle_mask <= 0;
                        rg_shuffle_remaining <= 0;
                    end else
                        rg_shuffle_remaining <= rg_shuffle_mask;
                    if (st_val >= rg_rank) begin
                        if (st_val == maxBound || t_st_val == maxBound)

`ifdef RTL_FREEZE
                        pw_internal_errors[11].send();
`else
                        $fatal(1, "shuffle stop level overflow");
`endif

                        rg_shuffle_draining <= True;
                        rg_shuffle_region_st <= st_val;
                        rg_shuffle_region_t_st <= t_st_val;
                    end
                end else
                    rg_shuffle_remaining <= remaining;
            end
            rg_last_stored_loc <= tagged Valid loc;
            rg_last_store_retired[1] <= False;

            `PMU_L1(("[%0t] PMU[%0d,%0d] STORE_DBG: st=%0d store_st=%0d emit_now=%0d is_accum_fill=%0d accum_filled=%0d pos=%0d singleton=%0d data=%h",
                     $time, px, py, st_val, store_st, emit_now, is_accum_fill, rg_accum_filled, rg_accum_cursor.idx, singleton_accum_term, tile_data));

            if (is_local) begin
                if (loc_map.kind == LOC_ONCHIP)
                    cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
                else
                    cnt_offchip_tiles_written <= cnt_offchip_tiles_written + 1;
            end else
                cnt_tiles_sent_neighbor <= cnt_tiles_sent_neighbor + 1;

            PMUFrameId max_idx = frpsMaxIdx(loc_map.kind);
            Bool set_complete = emit_now || loc.idx >= max_idx || (rg_shuffle && st_val >= rg_rank - 1);

            // Passthrough: rg_pt_end_stored is now set by the trailing Tag_EndToken
            // beat (phase7_accept_data_end_token) rather than by the end-token tile,
            // since no tile carries the end token any more.

            // Latch what the end-token beat needs to close a release-on-end-token
            // chunk: it has no tile of its own to derive the token's levels from.
            rg_last_store_st   <= se.new_st;
            rg_last_store_t_st <= store_t_st;

            // A tile arriving after the previous stream closed begins a NEW stream:
            // retire that stream's end-token latches. rg_et_last_loc especially --
            // a recycled VP could otherwise make isFinalDataBeat fire early.
            if (rg_data_stream_closed) begin
                rg_data_stream_closed <= False;
                rg_et_last_loc        <= tagged Invalid;
                rg_release_closed     <= False;
            end

            if (par_accum && accum_fill_pass) begin
                if (!rg_accum_dirty) begin
                    rg_accum_head <= vpLocToRef(loc);
                    rg_accum_cursor <= loc;
                    rg_accum_first_head_index <= truncate(rg_all_row_head_count);
                    rg_accum_head_index <= truncate(rg_all_row_head_count);
                end
                rg_accum_dirty <= True;
                rg_accum_tail <= loc;
            end

            // Hold the parallel B2L read off until the reduced data is fully
            // written (cleared in phase7_accum_drain_rsp). Set on every fill
            // tile of the copy; the m-group head tokens emitted during fill
            // buffer in the token slot / RMU self-loop until then.
            if (par_accum && accum_fill_pass)
                rg_accum_reducing <= True;

            if (rg_shuffle) begin
                Bool segment_done = st_val >= rg_rank - 1;
                if (segment_done)
                    rg_emit_cooldown <= True;
                Bit#(128) next_mask = shuffle_remaining != 0 ? shuffle_remaining : rg_shuffle_mask;
                UInt#(7) next_bucket = firstShuffleBucket(next_mask);
                Bool switch_bucket = (shuffle_remaining != 0 || !segment_done)
                                     && next_bucket != rg_shuffle_bucket;
                if (switch_bucket) begin
                    selectShuffleBucket(next_bucket, False,
                        shuffle_remaining != 0 && rg_shuffle_segment_start);
                end else begin
                    rg_last_written <= tagged Valid loc;
                    if (!isValid(rg_head)) rg_head <= tagged Valid vpLocToRef(loc);
                    if (segment_done)
                        rg_next_free <= tagged Invalid;
                    else
                        installShuffleCursor(set_complete ? tagged Invalid
                            : tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1));
                    if (st_val >= rg_rank && shuffle_remaining == 0)
                        rg_shuffle_context <= False;
                end
            end else if (emit_now && is_accum_fill) begin
                `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM FILL COMPLETE, pos: %0d", $time, px, py, rg_accum_cursor.idx));
                rg_accum_head <= fromMaybe(vpLocToRef(loc), rg_head);
                rg_accum_cursor <= vpRefToLoc(fromMaybe(vpLocToRef(loc), rg_head), 0);
                rg_accum_tail <= loc;
                rg_accum_dirty <= True;
                rg_accum_filled <= True;
                if (rg_prefetch_free matches tagged Valid .pf) begin
                    rg_next_free <= tagged Valid pf;
                    rg_current_vp_ref <= rg_prefetch_vp_ref;
                    rg_prefetch_free <= tagged Invalid;
                    rg_prefetch_vp_ref <= tagged Invalid;
                end else
                    rg_next_free <= tagged Invalid;
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_emit_cooldown <= True;
                cnt_lines_written <= cnt_lines_written + 1;
                if (is_local && loc_map.kind == LOC_ONCHIP)
                    cnt_local_lines_written <= cnt_local_lines_written + 1;
                else if (is_local && loc_map.kind == LOC_OFFCHIP)
                    cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                else
                    cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
            end else if (emit_now && !is_accum_fill) begin
                `PMU_L1(("[%0t] PMU[%0d,%0d] EMITTING, se.new_st: %0d", $time, px, py, se.new_st));
                VPReference tok_head = fromMaybe(vpLocToRef(loc), rg_head);

                if (rg_parallel_active) begin
                    if (rg_all_row_head_count >= 128)

`ifdef RTL_FREEZE
                        pw_internal_errors[12].send();
`else
                        $fatal(1, "parallel layout exceeds head table");
`endif

                    vr_all_row_heads[rg_all_row_head_count] <= vpRefToLoc(tok_head, 0);
                    w_new_row_head <= tagged Valid tuple2(truncate(rg_all_row_head_count), vpRefToLoc(tok_head, 0));
                    rg_all_row_head_count <= rg_all_row_head_count + 1;
                    // Parallel (PmuThenScatter) accum fill completes only at the
                    // matrix terminator (level just below accum_rank). Latch
                    // rg_accum_filled and reset the RMW/drain cursor so copy 1
                    // sums onto sub-block 0 frame 0. Heads for the whole matrix
                    // were captured across this fill copy's se.emit events.
                    if (par_accum_matrix_term) begin
                        `PMU_L1(("[%0t] PMU[%0d,%0d] PAR ACCUM FILL COMPLETE (matrix term st=%0d)",
                                 $time, px, py, st_val));
                        rg_accum_filled <= True;
                        if (singleton_accum_term) begin
                            rg_accum_singleton_ready <= True;
                            rg_accum_saved_st <= st_val;
                        end
                    end
                    UInt#(TLog#(TAdd#(MAX_PARALLEL_HEADS, 1))) next_in_mg = rg_par_head_in_mgroup + 1;
                    UInt#(8) heads_per_mg = rg_parallel_linear_to_blocked
                                               ? rg_par_rows_per_mgroup
                                               : rg_parallel_n;
                    if (extend(next_in_mg) == heads_per_mg) begin
                        rg_par_head_in_mgroup <= 0;
                        // Parallel-accum fill suppresses the per-m-group store
                        // token: the reduced result is read back only after the
                        // drain, and the read self-advances m-groups from
                        // vr_all_row_heads (rg_par_accum_read). Emitting m tokens
                        // here would need m parking slots (only ~2 exist) and would
                        // deadlock for m > 2. Pure parallel (non-accum) still emits.
                        if (!par_accum) begin
                            rg_pending_token_out[0] <= tagged Valid TokenOut {
                                head: tok_head, st: se.new_st, t_st: store_t_st, et: 0 };
                            cnt_tokens_out <= cnt_tokens_out + 1;
                        end
                        rg_parallel_mgroup_idx <= rg_parallel_mgroup_idx + 1;
                        // One matrix fully stored: stop accepting input until the
                        // read drains it (then do_ack resets the counters/table).
                        // Latch this final m-group token's outer stop level and
                        // stream end token so the read terminator re-sums/stamps
                        // them on every repeat, regardless of how the read side
                        // re-drives m-groups (external token, self-issue, replay).
                        if (rg_parallel_mgroup_idx + 1 >= rg_parallel_m) begin
                            rg_par_matrix_buffered <= True;
                            rg_par_matrix_head_st <= se.new_st;
                            rg_par_matrix_et <= rg_data_stream_closed ? 1 : 0;
                        end
                        `PMU_L1(("[%0t] PMU[%0d,%0d] PAR: m-group %0d complete, emitting first ref",
                                 $time, px, py, rg_parallel_mgroup_idx));
                    end else begin
                        rg_par_head_in_mgroup <= next_in_mg;
                    end
                end else begin
                    // dfsim finalize_chunk: the Ref carries the chunk's own
                    // logical level (last tile's t_st) — reduced for a
                    // singleton accumulation terminator (see store_t_st above).
                    //
                    // Token st convention: a PLAIN bufferize emits the
                    // rank-relative chunk-close level (se.new_st = st - rank);
                    // the read re-adds rg_rank (phase8_issue_load_rsp). A
                    // NON-PARALLEL ACCUM terminator token instead carries the
                    // ABSOLUTE reduced level: the drain path emits
                    // np_emit_st = saved_st - 1 (phase7_accum_drain_rsp) and
                    // the read consumes it as-is. A singleton accum terminator
                    // closing through THIS store path must follow the same
                    // absolute convention (tt.st = st_val - 1, set above) --
                    // emitting se.new_st here made the read stamp the
                    // terminator at (st - 1) - rank instead of (st - 1)
                    // (GH #7 residual: lane buffer final st=3 instead of 5).
                    rg_pending_token_out[0] <= tagged Valid TokenOut {
                        head: tok_head,
                        st: singleton_accum_term ? tt.st : se.new_st,
                        t_st: store_t_st, et: 0 };
                    cnt_tokens_out <= cnt_tokens_out + 1;
                end

                if (rg_prefetch_free matches tagged Valid .pf) begin
                    rg_next_free <= tagged Valid pf;
                    rg_current_vp_ref <= rg_prefetch_vp_ref;
                    rg_prefetch_free <= tagged Invalid;
                    rg_prefetch_vp_ref <= tagged Invalid;
                end else
                    rg_next_free <= tagged Invalid;
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_emit_cooldown <= True;
                cnt_lines_written <= cnt_lines_written + 1;
                if (is_local && loc_map.kind == LOC_ONCHIP)
                    cnt_local_lines_written <= cnt_local_lines_written + 1;
                else if (is_local && loc_map.kind == LOC_OFFCHIP)
                    cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                else
                    cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
            end else begin
                rg_last_written <= tagged Valid loc;
                if (!isValid(rg_head))
                    rg_head <= tagged Valid vpLocToRef(loc);
                if (loc.idx >= max_idx) begin
                    if (rg_prefetch_free matches tagged Valid .pf) begin
                        rg_next_free <= tagged Valid pf;
                        rg_current_vp_ref <= rg_prefetch_vp_ref;
                        rg_prefetch_free <= tagged Invalid;
                        rg_prefetch_vp_ref <= tagged Invalid;
                    end else
                        rg_next_free <= tagged Invalid;
                    cnt_lines_written <= cnt_lines_written + 1;
                    if (is_local && loc_map.kind == LOC_ONCHIP)
                        cnt_local_lines_written <= cnt_local_lines_written + 1;
                    else if (is_local && loc_map.kind == LOC_OFFCHIP)
                        cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                    else
                        cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
                end else
                    rg_next_free <= tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
            end

            // Only a completed page changes the eviction list. Split that
            // case so ordinary tile stores can overlap retirement cleanup.
            //
            // Passthrough is excluded, and that exclusion is a THROUGHPUT fix, not
            // a tidy-up. ec_write plus the fifo_ec_patch enqueue put the eviction
            // bookkeeping in phase7_store's own readiness, and it lands on the last
            // frame of every set. Measured cost: a fixed 4-cycle bubble at each
            // 8-frame set crossing -- 8 stores then 4 idle cycles, i.e. 12 cycles
            // per 8 tiles, exactly the 0.66 tiles/cycle a passthrough stream shows
            // once anything has gone down the spill path (GH #63). It is invisible
            // whenever the reader trails the writer by several frames, because the
            // reader is not waiting on the store; it bites precisely in the
            // lockstep regime a cut-through buffer lives in.
            //
            // The list is dead weight here regardless. It exists to choose a victim
            // page to migrate off-chip, and a passthrough page is never a victim:
            // the reader deallocs behind itself, so pages turn over on their own.
            // Absorbing under sustained backpressure does not depend on it either
            // -- phase6_alloc allocates new pages straight from oc_freelist once
            // the on-chip list is empty, so the unbounded-spill contract holds
            // without ever evicting a resident page.
            //
            // The split is scoped to exactly that insert/no-insert choice. The
            // rank test belongs in the split condition, so an out-of-range rank
            // stays with the non-inserting rule, and the inner guard (always
            // true here) carries nosplit only to stop split recursing into the
            // body: the $fatal check, the old-head patch and the
            // evict_head[evict_rank] write (a 9-way case) otherwise multiplied
            // this rule into 152 copies -- 87% of the PMU's generated C++ --
            // without changing any conflict the schedule resolves.
            (* split *)
            if (set_complete && is_local && loc_map.kind == LOC_ONCHIP && !is_accum_fill
                && !rg_passthrough
                && effectiveEvictRank() < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
                StopToken evict_rank = effectiveEvictRank();
                (* nosplit *)
                if (evict_rank < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
                    if (isValid(ec_member.sub(ec_idx(loc_map.set)))
                        || evict_head[evict_rank] == tagged Valid loc_map.set)

`ifdef RTL_FREEZE
                        pw_internal_errors[13].send();
`else
                        $fatal(1, "duplicate local eviction membership");
`endif

                    ec_member.upd(ec_idx(loc_map.set), tagged Valid loc.vp);
                    ec_write(loc_map.set, EvictListEntry {
                        vp: loc.vp,
                        rank: evict_rank,
                        next_set: evict_head[evict_rank],
                        prev_set: tagged Invalid
                    });
                    if (evict_head[evict_rank] matches tagged Valid .old_head)
                        fifo_ec_patch.enq(pack(EcPatch {
                            target: old_head,
                            new_prev_set: tagged Valid (tagged Valid loc_map.set),
                            new_next_set: tagged Invalid
                        }));
                    evict_head[evict_rank] <= tagged Valid loc_map.set;
                end
            end

        end
    endrule

    function Action publishParallelAccumResult(StopToken reduced_st, EndToken et);
        action
            rg_accum_reducing <= False;
            // The reduced sub-block this drain just wrote back (portA above) is
            // always committed. But the B2L READ must be triggered only ONCE the
            // WHOLE output matrix is buffered, not on every drain.
            //
            // When the reduce axis sits well above the matrix close (e.g.
            // accum_rank=5 with a deep per-copy structure) rg_accum_filled is set
            // once per matrix, so there is exactly ONE drain per matrix and that
            // drain is the matrix close. But when the reduce axis sits just above
            // the B2L matrix close (config_10: accum_rank=3, matrix close st=2)
            // rg_accum_filled is set per SUB-BLOCK, so there are m*n drains per
            // matrix (8 for config_10). Triggering the read on the first drain
            // starts the strided read before the remaining sub-blocks' heads are
            // captured -> the read reads an incomplete matrix and the PMU wedges.
            //
            // rg_par_matrix_buffered is set during the fill of the matrix's LAST
            // m-group (all heads captured). The matrix-closing drain runs after
            // that fill, so gating the trigger on rg_par_matrix_buffered fires it
            // exactly once -- on the final drain -- for both the single-drain and
            // per-sub-block cases. Intermediate sub-block drains fall through with
            // only their BRAM write-back.
            if (rg_par_matrix_buffered) begin
                // Stream end token rides on the reduce-axis terminator (copy
                // K-1's last tile), not the fill copy, so override the
                // fill-latched rg_par_matrix_et with the drain's.
                rg_par_matrix_et  <= pack(et);
                // Latch the matrix-close stop level for the read terminator,
                // using the SAME head-relative convention the (non-accum) store
                // path uses: head_st = matrix_close_st - eff_rank, where the
                // matrix close seen by the retile is the ACCUMULATOR'S OUTPUT
                // terminator reduced_st = saved_st - 1 (buffer.rs accum_ingest
                // collapses exactly one level: out_st = in_st - 1). The read
                // then emits tt.st = 2 + (head_st - eff_rank) = reduced_st - 2
                // for B2L -- identical to buffer.rs's PmuThenScatter chain,
                // where the scatter strips 3 levels and re-adds 1 at the block
                // tail (terminator = accum_out - 2). Verified against the dfsim
                // trace of the parallelized tiny_linear (GH issue #7): input
                // matrix close st=9 -> accum out 8 -> B2L terminator 6.
                // (The previous code latched drain_st = saved_st - accum_rank
                // + 2 directly, making the terminator re-carry ALL outer input
                // levels: st=8 here, st=4 in the two-stage repro -- so the
                // downstream accumulator never saw its st=2 sub-piece boundary
                // and passed data through unreduced.)
                StopToken par_eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
                rg_par_matrix_head_st <= (reduced_st >= par_eff_rank)
                                             ? reduced_st - par_eff_rank : 0;
                rg_par_accum_read <= True;
                // The parallel accum read spans n_chunks*m sub-blocks, each driven
                // by a ref that loops back (for repeat=0 configs this goes through
                // the interconnect via the RMU "direct" path). The stream end token
                // must ride the ref that drives the FINAL sub-block, NOT this initial
                // trigger: marking the first ref makes the RMU/output handshake tear
                // down to Idle once the first sub-block's data drains, before the
                // rest of the matrix is read -- dropping the remaining data and the
                // data end token (which rides the final data tile, see
                // phase8_issue_load_rsp). The final sub-block's driving ref is marked
                // with et below (chunk-advance / m-group-advance). Only when the
                // whole matrix is a single sub-block (m==1 and one chunk) is this
                // trigger itself the final ref.
                UInt#(8) trig_n_chunks = rg_parallel_linear_to_blocked
                                             ? rg_parallel_n : rg_par_rows_per_mgroup;
                Bool trig_is_only_subblk = (rg_parallel_m <= 1) && (trig_n_chunks <= 1);
                rg_pending_token_out[0] <= tagged Valid TokenOut {
                    head: vpLocToRef(vr_all_row_heads[0]), st: 0, t_st: 0,
                    et: (trig_is_only_subblk ? pack(et) : 0) };
                cnt_tokens_out <= cnt_tokens_out + 1;
            end
        endaction
    endfunction

    rule parallel_singleton_complete (rg_accum_singleton_ready
            && !isValid(rg_pending_token_out[0]) && !rg_emit_cooldown
            && !w_reconfiguring && !w_restoring);
        publishParallelAccumResult(rg_accum_saved_st - 1, 0);
        rg_accum_singleton_ready <= False;
        rg_accum_filled <= False;
        rg_accum_dirty <= False;
    endrule

    function Action publishAccumResult(StopToken st, TileSt t_st, EndToken et);
        action
            // Start at publication so an external token loop's in-flight gap
            // cannot cause an unnecessary spill before its reader starts.
            // This finite grace expires even if the consumer never advances.
            pw_accum_result_published.send();
            rg_pending_token_out[0] <= tagged Valid TokenOut {
                head: rg_accum_head, st: st, t_st: t_st, et: et };
            cnt_tokens_out <= cnt_tokens_out + 1;
        endaction
    endfunction

    function Action issueAccumSlow(VPStorageLoc loc, Tile addend, StopToken st,
                                  TileSt t_st, EndToken et, Bool finish,
                                  Bool rewind_piece, Bool force_close);
        action
            PMUNocMsg request = msgStore(px, py, loc,
                PMUTaggedTile { t: addend, st: st == 0 ? 0 : st - 1,
                    t_st: rg_accum_reduces_t_st ? satSubTileSt(t_st, 1) : t_st,
                    et: et }, tagged Invalid, loc.x, loc.y, False, 0);
            Bool next_head = rg_parallel_active && st >= 2;
            request.operation = force_close
                ? (rg_parallel_active ? NocAccumRetileForce : NocAccumForce)
                : (finish ? (rg_parallel_active ? NocAccumRetileDrain : NocAccumDrain) : NocAccumUpdate);
            request.needs_successor = !finish && !rewind_piece && !next_head;
            if (vpLocIsLocal(loc, px, py))
                accum_local_work.enq(pack(request));
            else
                noc_out_fifo.enq(pack(request));
            vr_accum_pending[rg_accum_issue_slot] <= tagged Valid AccumPending {
                loc: loc, finish: finish, needs_successor: request.needs_successor,
                st: st, et: et };
            vr_accum_completed[rg_accum_issue_slot] <= tagged Invalid;
            rg_accum_issue_slot <= rg_accum_issue_slot + 1;
            if (rg_accum_waiting) cnt_accum_overlap <= cnt_accum_overlap + 1;
            // Only known layout boundaries can advance before acknowledgement.
            // Unknown links and final publication remain completion barriers.
            rg_accum_cursor_blocked <= finish || request.needs_successor;
            if (!finish) begin
                if (rewind_piece) begin
                    rg_accum_cursor <= vpRefToLoc(rg_accum_head, 0);
                    if (rg_parallel_active) rg_accum_head_index <= rg_accum_first_head_index;
                end else if (next_head) begin
                    UInt#(8) next_index = zeroExtend(rg_accum_head_index) + 1;
                    if (next_index >= rg_all_row_head_count)

`ifdef RTL_FREEZE
                        pw_internal_errors[14].send();
`else
                        $fatal(1, "parallel accumulator exceeds captured layout heads");
`endif

                    rg_accum_cursor <= vr_all_row_heads[next_index];
                    rg_accum_head_index <= truncate(next_index);
                end
            end
            rg_accum_dirty <= True;
        endaction
    endfunction

    // Waiting for a remote completion never excludes serving another issuer.
    Bool accum_address_busy = False;
    for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
        if (vr_accum_pending[i] matches tagged Valid .pending)
            accum_address_busy = accum_address_busy || pending.loc == rg_accum_cursor;

    rule accum_slow_request (!isValid(vr_accum_pending[rg_accum_issue_slot])
            && !rg_accum_cursor_blocked && !accum_address_busy
            && rg_accum_filled && !rg_accum_singleton_ready
            && !rg_accum_bram_pending[1] && !rg_emit_cooldown
            && !w_reconfiguring && !w_restoring
            && (!vpLocIsLocal(rg_accum_cursor, px, py)
                || (!owner_lookup_reserved && w_accum_vp_map.kind == LOC_OFFCHIP))
            &&& rg_accum_rank matches tagged Valid .ar
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile);
        issueAccumSlow(rg_accum_cursor, tile, st, tst, 0,
                       st >= (rg_parallel_active ? ar : npDrain(ar)),
                       st >= (rg_parallel_active ? ar - 1 : npSub(ar)), False);
        rg_last_store_t_st <= tst;
        w_data_in_accept <= True;
    endrule

    function Bool nocHeadIsAccum(Bool ack);
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py
            && (ack ? m.operation == NocAccumAck
                    : m.operation != NocData && m.operation != NocAccumAck
                      && m.operation != NocClose);
    endfunction

    rule accum_receive_request (nocHeadIsAccum(False));
        accum_remote_work.enq(noc_in_fifo.first);
        noc_in_fifo.deq;
    endrule

    rule accum_receive_ack (nocHeadIsAccum(True));
        PMUNocMsg m = unpack(noc_in_fifo.first);
        Bool matched = False;
        for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
            if (vr_accum_pending[i] matches tagged Valid .pending)
                matched = matched || (pending.loc == m.body.loc
                    && m.hdr.origin_x == pending.loc.x && m.hdr.origin_y == pending.loc.y);
        if (!matched)
`ifdef RTL_FREEZE
                        pw_internal_errors[15].send();
`else
                        $fatal(1, "unexpected accumulator completion");
`endif

        accum_local_done.enq(pack(PMUAccumCompletion {
            target_x: px, target_y: py, loc: m.body.loc, next: m.body.next,
            st: m.body.data.st, t_st: m.body.data.t_st, et: m.body.data.et }));
        noc_in_fifo.deq;
    endrule

    // Completion buffers are independent of memory execution and survive
    // reconfiguration. A full window of compact slots per remote issuer prevents
    // blocked acknowledgements from retaining the owner's execution resource.
    // Completions have a narrow, independent network. Payload backpressure
    // cannot block acknowledgements and hence cannot require a tile queue
    // large enough to absorb every issuer's outstanding window.
    rule accum_send_ack;
        PMUAccumCompletion c = unpack(accum_remote_done.first);
        if (routingDirection(px, py, c.target_x, c.target_y) matches tagged Valid .d) begin
            fifo_out_accum_ack[pack(d)].enq(pack(c));
            accum_remote_done.deq;
        end
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        PMUAccumCompletion c = unpack(fifo_in_accum_ack[d].first);
        rule accum_route_ack (c.target_x != px || c.target_y != py);
            if (routingDirection(px, py, c.target_x, c.target_y) matches tagged Valid .next_dir) begin
                fifo_out_accum_ack[pack(next_dir)].enq(pack(c));
                fifo_in_accum_ack[d].deq;
            end
        endrule
        rule accum_accept_ack (c.target_x == px && c.target_y == py);
            Bool matched = False;
            for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
                if (vr_accum_pending[i] matches tagged Valid .pending)
                    matched = matched || pending.loc == c.loc;
            if (!matched) $fatal(1, "unexpected accumulator completion");
            accum_local_done.enq(pack(c));
            fifo_in_accum_ack[d].deq;
        endrule
    end

    // Match by address; admission forbids two outstanding writes to one address.
    // Owners may complete out of order, but publication and slot reuse retire in order.
    rule accum_capture_completion;
        PMUAccumCompletion c = unpack(accum_local_done.first);
        accum_local_done.deq;
        Bool matched = False;
        for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1) begin
            if (vr_accum_pending[i] matches tagged Valid .pending &&& pending.loc == c.loc) begin
                if (isValid(vr_accum_completed[i]))
`ifdef RTL_FREEZE
                        pw_internal_errors[32 + i].send();
`else
                        $fatal(1, "duplicate accumulator completion");
`endif

                vr_accum_completed[i] <= tagged Valid c;
                matched = True;
            end
        end
        if (!matched)
`ifdef RTL_FREEZE
                        pw_internal_errors[17].send();
`else
                        $fatal(1, "accumulator completion location mismatch");
`endif

    endrule

    // Make the pending-window invariant explicit to the scheduler: retirement
    // cannot coincide with resident accumulation, which requires an empty window.
    rule accum_complete (rg_accum_waiting
            &&& vr_accum_pending[rg_accum_retire_slot] matches tagged Valid .pending
            &&& vr_accum_completed[rg_accum_retire_slot] matches tagged Valid .c
            &&& (!pending.finish || !isValid(rg_pending_token_out[0])));
        vr_accum_pending[rg_accum_retire_slot] <= tagged Invalid;
        rg_accum_retire_slot <= rg_accum_retire_slot + 1;
        if (pending.finish) begin
            if (rg_parallel_active)
                publishParallelAccumResult(pending.st - 1, pending.et);
            else
                publishAccumResult(c.st, c.t_st, c.et);
            rg_accum_filled <= False;
            rg_accum_dirty <= False;
            rg_accum_cursor_blocked <= False;
            rg_emit_cooldown <= isValid(rg_pending_nk_none_on[0])
                                || isValid(rg_pending_nk_none_oc[0]);
        end else if (pending.needs_successor) begin
            if (c.next matches tagged Valid .next_loc) rg_accum_cursor <= next_loc;
            else
`ifdef RTL_FREEZE
                        pw_internal_errors[18].send();
`else
                        $fatal(1, "accumulator addend exceeds buffered piece");
`endif

            rg_accum_cursor_blocked <= False;
        end
    endrule

    // Give ordinary local work an admission opportunity after each peer
    // burst. With no peer traffic, the resident pipeline is unchanged.
    rule accum_owner_yield (rg_accum_owner_state == ACCUM_OWNER_IDLE && rg_owner_yield);
        rg_owner_yield <= False;
    endrule

    rule accum_owner_start (rg_accum_owner_state == ACCUM_OWNER_IDLE && owner_lookup_reserved
            && rg_v2p_inited
            && !rg_evicting && !rg_evict_bram_pending
            && !oc_read_active && !rg_accum_bram_pending[1]
            && !rg_load_bram_pending[1] && !rg_nbr_bram_pending[0]
            && !w_reconfiguring && !w_restoring);
        if (!vpLocIsLocal(owner_next_request.body.loc, px, py)
            || !isValid(w_accum_vp_entry))

`ifdef RTL_FREEZE
                        pw_internal_errors[19].send();
`else
                        $fatal(1, "atomic update of an unowned or unmapped page");
`endif

        rg_owner_request <= owner_next_request;
        rg_owner_mapping <= w_accum_vp_map;
        rg_owner_local <= !owner_next_remote;
        if (owner_next_remote) accum_remote_work.deq;
        else accum_local_work.deq;
        rg_owner_prefer_remote <= !owner_next_remote;
        `ifdef RTL_FREEZE
        rg_owner_latency <= 0;
`else
        rg_owner_latency <= fromInteger(valueOf(OFFCHIP_LATENCY));
`endif
        rg_owner_burst <= 0;
        rg_owner_forwarded <= tagged Invalid;
        rg_accum_owner_state <= w_accum_vp_map.kind == LOC_OFFCHIP
            ? ACCUM_OWNER_LATENCY : ACCUM_OWNER_READ;
    endrule

    // Match main: a healthy assertion must not win owner scheduling conflicts.
    rule check_accum_owner_ownership (rg_accum_owner_state != ACCUM_OWNER_IDLE
            && ((rg_owner_mapping.kind == LOC_OFFCHIP && oc_read_active)
                || (rg_owner_mapping.kind == LOC_ONCHIP
                    && (rg_load_bram_pending[1] || rg_nbr_bram_pending[0] || rg_accum_bram_pending[1]))));
        if (rg_owner_mapping.kind == LOC_OFFCHIP && oc_read_active)

`ifdef RTL_FREEZE
                        pw_internal_errors[20].send();
`else
                        $fatal(1, "simultaneous off-chip reader and accumulator ownership");
`endif

        if (rg_owner_mapping.kind == LOC_ONCHIP
            && (rg_load_bram_pending[1] || rg_nbr_bram_pending[0] || rg_accum_bram_pending[1]))

`ifdef RTL_FREEZE
                        pw_internal_errors[21].send();
`else
                        $fatal(1, "simultaneous SRAM reader and accumulator owner execution");
`endif

    endrule

    rule accum_owner_latency (rg_accum_owner_state == ACCUM_OWNER_LATENCY);
        if (rg_owner_latency <= 1)
            rg_accum_owner_state <= ACCUM_OWNER_READ;
        else
            rg_owner_latency <= rg_owner_latency - 1;
    endrule

    function Maybe#(VPStorageLoc) accumSuccessor(VPStorageLoc loc, NextKind nk,
                                                VPReference next_page, LocKind kind);
        if (nk == NEXT_FRAME && loc.idx < frpsMaxIdx(kind))
            return tagged Valid vpRefToLoc(vpLocToRef(loc), loc.idx + 1);
        else if (nk == NEXT_SET)
            return tagged Valid vpRefToLoc(next_page, 0);
        else
            return tagged Invalid;
    endfunction

    // An owner can act on a frame once its link has committed and, when the
    // requester needs it, the successor is known.
    function Bool ownerFrameReady(PMUNocMsg request, NextKind nk, Maybe#(VPStorageLoc) successor) =
        nk != NEXT_PENDING && (!request.needs_successor || isValid(successor));

    // GH #82: like phase7_store in #77, a rule that fires without acting still
    // wins arbitration. An on-chip owner waiting for a successor link must not
    // block retirement (drain_pending_ack_dealloc) or accumulation issue.
    rule accum_owner_read (rg_accum_owner_state == ACCUM_OWNER_READ
            && (rg_owner_mapping.kind == LOC_ONCHIP
                ? ownerFrameReady(rg_owner_request, accum_metadata_kind,
                      accumSuccessor(rg_owner_request.body.loc, accum_metadata_kind,
                                     accum_metadata_next, LOC_ONCHIP))
                : oc_rd_grant_w));
        VPStorageLoc loc = rg_owner_request.body.loc;
        if (rg_owner_mapping.kind == LOC_ONCHIP) begin
            let addr = onAddr(rg_owner_mapping.set, loc.idx);
            NextKind nk = accum_metadata_kind;
            let next_loc = accumSuccessor(loc, nk,
                accum_metadata_next, LOC_ONCHIP);
            // Links arrive on an independent channel. They must remain able
            // to commit while an owner waits for the requested successor.
            if (ownerFrameReady(rg_owner_request, nk, next_loc)) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False, address: addr, datain: ? });
                rg_owner_next <= next_loc;
                rg_accum_owner_state <= ACCUM_OWNER_RESPONSE;
            end
        end else begin
            let addr = ocAddr(rg_owner_mapping.set, loc.idx);
            oc_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False, address: addr, datain: ? });
            oc_nk_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False, address: addr, datain: ? });
            oc_np_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False,
                address: truncate(pack(rg_owner_mapping.set)), datain: ? });
            cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
            rg_accum_owner_state <= ACCUM_OWNER_RESPONSE;
        end
    endrule

    function PMUTaggedTile accumUpdate(PMUTaggedTile old, PMUNocMsg request);
        PMUTaggedTile result = old;
        if (request.operation != NocAccumForce && request.operation != NocAccumRetileForce)
            result.t = add_tile(old.t, request.body.data.t);
        if (request.operation == NocAccumDrain || request.operation == NocAccumForce
            || request.operation == NocAccumRetileDrain || request.operation == NocAccumRetileForce) begin
            // Parallel read reconstructs stop tokens from layout position.
            // Retain its stored block boundaries while updating drain metadata.
            if (request.operation == NocAccumDrain || request.operation == NocAccumForce)
                result.st = request.body.data.st;
            result.t_st = request.body.data.t_st;
            result.et = request.body.data.et;
        end
        return result;
    endfunction

    // These FIFOs are deliberately not bypass FIFOs. Their completions become
    // visible on the cycle after the associated SRAM write has committed.
    function Action depositOwnerResult(PMUTaggedTile result);
        action
            PMUAccumCompletion c = PMUAccumCompletion {
                target_x: rg_owner_request.hdr.origin_x,
                target_y: rg_owner_request.hdr.origin_y,
                loc: rg_owner_request.body.loc, next: rg_owner_next,
                st: result.st, t_st: result.t_st, et: result.et };
            if (rg_owner_local) accum_local_done.enq(pack(c));
            else accum_remote_done.enq(pack(c));
        endaction
    endfunction

    rule accum_owner_response (rg_accum_owner_state == ACCUM_OWNER_RESPONSE);
        if (rg_owner_mapping.kind == LOC_ONCHIP) begin
            let raw <- mem_bram.portB.response.get;
            PMUTaggedTile result = accumUpdate(fromMaybe(unpack(raw), rg_owner_forwarded), rg_owner_request);
            let written_addr = onAddr(rg_owner_mapping.set, rg_owner_request.body.loc.idx);
            mem_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False, address: written_addr, datain: pack(result) });
            depositOwnerResult(result);

            VPStorageLoc next_loc = owner_next_request.body.loc;
            let next_addr = onAddr(w_accum_vp_map.set, next_loc.idx);
            NextKind next_kind = accum_metadata_kind;
            let successor = accumSuccessor(next_loc, next_kind,
                accum_metadata_next, LOC_ONCHIP);
            Bool pipeline = owner_pipeline_slot && owner_lookup_reserved
                && isValid(w_accum_vp_entry) && vpLocIsLocal(next_loc, px, py)
                && w_accum_vp_map.kind == LOC_ONCHIP
                && ownerFrameReady(owner_next_request, next_kind, successor);
            if (pipeline) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False, address: next_addr, datain: ? });
                // BRAM read-during-write behavior is unspecified for the same
                // address. Forward the complete committed value, including tags.
                rg_owner_forwarded <= next_addr == written_addr ? tagged Valid result : tagged Invalid;
                if (next_addr == written_addr) cnt_owner_forwarded <= cnt_owner_forwarded + 1;
                rg_owner_request <= owner_next_request;
                rg_owner_mapping <= w_accum_vp_map;
                rg_owner_next <= successor;
                rg_owner_local <= !owner_next_remote;
                rg_owner_prefer_remote <= !owner_next_remote;
                if (owner_next_remote) accum_remote_work.deq;
                else accum_local_work.deq;
                rg_owner_burst <= rg_owner_burst + 1;
                rg_owner_yield <= False;
                rg_accum_owner_state <= ACCUM_OWNER_RESPONSE;
                cnt_owner_pipelined <= cnt_owner_pipelined + 1;
            end else begin
                rg_owner_yield <= !rg_owner_local;
                rg_accum_owner_state <= ACCUM_OWNER_IDLE;
            end
        end else begin
            let old <- oc_bram.portB.response.get;
            let nk <- oc_nk_bram.portB.response.get;
            let next_page <- oc_np_bram.portB.response.get;
            let next_loc = accumSuccessor(rg_owner_request.body.loc, nk, next_page, LOC_OFFCHIP);
            if (ownerFrameReady(rg_owner_request, nk, next_loc)) begin
                rg_owner_result <= accumUpdate(old, rg_owner_request);
                rg_owner_next <= next_loc;
                rg_accum_owner_state <= ACCUM_OWNER_WRITE;
            end else
                rg_accum_owner_state <= ACCUM_OWNER_READ;
        end
    endrule

    // Off-chip execution keeps its credit-controlled write/commit stages.
    // SRAM writes are issued with the read response above.
    rule accum_owner_write (rg_accum_owner_state == ACCUM_OWNER_WRITE && oc_wr_grant_w);
        oc_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: ocAddr(rg_owner_mapping.set, rg_owner_request.body.loc.idx),
            datain: rg_owner_result });
        cnt_offchip_tiles_written <= cnt_offchip_tiles_written + 1;
        rg_accum_owner_state <= ACCUM_OWNER_DONE;
    endrule

    // Writeback has committed. Deposit its completion and release the owner
    // before waiting for the network or the local result-token slot.
    rule accum_owner_done (rg_accum_owner_state == ACCUM_OWNER_DONE);
        depositOwnerResult(rg_owner_result);
        rg_owner_yield <= !rg_owner_local;
        rg_accum_owner_state <= ACCUM_OWNER_IDLE;
    endrule

    // ================================================================
    // Accumulate RMW: read-modify-write on stored tiles (subsequent groups)
    // Uses portB for read, portA for write-back so req+rsp can pipeline
    // to achieve 1 tile/cycle throughput (vs 0.5 with single port).
    // ================================================================
    (* preempts = "phase7_accum_rmw_req, phase7_store" *)
    (* preempts = "phase7_accum_rmw_req, phase6b_prefer_onchip" *)
    rule phase7_accum_rmw_req (w_data_in_msg matches tagged Valid .cm
                           &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                           &&& inner_data matches tagged Tag_Tile .tile_data
                           &&& rg_accum_rank matches tagged Valid .ar
                           &&& rg_accum_filled &&& !rg_accum_singleton_ready
                           &&& rg_accum_owner_state == ACCUM_OWNER_IDLE
                           &&& !rg_accum_waiting &&& !owner_lookup_reserved
                           &&& (vpLocIsLocal(rg_accum_cursor, px, py)
                                && w_accum_vp_map.kind == LOC_ONCHIP)
                           &&& st_val < (rg_parallel_active ? ar : npDrain(ar))
                           // No tile carries an end token any more, so a sub-drain
                           // tile is always accumulated here; the forced flush
                           // (buffer.rs force_drain_accum_on_close) is triggered by
                           // the trailing Tag_EndToken beat instead, in
                           // phase7_accum_force_drain_on_end.
                           &&& !rg_evicting
                           &&& !rg_accum_bram_pending[1]
                           &&& !w_reconfiguring &&& !w_restoring);
        // Parallel (blocked) layout walks (set_idx, frame); nonparallel follows
        // the virtual chain. Nonparallel uses the oracle
        // sub-piece boundary (max(ar-2,0)) for the cursor rewind, not rg_rank.
        StopToken eff_rank = rg_parallel_active
                                 ? (rg_parallel_linear_to_blocked ? 1 : 2)
                                 : npSub(ar);
        PMUFrameId frame_idx = rg_accum_cursor.idx;
        PMUSetId phys_set = w_accum_vp_map.set;
        Bit#(ON_ADDR_W) addr = onAddr(phys_set, frame_idx);

        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });

        rg_accum_bram_addr[1]    <= addr;
        // BRAM may return stale data on a same-address read/write. Carry the
        // just-written value with this request and use it at response time.
        rg_accum_forwarded[1] <= accumForwardedValue(addr);
        rg_accum_incoming_tile[1] <= tile_data;
        rg_accum_bram_pending[1] <= True;
        rg_accum_is_drain[1]     <= False;
        rg_accum_dirty           <= True;
        // Accum tiles never reach phase7_store, so latch t_st here too: an
        // end-token-forced drain has no tile of its own to inherit it from.
        rg_last_store_t_st       <= t_st_val;

        StopEval se = processStopToken(st_val, eff_rank);
        Bool rewind_piece = rg_parallel_active ? st_val >= ar - 1 : se.emit;
        if (rewind_piece) begin
            rg_accum_cursor <= vpRefToLoc(rg_accum_head, 0);
            if (rg_parallel_active)
                rg_accum_head_index <= rg_accum_first_head_index;
        end else if (rg_parallel_active && se.emit) begin
            UInt#(8) next_head = zeroExtend(rg_accum_head_index) + 1;
            if (next_head >= rg_all_row_head_count)

`ifdef RTL_FREEZE
                        pw_internal_errors[22].send();
`else
                        $fatal(1, "parallel accumulator exceeds captured layout heads");
`endif

            rg_accum_cursor <= vr_all_row_heads[next_head];
            rg_accum_head_index <= truncate(next_head);
        end else begin
            // Pooled pages derive frame links from their exact length;
            // only head/tail metadata is initialized in SRAM.
            NextKind nk = rg_small_ready
                ? (frame_idx == truncate(rg_small_length - 1) ? NEXT_NONE : NEXT_FRAME)
                : accum_metadata_kind;
            if (nk == NEXT_FRAME)
                rg_accum_cursor <= vpRefToLoc(vpLocToRef(rg_accum_cursor), frame_idx + 1);
            else if (nk == NEXT_SET)
                rg_accum_cursor <= vpRefToLoc(accum_metadata_next, 0);
            else

`ifdef RTL_FREEZE
                        pw_internal_errors[23].send();
`else
                        $fatal(1, "accumulator addend exceeds buffered piece");
`endif

        end

        `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM RMW REQ pos=%0d set=%0d frame=%0d st=%0d",
                 $time, px, py, rg_accum_cursor.idx, phys_set, frame_idx, st_val));
        w_data_in_accept <= True;
    endrule

    (* preempts = "phase7_accum_rmw_rsp, phase7_store" *)
    rule phase7_accum_rmw_rsp (rg_accum_bram_pending[0] &&& !rg_accum_is_drain[0]);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile old_tt = fromMaybe(unpack(raw), rg_accum_forwarded[0]);
        Tile new_t = add_tile(old_tt.t, rg_accum_incoming_tile[0]);
        PMUTaggedTile result_tt = PMUTaggedTile {
            t: new_t, st: old_tt.st, t_st: old_tt.t_st, et: old_tt.et };
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: rg_accum_bram_addr[0],
            datain: pack(result_tt)
        });
        rg_accum_bram_pending[0] <= False;
        w_accum_forward <= tagged Valid tuple2(rg_accum_bram_addr[0], result_tt);
        // End-token forced drains retain their conservative writeback guard.
        w_accum_wb.send();
    endrule

    // ================================================================
    // Accumulate drain: final RMW + token emission
    // Uses portB for read, portA for write-back (same as RMW above).
    // ================================================================
    (* preempts = "phase7_accum_drain_req, phase7_store" *)
    (* preempts = "phase7_accum_drain_req, phase6b_prefer_onchip" *)
    (* preempts = "phase7_accum_drain_req, apply_pending_nk_none" *)
    rule phase7_accum_drain_req (w_data_in_msg matches tagged Valid .cm
                             &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                             &&& inner_data matches tagged Tag_Tile .tile_data
                             &&& rg_accum_rank matches tagged Valid .ar
                             &&& rg_accum_filled &&& !rg_accum_singleton_ready
                             &&& rg_accum_owner_state == ACCUM_OWNER_IDLE
                             &&& !rg_accum_waiting &&& !owner_lookup_reserved
                             &&& (vpLocIsLocal(rg_accum_cursor, px, py)
                                  && w_accum_vp_map.kind == LOC_ONCHIP)
                             // Drain on the stop-token trigger. The end-token arm
                             // (buffer.rs force_drain_accum_on_close) now lives in
                             // phase7_accum_force_drain_on_end, because the end
                             // token no longer rides a data tile.
                             &&& st_val >= (rg_parallel_active ? ar : npDrain(ar))
                             &&& !rg_evicting
                             &&& !rg_emit_cooldown
                             // Parallel-accum fill suppresses per-m-group tokens,
                             // so the slot is free here and the drain_rsp emits the
                             // single read trigger into it. Don't gate on the slot
                             // for the parallel path (non-parallel still emits its
                             // drain token from that slot, so it keeps the guard).
                             &&& (rg_parallel_active || !isValid(rg_pending_token_out[0]))
                             &&& !rg_accum_bram_pending[1]
                             &&& !w_reconfiguring &&& !w_restoring);
        PMUFrameId frame_idx = rg_accum_cursor.idx;
        PMUSetId phys_set = w_accum_vp_map.set;
        Bit#(ON_ADDR_W) addr = onAddr(phys_set, frame_idx);

        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });

        rg_accum_bram_addr[1]     <= addr;
        rg_accum_forwarded[1]     <= accumForwardedValue(addr);
        rg_accum_incoming_tile[1] <= tile_data;
        // Forced (end-token) drain: the trigger tile sits BELOW the drain
        // threshold, so substitute the virtual trigger buffer.rs uses
        // (st = drain threshold + 1); the drain response's np_emit_st =
        // saved_st - 1 then lands on npDrain(ar) = ar, matching dfsim's
        // force_drain_accum_on_close (last.st = accum_rank_df - 1).
        StopToken np_thresh = npDrain(ar);
        Bool forced = !rg_parallel_active && st_val < np_thresh;
        rg_accum_saved_st      <= forced ? (np_thresh + 1) : st_val;
        rg_accum_saved_t_st    <= t_st_val;
        rg_accum_saved_et      <= rg_data_stream_closed ? 1 : 0;
        rg_accum_bram_pending[1] <= True;
        rg_accum_is_drain[1]      <= True;
        rg_accum_dirty            <= False;

        `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM DRAIN REQ pos=%0d st=%0d",
                 $time, px, py, rg_accum_cursor.idx, st_val));

        rg_accum_filled <= False;
        rg_accum_singleton_ready <= False;
        rg_accum_head_index <= 0;
        rg_accum_first_head_index <= 0;
        w_data_in_accept <= True;
    endrule

    (* preempts = "phase7_accum_drain_rsp, phase7_store" *)
    rule phase7_accum_drain_rsp (rg_accum_bram_pending[0] &&& rg_accum_is_drain[0]);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile old_tt = fromMaybe(unpack(raw), rg_accum_forwarded[0]);
        Tile new_t = add_tile(old_tt.t, rg_accum_incoming_tile[0]);

        StopToken drain_st = rg_accum_saved_st - fromMaybe(0, rg_accum_rank) + 2;
        StopEval se = processStopToken(drain_st, rg_rank);
        // Non-parallel accumulator collapses EXACTLY the reduced level and passes
        // everything above through (oracle: out_st = in_st - 1). The parallel
        // path keeps its drain_st-based outer_boost transform below.
        StopToken np_emit_st = (rg_accum_saved_st >= 1) ? (rg_accum_saved_st - 1) : 0;
        // dfsim accum_ingest: drained tile inherits the trigger's t_st,
        // decremented when the accumulator collapses a logical dim.
        TileSt drain_t_st = rg_accum_reduces_t_st ? satSubTileSt(rg_accum_saved_t_st, 1) : rg_accum_saved_t_st;
        // Parallel B2L: keep the stored blocked stop token (like the RMW path and
        // a non-accum B2L store) so the strided read sees an identical layout;
        // the read engine derives output stop tokens from position. Non-parallel
        // accum collapses the reduced level into the stored st (se.new_st).
        StopToken store_back_st = rg_parallel_active ? old_tt.st : np_emit_st;
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: rg_accum_bram_addr[0],
            datain: pack(PMUTaggedTile { t: new_t, st: store_back_st, t_st: drain_t_st, et: rg_accum_saved_et })
        });

        `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM DRAIN RSP drain_st=%0d emit_st=%0d par=%0d",
                 $time, px, py, drain_st, se.new_st, rg_parallel_active));

        if (rg_parallel_active) begin
            publishParallelAccumResult(np_emit_st, rg_accum_saved_et);
        end else begin
            publishAccumResult(np_emit_st, drain_t_st, rg_accum_saved_et);
        end
        // Drain rewrites the accumulated value, not its links. If the fill
        // already committed every pending NEXT_NONE, there is no metadata work
        // for an extra cooldown cycle. Keep the parallel path unchanged.
        rg_emit_cooldown <= rg_parallel_active
            || isValid(rg_pending_nk_none_on[0])
            || isValid(rg_pending_nk_none_oc[0]);
        rg_accum_bram_pending[0] <= False;
    endrule

    rule update_accum_reclaim_grace (pw_accum_result_published || rg_accum_reclaim_grace != 0);
        rg_accum_reclaim_grace <= pw_accum_result_published
            ? fromInteger(valueOf(AccumReclaimCycles)) : rg_accum_reclaim_grace - 1;
    endrule

    // ================================================================
    // Issue local load (BRAM: split into req + rsp)
    // ================================================================

    Wire#(Bool) start_offchip_latency <- mkDWire(False);
    // Reconstruct retile metadata independently of the storage tier.
    function PMUTaggedTile stampParallelTile(PMUTaggedTile tt,
            UInt#(8) tile_in_chunk, UInt#(8) row_in_mgroup,
            UInt#(8) chunk_col, UInt#(8) mgroup_idx);
            UInt#(8) max_heads = rg_parallel_linear_to_blocked
                                     ? rg_par_rows_per_mgroup
                                     : rg_parallel_n;
            Bool is_last_tile_in_chunk =
                (tile_in_chunk + 1 == rg_par_cols_per_chunk);
            Bool is_last_head = (row_in_mgroup + 1 == max_heads);

            Bool is_last_cc = (chunk_col + 1 ==
                               (rg_parallel_linear_to_blocked ? rg_parallel_n
                                                              : rg_par_rows_per_mgroup));
            // The m-group index increments globally across every block (matrix)
            // in the stream and is used as-is for head addressing. "Last m-group"
            // must be evaluated PER BLOCK, otherwise it only ever fires for the
            // first block and every subsequent matrix loses its terminator
            // (observed: block 0 ends st=4, later blocks max out at st=3, the
            // stream-end token never appears, and the consumer deadlocks).
            UInt#(8) mg_in_block = (rg_parallel_m == 0)
                                       ? mgroup_idx
                                       : (mgroup_idx % rg_parallel_m);
            Bool is_last_mg = (mg_in_block + 1 == rg_parallel_m);

            // Re-sum the outer-dimension stop token onto the block terminator.
            // The reblock's internal terminator (st=4 for L2B, st=2 for B2L)
            // already represents the matrix boundary. The matrix-boundary head
            // carries that same boundary at level == eff_rank, plus one extra
            // level for every outer dimension that also closes here. So the
            // additional outer levels to re-sum are head_st - eff_rank (a pure
            // matrix boundary contributes 0; the stream end and higher outer
            // boundaries contribute 1, 2, ...). eff_rank is the parallel
            // head-capture rank (1 for L2B, 2 for B2L), matching phase7_store.
            StopToken eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
            // Outer boost is sourced from the store-latched matrix outer level so
            // it survives every read-side synthetic re-drive (replay/self-issue),
            // which would otherwise present st=0 for the terminator's m-group.
            StopToken outer_boost = (rg_par_matrix_head_st >= eff_rank)
                                        ? (rg_par_matrix_head_st - eff_rank) : 0;

            if (rg_parallel_linear_to_blocked) begin
                if (is_last_tile_in_chunk && is_last_head && is_last_cc && is_last_mg)
                    tt.st = 4 + outer_boost;
                else if (is_last_tile_in_chunk && is_last_head && is_last_cc)
                    tt.st = 3;
                else if (is_last_tile_in_chunk && is_last_head)
                    tt.st = 2;
                else if (is_last_tile_in_chunk)
                    tt.st = 1;
                else
                    tt.st = 0;
            end else begin
                // Blocked-to-linear: row-major output, matrix terminator is
                // st=2 (st=1 = end of row). Same per-block + outer re-summing
                // logic as L2B: is_last_mg is block-relative and the outer
                // boundary level is re-added on the matrix terminator.
                if (is_last_tile_in_chunk && is_last_head && is_last_cc && is_last_mg)
                    tt.st = 2 + outer_boost;
                else if (is_last_tile_in_chunk && is_last_head)
                    tt.st = 1;
                else
                    tt.st = 0;
            end

            Bool is_terminator =
                is_last_tile_in_chunk && is_last_head && is_last_cc && is_last_mg;
            Bool is_last_repeat = (rg_internal_repeat_max == 0)
                || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);

            // Repeat-promote: a section terminator (the tile carrying
            // st >= rg_repeat_rank; every interior tile of a section has
            // st < rg_repeat_rank) is FLATTENED down to exactly rg_repeat_rank
            // on every non-final pass -- even if its natural (no-repeat)
            // value is higher, e.g. this section also closes an outer
            // dimension (matrix boundary, outer_boost) -- because that outer
            // closure hasn't really happened yet; the section is about to
            // repeat. Only on the section's OWN FINAL pass does the
            // terminator show its true natural value + 1, the +1
            // representing the repeat dimension itself now also closing on
            // top of whatever outer levels the natural value already
            // represents. Mirrors elasticy-rust-sim's smu.rs
            // (parallel_l2b_repeat_promote_rank3_splits_intramatrix_sections),
            // itself verified byte-for-byte against hwsim-df's dfsim
            // reference for this exact PMU0 production config.
            if (rg_repeat_promotes && tt.st >= rg_repeat_rank) begin
                if (is_last_repeat)
                    tt.st = tt.st + 1;
                else
                    tt.st = rg_repeat_rank;
            end

            // Stamp the data-path end token on the true final tile of the
            // stream: the matrix terminator (all is_last_* true), on the last
            // repeat. Use the latched stream et (rg_par_matrix_et) because
            // matrix-level replays re-drive m-groups with et=0. Every other
            // parallel tile is forced to et=0, overriding any stored et that
            // landed on a permuted tile when the data was stored.
            tt.et = (is_terminator && is_last_repeat) ? rg_par_matrix_et : 0;
        return tt;
    endfunction

    // Advance the retile traversal. A row switch returns the current location
    // as a continuation marker; Invalid marks the end of a parallel section.
    function ActionValue#(Tuple2#(Maybe#(VPStorageLoc), Bool)) advanceParallelRead(
            VPStorageLoc loc, Maybe#(VPStorageLoc) nxt, Bool remote_stream, Bool local_pipeline);
        actionvalue
            Maybe#(VPStorageLoc) logical_next = nxt;
            Bool line_done = False;
            UInt#(8) next_tile = rg_pr_tile_in_chunk + 1;
            Bool row_done = (next_tile == rg_par_cols_per_chunk);
            rg_pr_tile_in_chunk <= row_done ? 0 : next_tile;
            UInt#(8) max_heads = rg_parallel_linear_to_blocked
                                     ? rg_par_rows_per_mgroup : rg_parallel_n;
            if (row_done) begin
                Vector#(MAX_PARALLEL_HEADS, VPStorageLoc) upd_heads = rg_parallel_heads;
                if (nxt matches tagged Valid .nloc)
                    upd_heads[rg_pr_row_in_mgroup] = nloc;
                rg_parallel_heads <= upd_heads;
                UInt#(8) next_row = rg_pr_row_in_mgroup + 1;
                if (next_row == max_heads) begin
                    rg_pr_row_in_mgroup <= 0;
                    rg_next_pending_load <= tagged Invalid;
                    logical_next = tagged Invalid;
                    line_done = True;
                end else begin
                    rg_pr_row_in_mgroup <= next_row;
                    rg_next_pending_load <= tagged Valid rg_parallel_heads[next_row];
                    logical_next = tagged Valid loc;
                end
            end else begin
                if (nxt matches tagged Valid .nloc
                    &&& !remote_stream
                    &&& (vpLocSamePage(nloc, loc)
                         || (local_pipeline && vpLocIsLocal(nloc, px, py))))
                    rg_next_pending_load <= nxt;
                else begin
                    rg_next_pending_load <= tagged Invalid;
                    line_done = True;
                end
            end
            return tuple2(logical_next, line_done);
        endactionvalue
    endfunction

    // Re-arms the off-chip latency countdown when a set read CONTINUES to its
    // next frame (nk == NEXT_FRAME). Without this, only the FIRST frame of an
    // off-chip set is ever delivered: the two start sites above/below are
    // guarded by !oc_read_active, and phase9_offchip_bram_issue only fires at
    // lat_rem == 1, so after the first response lat_rem parks at 0 with
    // oc_read_active still True and the reader wedges forever (GH issue #2:
    // the AccumLogicalTile scratch PMU froze mid-echo the moment its backlog
    // spilled past the 1024-tile on-chip capacity).
    PulseWire pw_ofc_chain_next_frame <- mkPulseWire;

    rule count_chained_chunks (pw_chunk_chained || pw_chained_chunk_retired);
        rg_chained_chunks <= rg_chained_chunks
                            + (pw_chunk_chained ? 1 : 0)
                            - (pw_chained_chunk_retired ? 1 : 0);
    endrule

    function PMUReadReq issueContext();
        return fromMaybe(fromMaybe(?, rg_next_to_dequeue), rg_chained_issue_context);
    endfunction

    // A short chunk can reach terminal issuance just before its next token.
    // Give lookahead at most two cycles to catch up, without waiting when an
    // ordinary stream's End is already arriving. The bound lets a feedback
    // producer observe this result before it supplies another chunk.
    Bool small_input_closing = False;
    if (w_data_in_msg matches tagged Valid .closing_msg
        &&& closing_msg.body matches tagged Tag_EndToken)
        small_input_closing = True;
    Bool small_terminal = small_accum_collapses
        || (fromMaybe(?, rg_next_pending_load).idx == truncate(rg_small_length - 1));
    Bool small_terminal_waiting = rg_small_ready && small_terminal
        && rg_small_length <= 3 && rg_small_repeats == 1
        && isValid(rg_next_pending_load) && !isValid(rg_token_lookahead_loc)
        && (small_accum_collapses || (!small_input_closing && !isValid(w_accepted_lookahead)))
        && !rg_token_stream_closed && !rg_data_stream_closed && rg_small_read_wait < 2;
    rule small_terminal_delay (small_terminal_waiting && !w_reconfiguring);
        rg_small_read_wait <= rg_small_read_wait + 1;
    endrule

    // Passthrough tail-guard livelock (companion to pt_stall in the body below).
    //
    // phase8_issue_load_req's guard used to test only isValid(rg_next_pending_load);
    // the tail guard was checked inside the body. So once the passthrough reader
    // caught up to the write tail it re-fired EVERY cycle while issuing nothing --
    // and the scheduler lists phase8_issue_load_req as a blocking rule for
    // phase7_accept_data_end_token. The reader therefore spun waiting for an end
    // token whose acceptance its own spinning prevented, and the final tile of every
    // passthrough stream never drained (mkPMUPassthroughStreamTest stalls at 39/40).
    //
    // Hoisting the condition into the guard fixes it: a reader that cannot make
    // progress simply does not fire, leaving the end-token rule free to run. This
    // only removes no-op firings -- when the guard is True the body behaved
    // identically before -- so no other mode's behavior changes.
    //
    // A tail that has not been previewed yet is not stalled: the body reads and
    // emits its payload once (pt_preview) and sets rg_pt_tail_sent. Only after
    // that does the reader wait here, so it still never spins.
    Bool pt_preview_open = !rg_pt_tail_sent && !rg_pt_end_stored;
    Bool pt_issue_stalled = False;
    if (rg_passthrough &&& rg_next_pending_load matches tagged Valid .pt_loc) begin
        VPMapping pt_map = w_pending_load_vp_map;
        if (vpLocIsLocal(pt_loc, px, py) && pt_map.kind == LOC_ONCHIP) begin
            NextKind pt_nk = rg_small_ready
                ? (small_accum_collapses || pt_loc.idx == truncate(rg_small_length - 1)
                       ? NEXT_NONE : NEXT_FRAME)
                : readNextKind(onAddr(pt_map.set, pt_loc.idx));
            Bool pt_tail = !isValid(rg_last_written)
                || (rg_last_written.Valid.x == pt_loc.x
                    && rg_last_written.Valid.y == pt_loc.y
                    && rg_last_written.Valid.vp == pt_loc.vp
                    && rg_last_written.Valid.idx == pt_loc.idx);
            pt_issue_stalled = pt_tail && !(rg_pt_end_stored && pt_nk == NEXT_NONE)
                               && !pt_preview_open;
        end
    end

    Bool issue_load_ready = rg_accum_owner_state == ACCUM_OWNER_IDLE && !owner_lookup_reserved
                            && !pt_issue_stalled
                            && isValid(rg_next_pending_load)
                            && !rg_retirement_request_sent
                            && !rg_load_bram_pending[1]
                            && !rg_accum_bram_pending[1]
                            && !rg_nbr_bram_pending[0]
                            && !rg_evict_bram_pending
                            && load_queue.hasReadSpace
                            && !(isValid(rg_oc_nbr_loc)
                                  && vpLocIsLocal(fromMaybe(?, rg_next_pending_load), px, py)
                                  && w_pending_load_vp_map.kind == LOC_OFFCHIP)
                            && !w_reconfiguring && !oc_read_active && configured == CONFIGURED;

    function PMUReqDataMsg remoteLoadRequest(VPStorageLoc loc);
        PMUReqDataMsg req = msgReqLoad(px, py, loc, loc.x, loc.y);
        if (rg_pr_reading)
            begin
            // Remote transport serves at most the remainder of one
            // physical page. Geometry counters stay16-bit; the
            // independent eight-frame page-burst limit stays8-bit.
            UInt#(16) chunk_left = zeroExtend(rg_par_cols_per_chunk) - zeroExtend(rg_pr_tile_in_chunk);
            UInt#(16) page_left = fromInteger(valueOf(FRAMES_PER_SET)) - zeroExtend(loc.idx);
            req.body.frame_limit = truncate(min(chunk_left, page_left));
        end
        // A release-on-End stream can finish inside a remote page.
        // Its final store did not carry an in-band stop, so the
        // owner's next-kind metadata need not terminate that page.
        if (!rg_pr_reading && rg_release_on_et && rg_data_stream_closed
            &&& rg_et_last_loc matches tagged Valid .tail
            &&& vpLocSamePage(loc, tail)) begin
            req.body.frame_limit = zeroExtend(tail.idx) - zeroExtend(loc.idx) + 1;
            req.body.discard_successor = True;
        end
        return req;
    endfunction

    // The pool and general readers share one issue body. Only the pool's
    // terminal wait observes same-cycle data input, so only the general reader
    // may publish a final storage read to same-cycle admission.
    function Action issueLoad(Bool publish_final_read) = action
        rg_small_read_wait <= 0;
        Maybe#(VPStorageLoc) issue_lookahead_loc = rg_token_lookahead_loc;
        Bool issue_lookahead_dealloc = rg_token_lookahead_dealloc;
        StopToken issue_lookahead_st = rg_token_lookahead_st;
        if (!isValid(issue_lookahead_loc)
            && (rg_internal_repeat_max == 0 || rg_loads_initiated == rg_internal_repeat_max)
            && !rg_parallel_active && !isValid(rg_accum_rank) && !rg_passthrough
            &&& w_accepted_lookahead matches tagged Valid .fresh) begin
            issue_lookahead_loc = tagged Valid makeVPLoc(fresh.x, fresh.y, fresh.vp, fresh.idx);
            issue_lookahead_dealloc = fresh.dealloc;
            issue_lookahead_st = fresh.st;
        end


        VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
        Bool is_local = vpLocIsLocal(loc, px, py);
        rg_last_issued_page <= tagged Valid loc;
        `PMU_L1(("[%0t] PMU[%0d,%0d] ISSUE: vp=%0d idx=%0d owner=(%0d,%0d) local=%0d",
                 $time, px, py, loc.vp, loc.idx, loc.x, loc.y, pack(is_local)));
        VPMapping loc_map = is_local ? w_pending_load_vp_map
                                     : VPMapping { kind: LOC_ONCHIP, set: 0 };

        if (is_local && loc_map.kind == LOC_ONCHIP) begin
            NextKind nk_val = rg_small_ready
                ? (small_accum_collapses || loc.idx == truncate(rg_small_length - 1) ? NEXT_NONE : NEXT_FRAME)
                : readNextKind(onAddr(loc_map.set, loc.idx));
            // Passthrough tail guard: never read the current tail frame
            // (rg_last_written) while the stream is still growing -- its NextKind is
            // written by a deferred update and would race the concurrent store. Only
            // once the end-token tile is stored AND the tail's link has settled to
            // NEXT_NONE do we read the final frame (which terminates the read). All
            // non-tail frames are already fully linked (a later frame linked them), so
            // reading them is race-free.
            Bool pt_is_tail = rg_passthrough
                && (!isValid(rg_last_written)
                    || (rg_last_written.Valid.x == loc.x
                        && rg_last_written.Valid.y == loc.y
                        && rg_last_written.Valid.vp == loc.vp
                        && rg_last_written.Valid.idx == loc.idx));
            Bool pt_stall = pt_is_tail && !(rg_pt_end_stored && nk_val == NEXT_NONE);
            // Passthrough tail preview (GH #80). The guard above only protects the
            // tail's LINK; its payload was committed by the store at least a cycle ago
            // and is never written again. So read and emit the payload now, but do not
            // follow or retire the frame: keep rg_next_pending_load on it and read it
            // again once it is linked or the stream has ended. That second read
            // (pt_resolve) takes the ordinary path below, so deallocation, page
            // crossing and the trailing End are unchanged; only its payload is not
            // presented again. Without the preview the newest tile waits for its
            // successor or the data_in End, which deadlocks a Scan feedback loop.
            // After the End has been stored the tail is read the ordinary way.
            Bool pt_preview = pt_stall && pt_preview_open;
            if ((nk_val != NEXT_PENDING && !pt_stall) || pt_preview) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False,
                    address: onAddr(loc_map.set, loc.idx), datain: ?
                });
                rg_load_bram_pending[1] <= True;
                rg_load_saved_nk <= nk_val;
                Bool next_issued = False;
                rg_load_saved_loc <= loc;
                rg_load_saved_pt_preview <= pt_preview;
                rg_load_saved_pt_resolve <= rg_passthrough && rg_pt_tail_sent;
                if (rg_passthrough)
                    rg_pt_tail_sent <= pt_preview;
                rg_pr_saved_tile_in_chunk <= rg_pr_tile_in_chunk;
                rg_pr_saved_row_in_mgroup <= rg_pr_row_in_mgroup;
                rg_pr_saved_chunk_col <= rg_pr_chunk_col;
                rg_pr_saved_mgroup_idx <= rg_pr_read_mgroup_idx;
                rg_pr_saved_reading <= rg_pr_reading;

                Bool req_load_dealloc;
                StopToken req_load_st;
                if (rg_small_ready) begin
                    Bool final_repeat = rg_small_read_iteration == rg_small_repeats;
                    req_load_dealloc = final_repeat && issueContext().dealloc;
                    req_load_st = final_repeat ? issueContext().st : 0;
                end else if (rg_pr_reading) begin
                    // Free storage incrementally AS the parallel read drains:
                    // a row's frames live in one set, so once a read reaches the
                    // row's last frame (nk != NEXT_FRAME -> end-of-set/stream) on
                    // the LAST repeat (earlier repeats must keep the data for
                    // replay), mark dealloc so do_ack frees that set. Deferring
                    // the dealloc to only the very last element of the matrix
                    // (the previous behavior) leaves every other row resident,
                    // which under one-matrix-at-a-time backpressure wedges the
                    // store waiting for space that is never reclaimed.
                    Bool last_rpt_pr = (rg_internal_repeat_max == 0)
                                       || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
                    Bool row_set_ends = (nk_val != NEXT_FRAME);
                    req_load_dealloc = last_rpt_pr && row_set_ends;
                    req_load_st = 0;
                    if (last_rpt_pr) pw_capacity_parallel_issue.send();
                end else if (rg_internal_repeat_max > 0) begin
                    Bool is_last_repeat_load = (rg_loads_initiated == rg_internal_repeat_max);
                    req_load_dealloc = is_last_repeat_load ? rg_repeat_dealloc : False;
                    req_load_st = is_last_repeat_load ? rg_repeat_st : 0;
                end else begin
                    req_load_dealloc = issueContext().dealloc;
                    req_load_st = issueContext().st;
                end
                rg_load_saved_dealloc <= req_load_dealloc;
                rg_load_saved_st <= req_load_st;

                Maybe#(VPStorageLoc) nxt = tagged Invalid;
                if (nk_val == NEXT_FRAME)
                    nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
                else if (nk_val == NEXT_SET) begin
                    VPReference np_ref = mem_np.sub(truncate(pack(loc_map.set)));
                    nxt = tagged Valid vpRefToLoc(np_ref, 0);
                end
                if (!rg_pr_reading && !rg_shuffle && !rg_passthrough
                    && req_load_dealloc && !isValid(nxt)) begin
                    if (publish_final_read) pw_capacity_final_read.send();
                    else pw_capacity_pool_final_read.send();
`ifdef STORAGE_CAPACITY_TRACE
                    $display("[%0t] STORAGE_FINAL_ISSUE[%0d,%0d]", $time, px, py);
`endif
                end
                if (rg_pr_reading) begin
                    let advance <- advanceParallelRead(loc, nxt, False, True);
                    rg_load_saved_nxt <= tpl_1(advance);
                    // Bind the continuation to this response rather than a
                    // global last-issued page that can advance before retirement.
                    if (nxt matches tagged Valid .nloc
                        &&& rg_pr_tile_in_chunk + 1 != rg_par_cols_per_chunk
                        &&& vpLocIsLocal(nloc, px, py))
                        next_issued = True;
                    if (tpl_2(advance)) begin
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end
                end else if (pt_preview) begin
                    // The tail's successor is unknown: stay on this frame.
                    rg_load_saved_nxt <= tagged Invalid;
                end else begin
                    rg_load_saved_nxt <= nxt;
                    if (nxt matches tagged Valid .nloc
                        &&& vpLocIsLocal(nloc, px, py)) begin
                        rg_next_pending_load <= nxt;
                        next_issued = True;
                    end else if (nk_val == NEXT_NONE && rg_small_ready
                                 && rg_small_read_iteration < rg_small_repeats) begin
                        VPStorageLoc head = makeVPLoc(loc.x, loc.y, loc.vp, 0);
                        rg_next_pending_load <= tagged Valid head;
                        rg_chained_issue_context <= tagged Valid issueContext();
                        rg_small_read_iteration <= rg_small_read_iteration + 1;
                        pw_chunk_chained.send();
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end else if (!isValid(nxt) && rg_internal_repeat_max > 0
                                 && rg_loads_initiated < rg_internal_repeat_max) begin
                        rg_next_pending_load <= tagged Valid rg_repeat_base;
                        rg_loads_initiated <= rg_loads_initiated + 1;
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end else if (nk_val == NEXT_NONE
                                 && (rg_internal_repeat_max == 0 || rg_loads_initiated == rg_internal_repeat_max)
                                 && !rg_passthrough && isValid(issue_lookahead_loc)
                                 && rg_chained_chunks < maxBound) begin
                        VPStorageLoc la = fromMaybe(?, issue_lookahead_loc);
                        if (rg_small_ready) rg_small_read_iteration <= 1;
                        Bool la_dealloc = issue_lookahead_dealloc;
                        if (rg_internal_repeat_max > 1) begin
                            rg_repeat_base <= la;
                            rg_repeat_st <= issue_lookahead_st;
                            rg_repeat_dealloc <= issue_lookahead_dealloc;
                            rg_loads_initiated <= 1;
                            la_dealloc = False;
                        end
                        rg_next_pending_load <= tagged Valid la;
                        rg_chained_issue_context <= tagged Valid PMUReadReq {
                            x: la.x, y: la.y, vp: la.vp, idx: la.idx,
                            dealloc: la_dealloc,
                            st: issue_lookahead_st };
                        pw_lookahead_consumed.send();
                        pw_chunk_chained.send();
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end else begin
                        rg_next_pending_load <= tagged Invalid;
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end
                end
                rg_load_saved_next_issued <= next_issued;
            end
        end else if (is_local && loc_map.kind == LOC_OFFCHIP) begin
            if (oc_rd_grant_w && !oc_read_active
                && rg_accum_owner_state == ACCUM_OWNER_IDLE) begin
                oc_read_active <= True;
                start_offchip_latency <= True;
            end
        end else begin
            let dir = routingDirection(px, py, loc.x, loc.y);
            if (dir matches tagged Valid .dd) begin
                if (fifo_out_req_data[pack(dd)].notFull) begin
                    fifo_out_req_data[pack(dd)].enq(pack(remoteLoadRequest(loc)));
                    rg_next_pending_load <= tagged Invalid;
                end
            end
        end
    endaction;

    // ConfigReg reader state does not serialize same-cycle admission.
    // Preserve reader priority while granting the off-chip port to one user.
    (* preempts = "accum_owner_start, (phase8_issue_load_req, phase8_issue_load_req_small)" *)
    (* preempts = "(phase8_issue_load_req, phase8_issue_load_req_small), phase7_accum_rmw_req" *)
    (* preempts = "(phase8_issue_load_req, phase8_issue_load_req_small), phase7_accum_drain_req" *)
    rule phase8_issue_load_req (!rg_small_ready && issue_load_ready);
        issueLoad(True);
    endrule

    rule phase8_issue_load_req_small (rg_small_ready && !small_terminal_waiting && issue_load_ready);
        issueLoad(False);
    endrule

    (* preempts = "phase8_issue_load_rsp, phase7_accum_rmw_rsp" *)
    (* preempts = "phase8_issue_load_rsp, phase7_accum_drain_rsp" *)
    rule phase8_issue_load_rsp (rg_load_bram_pending[0] &&& load_buf.notFull);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        VPStorageLoc loc = rg_load_saved_loc;
        NextKind nk_val = rg_load_saved_nk;
        Maybe#(VPStorageLoc) nxt = rg_load_saved_nxt;

        `PMU_L1(("[%0t] PMU[%0d,%0d] LOAD RSP: vp=%0d idx=%0d tile=%h st=%0d nk=%0d",
                 $time, px, py, loc.vp, loc.idx, tt.t, tt.st, nk_val));
        cnt_tiles_loaded <= cnt_tiles_loaded + 1;

        Bool load_dealloc = rg_load_saved_dealloc;
        StopToken load_st = rg_load_saved_st;

        if (rg_pr_saved_reading) begin
            tt = stampParallelTile(tt, rg_pr_saved_tile_in_chunk,
                rg_pr_saved_row_in_mgroup, rg_pr_saved_chunk_col, rg_pr_saved_mgroup_idx);
        end else begin
            if (nk_val == NEXT_NONE && !rg_release_on_et && !rg_passthrough) begin
                // A non-parallel accumulator's drain token already carries the
                // FINAL reduced terminator (saved_st-1, oracle out_st = in_st-1),
                // which can be below the bufferize rank. Emit it directly. A plain
                // bufferize set's terminator instead sits at the bufferize rank,
                // so re-add rg_rank to the token-relative stop level.
                // Release-on-end-token and passthrough store natural stop
                // levels, including the terminator, without reconstruction.
                tt.st = (isValid(rg_accum_rank) && !rg_parallel_active)
                            ? load_st
                            : (rg_rank + load_st);
            end
            // Parallel reads forward the stored t_st unchanged; otherwise
            // apply the dfsim drain promotion.
            tt.t_st = drainTileSt(rg_token_promotes_t_st, load_dealloc, rg_rank, load_st, tt.t_st);
        end

        // A preview computes its payload exactly like the read that later
        // retires the frame, but frees nothing: that read owns the dealloc.
        LoadBufEntry entry = LoadBufEntry {
            data: tt, loc: loc, next: nxt,
            dealloc: load_dealloc && !rg_load_saved_pt_preview,
            next_issued: rg_load_saved_next_issued,
            par_read: rg_pr_saved_reading,
            pt_preview: rg_load_saved_pt_preview,
            pt_resolve: rg_load_saved_pt_resolve
        };
        load_buf.enq(pack(entry));
        rg_load_bram_pending[0] <= False;
    endrule

    rule handle_ofc_latency (start_offchip_latency || pw_ofc_chain_next_frame
`ifndef RTL_FREEZE
                             || oc_read_lat_rem > 0
`endif
                             );
        if (start_offchip_latency || pw_ofc_chain_next_frame) begin
`ifdef RTL_FREEZE
            oc_read_lat_rem <= 1;
`else
            oc_read_lat_rem <= fromInteger(valueOf(OFFCHIP_LATENCY));
`endif
        end else if (oc_read_lat_rem > 0) begin
`ifndef RTL_FREEZE
            oc_read_lat_rem <= oc_read_lat_rem - 1;
`endif
        end
    endrule

    // ================================================================
    // Accept token
    // ================================================================
    // Non-parallel repeat uses the restart rule + token gating below. Parallel
    // (section) repeat instead replays through the normal token path (do_ack
    // re-emits the section-start ref), so it must NOT gate accept_token; exclude
    // it here.
    Bool repeat_in_progress = (rg_internal_repeat_max > 0
                               && rg_internal_repeat_ctr > 0
                               && rg_internal_repeat_ctr < rg_internal_repeat_max
                               && !rg_parallel_active);

    rule phase8_internal_repeat_restart (!isValid(rg_next_to_dequeue)
                                         && repeat_in_progress
                                         && !rg_parallel_active
                                         && rg_chained_chunks == 0
                                         && rg_loads_initiated <= rg_internal_repeat_ctr
                                         && !w_reconfiguring);
        Bool is_last = (rg_internal_repeat_ctr + 1 == rg_internal_repeat_max);
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: rg_repeat_base.x, y: rg_repeat_base.y,
            vp: rg_repeat_base.vp, idx: 0,
            dealloc: is_last ? rg_repeat_dealloc : False,
            st: rg_repeat_st
        };
        rg_next_pending_load <= tagged Valid rg_repeat_base;
        rg_loads_initiated <= rg_loads_initiated + 1;
    endrule

    // Parallel section repeats are driven through the normal token path: when a
    // section boundary with repeats remaining is hit, do_ack restores the read
    // cursor to the section start and re-emits the section-start ref (self-loop),
    // which the accept-token rules below consume to replay the section.

    rule phase8_accept_token (!w_reconfiguring && !isValid(rg_next_to_dequeue)
                              && !isValid(rg_token_lookahead_loc)
                              && !repeat_in_progress
                              && !rg_pr_reading
                              && !rg_accum_reducing
                              && !rg_passthrough
                              &&& w_token_in_msg matches tagged Valid .cm
                              &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .*}
                              &&& inner_data matches tagged Tag_Ref {.addr, .dealloc});
        VPReference head_ref = unpack(truncate(addr));
        if (rg_small_ready) rg_small_read_iteration <= 1;
        rg_chained_issue_context <= tagged Invalid;
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_IN: head vp=%0d at (%0d,%0d) st=%0d dealloc=%0d",
                 $time, px, py, head_ref.vp, head_ref.x, head_ref.y, st_val, dealloc));
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);

        if (rg_parallel_active) begin
            UInt#(8) heads_per_mg = rg_parallel_linear_to_blocked
                                        ? rg_par_rows_per_mgroup
                                        : rg_parallel_n;
            UInt#(8) base_wide = rg_pr_read_mgroup_idx * heads_per_mg;
            UInt#(7) base = truncate(base_wide);

            Vector#(MAX_PARALLEL_HEADS, VPStorageLoc) heads;
            if (rg_pr_chunk_col == 0) begin
                heads = replicate(?);
                for (Integer i = 0; i < valueOf(MAX_PARALLEL_HEADS); i = i + 1)
                    if (fromInteger(i) < heads_per_mg)
                        heads[i] = snapshotRowHead(base + fromInteger(i));
                rg_parallel_heads <= heads;
            end else begin
                heads = rg_parallel_heads;
            end

            VPStorageLoc first_head = heads[0];
            rg_next_pending_load <= tagged Valid first_head;
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: first_head.x, y: first_head.y, vp: first_head.vp, idx: 0,
                dealloc: False, st: 0
            };
            rg_pr_reading <= True;
            rg_pr_row_in_mgroup <= 0;
            rg_pr_tile_in_chunk <= 0;
            rg_pr_need_row_switch <= False;
            rg_pr_saved_heads <= heads;
            // Snapshot the start of a fresh repeat section so it can be replayed.
            if (rg_par_new_section) begin
                rg_sect_start_heads <= heads;
                rg_sect_start_chunk_col <= rg_pr_chunk_col;
                rg_sect_start_mgroup <= rg_pr_read_mgroup_idx;
                rg_par_new_section <= False;
            end
            // (Matrix outer stop level and stream end token are latched at store
            // time into rg_par_matrix_head_st / rg_par_matrix_et; the read side
            // no longer captures them, so synthetic re-drives cannot zero them.)
            `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: starting m-group %0d, chunk_col %0d",
                     $time, px, py, rg_pr_read_mgroup_idx, rg_pr_chunk_col));
        end else begin
            rg_next_pending_load <= tagged Valid head_loc;
            Bool effective_dealloc = dealloc;
            if (rg_internal_repeat_max > 1) begin
                rg_repeat_base <= head_loc;
                rg_repeat_st <= st_val;
                rg_repeat_dealloc <= dealloc;
                rg_loads_initiated <= 1;
                effective_dealloc = False;
            end
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: head_ref.x, y: head_ref.y, vp: head_ref.vp, idx: 0,
                dealloc: effective_dealloc, st: st_val
            };
        end
        w_token_in_accept <= True;
        cnt_tokens_in <= cnt_tokens_in + 1;
    endrule

    rule commit_lookahead (!w_reconfiguring);
        if (pw_lookahead_consumed)
            rg_token_lookahead_loc <= tagged Invalid;
        else if (w_accepted_lookahead matches tagged Valid .req) begin
            rg_token_lookahead_loc <= tagged Valid makeVPLoc(req.x, req.y, req.vp, req.idx);
            rg_token_lookahead_st <= req.st;
            rg_token_lookahead_dealloc <= req.dealloc;
        end
    endrule

    (* preempts = "phase8_accept_token, phase8_accept_token_lookahead" *)
    rule phase8_accept_token_lookahead (
            (isValid(rg_next_to_dequeue) || repeat_in_progress || rg_chained_chunks > 0)
            && !isValid(rg_token_lookahead_loc)
            && !rg_accum_reducing
            && !rg_passthrough
            &&& w_token_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .*}
            &&& inner_data matches tagged Tag_Ref {.addr, .dealloc}
            &&& !w_reconfiguring
            &&& configured == CONFIGURED);
        VPReference head_ref = unpack(truncate(addr));
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);
        w_accepted_lookahead <= tagged Valid PMUReadReq {
            x: head_loc.x, y: head_loc.y, vp: head_loc.vp, idx: 0,
            st: st_val, dealloc: dealloc };
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_LOOKAHEAD: vp=%0d at (%0d,%0d) st=%0d",
                 $time, px, py, head_ref.vp, head_ref.x, head_ref.y, st_val));
        w_token_in_accept <= True;
        cnt_tokens_in <= cnt_tokens_in + 1;
    endrule

    // ================================================================
    // End-token beats
    // ================================================================
    // The end token arrives as its own Tag_EndToken message trailing the last data
    // element. These rules are what keeps the channel from wedging: every other
    // input rule matches Tag_Data + (Tag_Tile|Tag_Ref), and w_data_in_accept /
    // w_token_in_accept are only ever asserted inside those, so an unmatched body
    // would sit in the DWire forever -- and also pin isBusyStoring() at True.

    // Does the trailing end token still have to flush an accumulator?  Partials
    // sat below the drain threshold, so no rank trigger ever fired for them
    // A parallel accumulator also needs this when End closes a completed
    // fill or update contribution without an in-band reduction terminator.
    Bool et_needs_force_drain = isValid(rg_accum_rank) && rg_accum_filled
                                && !rg_accum_singleton_ready && rg_accum_dirty;

    // Does the trailing end token still have to close a release-on-end-token
    // chunk?  Not if a max-rank stop token already closed it in band.
    Bool et_needs_release_close = rg_release_on_et && !rg_release_closed
                                  && isValid(rg_head);

    (* preempts = "phase7_accept_data_end_token, phase7_store" *)
    (* preempts = "accum_owner_start, phase7_accept_data_end_token" *)
    rule phase7_accept_data_end_token (
            rg_accum_owner_state == ACCUM_OWNER_IDLE && !rg_accum_waiting && !rg_accum_singleton_ready && !rg_shuffle &&&
            w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken
            &&& !w_reconfiguring &&& !w_restoring
            // Only take the beat once we can also do whatever it triggers, so the
            // flush/close cannot be silently dropped.
            &&& (!et_needs_force_drain
                 || (!rg_evicting && !rg_emit_cooldown && !rg_accum_bram_pending[1]
                     && (!vpLocIsLocal(rg_accum_tail, px, py) || w_accum_tail_map.kind == LOC_ONCHIP || !oc_read_active)
                     && !w_accum_wb && !isValid(rg_pending_token_out[0])))
            &&& (!et_needs_release_close || !isValid(rg_pending_token_out[0])));

        if (rg_small_requested && rg_small_store_idx != 0)

`ifdef RTL_FREEZE
                        pw_internal_errors[24].send();
`else
                        $fatal(1, "small-chunk size_hint mismatch: End in partial chunk");
`endif

        w_data_in_accept    <= True;
        rg_data_stream_closed <= True;
        // The read side needs the FINAL stored tile's location: `dealloc` marks the
        // last read of every chunk, and the per-tile et bit used to narrow that to
        // the last chunk of the stream.
        rg_et_last_loc      <= rg_last_stored_loc;
        // Normal retirement arms End below. If retirement preceded this close,
        // there will be no further do_ack event to do so.
        // Empty streams have no stored tile whose retirement could arm End.
        // This applies to the general path as well as reserved small pools.
        // Observe do_ack retirement through the later CReg port: close and
        // retirement may coincide, and neither may miss the other event.
        if (!isValid(rg_last_stored_loc)
            || rg_last_store_retired[1])
            rg_data_et_pending[0] <= True;
        // Unit-level latch already (never per-tile data), just re-sourced.
        rg_par_matrix_et    <= 1;
        // The ref/token stream gets its own trailing end token once the token slot
        // drains. A passthrough bufferize produces no ref stream at all.
        if (!rg_passthrough)
            rg_token_et_pending[0] <= True;
        // Passthrough: a NEXT_NONE link now marks the real end of the stream rather
        // than a still-growing tail (was set by the end-token tile's store).
        if (rg_passthrough) begin
            rg_pt_end_stored <= True;
            // Stores and close share the ordered data channel. A logical stop
            // does not close a passthrough chain; its trailing End does. This
            // also wakes a remote read already parked on the pending tail.
            if (rg_last_stored_loc matches tagged Valid .tail
                &&& !vpLocIsLocal(tail, px, py)) begin
                PMUNocMsg close = msgStore(px, py, tail, unpack(0), tagged Invalid,
                                           tail.x, tail.y, True, effectiveEvictRank());
                close.operation = NocClose;
                noc_out_fifo.enq(pack(close));
            end
        end

        `PMU_L1(("[%0t] PMU[%0d,%0d] DATA_IN END_TOKEN: release_close=%0d force_drain=%0d",
                 $time, px, py, et_needs_release_close, et_needs_force_drain));

        if (et_needs_release_close) begin
            // Mirror the non-parallel non-accum emit_now branch of phase7_store.
            // Release-on-end-token is plain-bufferize only (Configs.bsv), so that
            // is the only shape this ever has to close.
            rg_pending_token_out[0] <= tagged Valid TokenOut {
                head: fromMaybe(?, rg_head),
                st:   rg_last_store_st,
                t_st: rg_last_store_t_st,
                et:   0 };
            cnt_tokens_out   <= cnt_tokens_out + 1;
            rg_release_closed <= True;
            rg_head          <= tagged Invalid;
            rg_last_written  <= tagged Invalid;
            rg_emit_cooldown <= True;
            // End has no payload. At a page boundary next_free may already
            // hold an untouched spare, or an allocation may fill an empty
            // slot this cycle. Neither belongs to the chunk being closed.
            // Only retire a cursor into the partially filled final page.
            if (rg_next_free matches tagged Valid .cursor &&& cursor.idx != 0) begin
                if (rg_prefetch_free matches tagged Valid .pf) begin
                    rg_next_free      <= tagged Valid pf;
                    rg_current_vp_ref <= rg_prefetch_vp_ref;
                    rg_prefetch_free  <= tagged Invalid;
                    rg_prefetch_vp_ref <= tagged Invalid;
                end else begin
                    rg_next_free <= tagged Invalid;
                    rg_current_vp_ref <= tagged Invalid;
                end
            end
            cnt_lines_written <= cnt_lines_written + 1;
            `PMU_L1(("[%0t] PMU[%0d,%0d] RELEASE_ON_ET: closing chunk from end token, st=%0d",
                     $time, px, py, rg_last_store_st));
        end

        if (!rg_passthrough && et_needs_force_drain &&& rg_accum_rank matches tagged Valid .ar) begin
            // Same request as phase7_accum_drain_req, but with no incoming tile:
            // the tile that used to carry the end token is now an ordinary beat and
            // has already been RMW'd in, so the drain adds zero and just flushes.
            if (!vpLocIsLocal(rg_accum_tail, px, py) || w_accum_tail_map.kind == LOC_OFFCHIP) begin
                issueAccumSlow(rg_accum_tail, 0, rg_parallel_active ? ar : npDrain(ar) + 1,
                             rg_last_store_t_st, 1, True, False, True);
            end else begin
                PMUFrameId frame_idx = rg_accum_tail.idx;
                PMUSetId phys_set = w_accum_tail_map.set;
                Bit#(ON_ADDR_W) addr = onAddr(phys_set, frame_idx);
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False, address: addr, datain: ?
                });
                rg_accum_bram_addr[1]     <= addr;
                rg_accum_forwarded[1]     <= tagged Invalid;
                rg_accum_incoming_tile[1] <= 0;
                // Virtual trigger buffer.rs uses for a forced drain: the real trigger
                // sat below the threshold, so np_emit_st = saved_st - 1 lands on
                // npDrain(ar) = ar, exactly what a genuine trigger at ar+1 emits.
                StopToken np_thresh = npDrain(ar);
                rg_accum_saved_st        <= rg_parallel_active ? ar : np_thresh + 1;
                rg_accum_saved_t_st      <= rg_last_store_t_st;
                rg_accum_saved_et        <= 1;
                rg_accum_bram_pending[1] <= True;
                rg_accum_is_drain[1]     <= True;
                rg_accum_dirty           <= False;
                rg_accum_filled          <= False;
                `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM FORCE DRAIN on end token pos=%0d",
                         $time, px, py, rg_accum_cursor.idx));
            end
        end
    endrule

    rule shuffle_end (rg_shuffle && rg_token_stream_closed && !rg_shuffle_draining && !rg_shuffle_mask_present
            && !isValid(rg_next_to_dequeue) && !w_reconfiguring
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken);
        if (rg_shuffle_group_open)

`ifdef RTL_FREEZE
                        pw_internal_errors[25].send();
`else
                        $fatal(1, "shuffle input ended before a group boundary");
`endif

        w_data_in_accept <= True;
        rg_data_stream_closed <= True;
        rg_data_et_pending[0] <= True;
        rg_token_et_pending[0] <= True;
    endrule

    rule shuffle_truncated_item (rg_shuffle && rg_shuffle_mask_present && !rg_shuffle_draining
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken);

`ifdef RTL_FREEZE
                        pw_internal_errors[26].send();
`else
                        $fatal(1, "shuffle input ended before selected item was complete");
`endif

    endrule

    rule shuffle_missing_index (rg_shuffle && rg_token_stream_closed && !rg_shuffle_mask_present
            && !rg_shuffle_draining &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data .data);

`ifdef RTL_FREEZE
                        pw_internal_errors[27].send();
`else
                        $fatal(1, "shuffle input outlived index stream");
`endif

    endrule

    // Token/ref-side end token: nothing downstream keys off it (the read side is
    // driven by refs), so just consume it and note the close.
    rule phase8_accept_token_end_token (
            w_token_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken
            &&& !w_reconfiguring);
        w_token_in_accept      <= True;
        rg_token_stream_closed <= True;
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_IN END_TOKEN", $time, px, py));
    endrule

    // Passthrough self-trigger: with no external read token, start draining the
    // continuous linked list from rg_head as soon as any tile is stored. rg_head is
    // set once (first store) and, because passthrough suppresses per-chunk emit, is
    // never reset until this stream ends (do_ack), so this fires exactly once per
    // stream. dealloc=True frees sets behind the reader (recycling storage as it
    // drains), keeping the buffer unbounded.
    rule phase8_passthrough_self_read (rg_passthrough
                                       && !isValid(rg_next_to_dequeue)
                                       && !rg_pt_reading
                                       &&& rg_head matches tagged Valid .head_ref
                                       &&& !w_reconfiguring
                                       &&& configured == CONFIGURED);
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);
        rg_next_pending_load <= tagged Valid head_loc;
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: head_ref.x, y: head_ref.y, vp: head_ref.vp, idx: 0,
            dealloc: True, st: 0
        };
        rg_pt_reading <= True;
        `PMU_L1(("[%0t] PMU[%0d,%0d] PASSTHROUGH: self-read start head vp=%0d at (%0d,%0d)",
                 $time, px, py, head_ref.vp, head_ref.x, head_ref.y));
    endrule

    rule phase8_consume_lookahead (!isValid(rg_next_to_dequeue)
                                   && !repeat_in_progress
                                   && !rg_pr_reading
                                   && !rg_accum_reducing
                                   && !rg_passthrough
                                   &&& rg_token_lookahead_loc matches tagged Valid .head_loc
                                   &&& !w_reconfiguring
                                   &&& configured == CONFIGURED);
        rg_chained_issue_context <= tagged Invalid;
        if (rg_small_ready) rg_small_read_iteration <= 1;
        if (rg_parallel_active) begin
            UInt#(8) heads_per_mg = rg_parallel_linear_to_blocked
                                        ? rg_par_rows_per_mgroup
                                        : rg_parallel_n;
            UInt#(8) base_wide = rg_pr_read_mgroup_idx * heads_per_mg;
            UInt#(7) base = truncate(base_wide);

            // chunk_col 0 starts a fresh m-group: (re)load the head table. For
            // chunk_col > 0 the running cursor in rg_parallel_heads already points
            // at this chunk's first frame (it advances as frames are read), so
            // preserve it -- reloading from vr_all_row_heads here would reset the
            // cursor back to idx 0 and re-read chunk_col 0's data. (Mirrors
            // phase8_accept_token; required for chunk_col>0 section replays that
            // flow through the lookahead path.)
            Vector#(MAX_PARALLEL_HEADS, VPStorageLoc) heads;
            if (rg_pr_chunk_col == 0) begin
                heads = replicate(?);
                for (Integer i = 0; i < valueOf(MAX_PARALLEL_HEADS); i = i + 1)
                    if (fromInteger(i) < heads_per_mg)
                        heads[i] = snapshotRowHead(base + fromInteger(i));
                rg_parallel_heads <= heads;
            end else begin
                heads = rg_parallel_heads;
            end
            rg_pr_saved_heads <= heads;
            // Snapshot the start of a fresh repeat section so it can be replayed.
            if (rg_par_new_section) begin
                rg_sect_start_heads <= heads;
                rg_sect_start_chunk_col <= rg_pr_chunk_col;
                rg_sect_start_mgroup <= rg_pr_read_mgroup_idx;
                rg_par_new_section <= False;
            end
            // (rg_par_matrix_head_st / rg_par_matrix_et are latched at store time.)

            VPStorageLoc first_head = heads[0];
            rg_next_pending_load <= tagged Valid first_head;
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: first_head.x, y: first_head.y, vp: first_head.vp, idx: 0,
                dealloc: False, st: 0
            };
            rg_pr_reading <= True;
            rg_pr_row_in_mgroup <= 0;
            rg_pr_tile_in_chunk <= 0;
            rg_pr_need_row_switch <= False;
            `PMU_L1(("[%0t] PMU[%0d,%0d] CONSUME_LOOKAHEAD_PAR: m-group %0d, chunk_col %0d",
                     $time, px, py, rg_pr_read_mgroup_idx, rg_pr_chunk_col));
        end else begin
            Bool effective_dealloc = rg_token_lookahead_dealloc;
            StopToken st_val = rg_token_lookahead_st;
            if (rg_internal_repeat_max > 1) begin
                rg_repeat_base <= head_loc;
                rg_repeat_st <= st_val;
                rg_repeat_dealloc <= rg_token_lookahead_dealloc;
                rg_loads_initiated <= 1;
                effective_dealloc = False;
            end
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: head_loc.x, y: head_loc.y, vp: head_loc.vp, idx: 0,
                dealloc: effective_dealloc, st: st_val
            };
            rg_next_pending_load <= tagged Valid head_loc;
            `PMU_L1(("[%0t] PMU[%0d,%0d] CONSUME_LOOKAHEAD: vp=%0d at (%0d,%0d) st=%0d",
                     $time, px, py, head_loc.vp, head_loc.x, head_loc.y, st_val));
        end
        pw_lookahead_consumed.send();
    endrule

    // ================================================================
    // Off-chip read pipeline — BRAM issue (1 cycle before phase9 consumes)
    // ================================================================
    // A parked neighbor burst retains its cursor but owns no memory port.
    // Rearm latency on resume: the counter otherwise reaches zero while held.
    (* preempts = "accum_owner_start, resume_offchip_neighbor" *)
    (* preempts = "resume_offchip_neighbor, (phase8_issue_load_req, phase8_issue_load_req_small)" *)
    rule resume_offchip_neighbor (!oc_read_active && isValid(rg_oc_nbr_loc)
            && (!rg_oc_nbr_retry_credit || oc_rd_grant_w)
            && neighbor_replies.notFull
            && rg_accum_owner_state == ACCUM_OWNER_IDLE && !owner_lookup_reserved
            && !rg_evicting && !rg_evict_bram_pending);
        oc_read_active <= True;
        rg_oc_nbr_retry_credit <= False;
        pw_ofc_chain_next_frame.send();
    endrule

    rule park_offchip_neighbor (oc_read_active && oc_read_lat_rem == 1
            && isValid(rg_oc_nbr_loc) && !neighbor_replies.notFull);
        oc_read_active <= False;
    endrule

    rule phase9_offchip_bram_issue (oc_read_active &&& oc_read_lat_rem == 1
`ifdef RTL_FREEZE
            &&& !external_writes_pending
`endif
            &&& (!isValid(rg_oc_nbr_loc) || neighbor_replies.notFull));
`ifdef RTL_FREEZE
        oc_read_lat_rem <= 0;
`endif
        Bit#(OC_ADDR_W) addr;
        Bit#(TLog#(OFFCHIP_SETS)) set_addr;
        if (rg_oc_nbr_loc matches tagged Valid .nbr_loc) begin
            VPMapping nbr_map = resolveB(nbr_loc.vp);
            rg_oc_nbr_cached_map <= nbr_map;
            addr = ocAddr(nbr_map.set, nbr_loc.idx);
            set_addr = truncate(pack(nbr_map.set));
        end else begin
            VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
            addr = ocAddr(w_pending_load_vp_map.set, loc.idx);
            set_addr = truncate(pack(w_pending_load_vp_map.set));
        end
        oc_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });
        oc_nk_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });
        oc_np_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: set_addr, datain: ?
        });
    endrule

    // ================================================================
    // Off-chip read pipeline — consume BRAM response
    // ================================================================
    (* preempts = "(phase9_offchip_local, phase9_offchip_neighbor), (phase8_issue_load_req, phase8_issue_load_req_small)" *)
    rule phase9_offchip_local (!rg_load_bram_pending[0] &&& oc_read_active &&& oc_read_lat_rem == 0
                               &&& rg_next_pending_load matches tagged Valid .loc
                               &&& !isValid(rg_oc_nbr_loc));
        VPMapping loc_map = w_pending_load_vp_map;
        PMUTaggedTile tt <- oc_bram.portB.response.get();
        NextKind nk_val  <- oc_nk_bram.portB.response.get();
        VPReference np_ref <- oc_np_bram.portB.response.get();
`ifdef RTL_FREEZE
        // An End-bounded local read owns a committed captured tail, even if
        // its producer never published an in-band successor/terminal link.
        if (rg_release_on_et && rg_data_stream_closed
            &&& rg_et_last_loc matches tagged Valid .tail &&& loc == tail)
            nk_val = NEXT_NONE;
        Bool pt_resolve = rg_passthrough && rg_pt_tail_sent;
        if (nk_val == NEXT_PENDING) begin
            // Preserve passthrough's one-time open-tail preview, without
            // retiring its page. The resolved read is later consumed internally.
            if (rg_passthrough && !rg_pt_tail_sent && !rg_pt_end_stored) begin
                enqLoadBuf(LoadBufEntry {data:tt,loc:loc,next:tagged Invalid,
                    dealloc:False,next_issued:False,par_read:False,
                    pt_preview:True,pt_resolve:False});
                rg_pt_tail_sent <= True;
            end
            // Consume all three replies and retry the same frame. Advancing
            // here would turn an unpublished link into a false end-of-stream.
            pw_ofc_chain_next_frame.send();
        end else begin
            if (rg_passthrough) rg_pt_tail_sent <= False;
`endif
        Maybe#(VPStorageLoc) nxt = tagged Invalid;
        Bool done_with_set = True;

        if (nk_val == NEXT_FRAME) begin
            nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
            done_with_set = False;
        end else if (nk_val == NEXT_SET) begin
            nxt = tagged Valid vpRefToLoc(np_ref, 0);
        end

        cnt_tiles_loaded <= cnt_tiles_loaded + 1;
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;

        `PMU_L1(("[%0t] PMU[%0d,%0d] OC LOAD RSP: vp=%0d idx=%0d st=%0d nk=%0d np.vp=%0d done=%0d",
                 $time, px, py, loc.vp, loc.idx, tt.st, nk_val, np_ref.vp, pack(done_with_set)));

        if (rg_pr_reading) begin
            Bool last_repeat = (rg_internal_repeat_max == 0)
                || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
            Bool row_done = (rg_pr_tile_in_chunk + 1 == rg_par_cols_per_chunk);
            tt = stampParallelTile(tt, rg_pr_tile_in_chunk,
                rg_pr_row_in_mgroup, rg_pr_chunk_col, rg_pr_read_mgroup_idx);
            let advance <- advanceParallelRead(loc, nxt, False, False);
            load_buf.enq(pack(LoadBufEntry {
                data: tt, loc: loc, next: tpl_1(advance),
                dealloc: last_repeat && done_with_set,
                next_issued: False, par_read: True,
                pt_preview: False, pt_resolve: False
            }));
            if (last_repeat) pw_capacity_parallel_arrival.send();
            // A row boundary may occur inside an off-chip page. Stop the
            // sequential stream there; the saved head resumes it next block.
            if (row_done || done_with_set) begin
                oc_read_active <= False;
                cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end else if (!load_queue.hasReadSpace)
                oc_read_active <= False;
            else
                pw_ofc_chain_next_frame.send();
        end else begin
            Bool load_dealloc;
            StopToken load_st;
            if (rg_internal_repeat_max > 0) begin
                Bool is_last_repeat_load = (rg_loads_initiated == rg_internal_repeat_max);
                load_dealloc = is_last_repeat_load ? rg_repeat_dealloc : False;
                load_st = is_last_repeat_load ? rg_repeat_st : 0;
            end else begin
                load_dealloc = issueContext().dealloc;
                load_st = issueContext().st;
            end

            // Release-on-end-token and passthrough retain natural stop levels.
            if (nk_val == NEXT_NONE && !rg_release_on_et && !rg_passthrough)
                tt.st = (isValid(rg_accum_rank) && !rg_parallel_active) ? load_st : rg_rank + load_st;
            tt.t_st = drainTileSt(rg_token_promotes_t_st, load_dealloc, rg_rank, load_st, tt.t_st);
            LoadBufEntry entry = LoadBufEntry {
                data: tt, loc: loc, next: nxt,
                dealloc: load_dealloc,
                next_issued: False,
                par_read: False,
                pt_preview: False,
`ifdef RTL_FREEZE
                pt_resolve: pt_resolve
`else
                pt_resolve: False
`endif
            };
            enqLoadBuf(entry);
            if (done_with_set) begin
                oc_read_active <= False;
                if (!isValid(nxt) && rg_internal_repeat_max > 0
                    && rg_loads_initiated < rg_internal_repeat_max) begin
                    rg_next_pending_load <= tagged Valid rg_repeat_base;
                    rg_loads_initiated <= rg_loads_initiated + 1;
                end else begin
                    rg_next_pending_load <= tagged Invalid;
                end
                cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end else begin
                rg_next_pending_load <= nxt;
                // Do not retain the off-chip port behind a blocked consumer.
                // Reserve room for the next response, or park the cursor and
                // let phase8 reissue when space returns. Accumulation can then
                // update another page even while previous results are held.
                if (!load_queue.hasReadSpace)
                    oc_read_active <= False;
                else
                    pw_ofc_chain_next_frame.send();
            end
        end
`ifdef RTL_FREEZE
        end
`endif
    endrule

    rule phase9_offchip_neighbor (oc_read_active &&& oc_read_lat_rem == 0
                                  &&& rg_oc_nbr_loc matches tagged Valid .loc);
        VPMapping loc_map = rg_oc_nbr_cached_map;
        PMUTaggedTile tt <- oc_bram.portB.response.get();
        NextKind nk_val  <- oc_nk_bram.portB.response.get();
        VPReference np_ref <- oc_np_bram.portB.response.get();
        // Every response consumed here is a physical read, even when its
        // unresolved metadata prevents publishing a logical payload.
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
        Bool terminal_committed = False;
        if (nk_val == NEXT_PENDING && rg_oc_nbr_discard_successor
            && rg_oc_nbr_frames_left == 1) begin
            let committed = offchip_hosted_last_committed.sub(truncate(pack(loc_map.set)));
            terminal_committed = isValid(committed) && loc.idx <= fromMaybe(0, committed);
        end
        NextKind effective_nk = nk_val == NEXT_PENDING && terminal_committed
            ? NEXT_NONE : nk_val;

        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP READ NEIGHBOR: for (%0d,%0d) vp=%0d set=%0d idx=%0d tile=%h nk=%0d",
                 $time, px, py, rg_oc_nbr_ox, rg_oc_nbr_oy, loc.vp, loc_map.set, loc.idx, tt.t, nk_val));
        if (effective_nk == NEXT_PENDING) begin
            // Keep the cursor, origin, remaining bound, and terminal policy.
            // Release the memory port so an independent link update can land.
            // Retrying is a new physical burst, not a paid backpressure resume.
            oc_read_active <= False;
            rg_oc_nbr_retry_credit <= True;
        end else begin
            Maybe#(VPStorageLoc) nxt = tagged Invalid;
            Bool done_with_set = True;
            if (effective_nk == NEXT_FRAME) begin
                nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
                done_with_set = False;
            end else if (effective_nk == NEXT_SET) begin
                nxt = tagged Valid vpRefToLoc(np_ref, 0);
            end
            rg_oc_nbr_retry_credit <= False;
            neighbor_replies.enq(pack(
                msgLoad(px, py, loc, tt, nxt,
                        rg_oc_nbr_ox, rg_oc_nbr_oy)));
            if (done_with_set || rg_oc_nbr_frames_left == 1) begin
                oc_read_active <= False;
                rg_oc_nbr_loc <= tagged Invalid;
                rg_oc_nbr_discard_successor <= False;
                cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end else begin
                rg_oc_nbr_loc <= nxt;
                if (rg_oc_nbr_frames_left != 0)
                    rg_oc_nbr_frames_left <= rg_oc_nbr_frames_left - 1;
                pw_ofc_chain_next_frame.send();
            end
        end
    endrule

    // ================================================================
    // Drain stale loads (epoch mismatch)
    // ================================================================
    // ================================================================
    // NoC message handler — stores (split from loads to avoid false
    // implicit-condition coupling on load_buf.notFull)
    // ================================================================

    function Bool nocHeadIsClose();
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py && m.operation == NocClose;
    endfunction

    function Bool nocHeadIsLocalStore();
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py && m.operation == NocData && !m.is_load;
    endfunction

    function Bool nocHeadIsLocalLoad();
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py && m.operation == NocData && m.is_load;
    endfunction

    (* preempts = "phase5_noc_receive_store, phase5_noc_receive_load" *)
    (* preempts = "phase7_accum_rmw_rsp, phase5_noc_receive_store" *)
    (* preempts = "phase7_accum_drain_rsp, phase5_noc_receive_store" *)
    (* preempts = "accum_owner_write, phase5_noc_receive_store" *)
    rule phase5_noc_receive_store (rg_accum_owner_state == ACCUM_OWNER_IDLE && nocHeadIsLocalStore());
        PMUNocMsg m = unpack(noc_in_fifo.first);
        noc_in_fifo.deq;
        MsgStoreLoad sl = m.body;
        VPStorageLoc loc = sl.loc;
        VPMapping loc_map = resolveB(loc.vp);
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: onAddr(loc_map.set, loc.idx),
            datain: pack(sl.data)
        });
        cnt_tiles_recv_neighbor <= cnt_tiles_recv_neighbor + 1;
        // Publish fresh link state atomically with every payload. A recycled
        // interior frame may still hold NEXT_NONE from its previous lease;
        // exposing it could terminate a reader and release this page early.
        // Its successor store will publish NEXT_FRAME through link_upd_fifo.
        writeNextKind(onAddr(loc_map.set, loc.idx), sl.eos ? NEXT_NONE : NEXT_PENDING);
        if (loc.idx > 0)
            link_upd_fifo.enq(pack(LinkUpdLocal {
                prev_vp: loc.vp, prev_idx: loc.idx - 1,
                next_ref: vpLocToRef(loc), kind: NEXT_FRAME
            }));
        Bool nbr_set_done = sl.eos || loc.idx == frpsMaxIdx(loc_map.kind);
        hosted_page_progress.upd(truncate(pack(loc_map.set)), HostedPageProgress {
            last_committed: tagged Valid loc.idx, complete: nbr_set_done
        });
        if (nbr_set_done && loc_map.kind == LOC_ONCHIP && fifo_nbr_evict_insert.notFull)
            fifo_nbr_evict_insert.enq(tuple3(loc_map.set, unpack(truncate(pack(sl.store_rank))), loc.vp));
    endrule

    // An ordered close carries no payload and cannot turn a logical boundary
    // into an eviction candidate. Full pages were inserted at their last store;
    // only a partial page transitions to complete here. A full page may already
    // have migrated, so use the usual VP-resolved link patch for either tier.

    rule phase5_noc_receive_close (!rg_evicting && nocHeadIsClose());
        PMUNocMsg m = unpack(noc_in_fifo.first);
        VPStorageLoc loc = m.body.loc;
        VPMapping loc_map = resolveB(loc.vp);
        link_upd_fifo.enq(pack(LinkUpdLocal {
            prev_vp: loc.vp, prev_idx: loc.idx, next_ref: unpack(0), kind: NEXT_NONE
        }));
        if (loc_map.kind == LOC_ONCHIP) begin
            HostedPageProgress progress = hosted_page_progress.sub(truncate(pack(loc_map.set)));
            if (!isValid(progress.last_committed)
                || fromMaybe(0, progress.last_committed) != loc.idx)
`ifdef RTL_FREEZE
                pw_internal_errors[16].send();
`else
                $fatal(1, "remote close before final payload");
`endif
            if (!progress.complete) begin
                hosted_page_progress.upd(truncate(pack(loc_map.set)), HostedPageProgress {
                    last_committed: progress.last_committed, complete: True
                });
                fifo_nbr_evict_insert.enq(tuple3(loc_map.set,
                    unpack(truncate(pack(m.body.store_rank))), loc.vp));
            end
        end
        noc_in_fifo.deq;
    endrule

    // ================================================================
    // NoC message handler — load responses
    // ================================================================
    // Do not let an unrelated arrival consume a local BRAM read's reserved slot.
    rule stage_noc_load (nocHeadIsLocalLoad());
        noc_load_responses.enq(noc_in_fifo.first);
        noc_in_fifo.deq;
    endrule

    rule phase5_noc_receive_load (noc_load_responses.notEmpty &&& load_buf.notFull
                                 &&& !rg_load_bram_pending[0]
                                 &&& !(oc_read_active && !isValid(rg_oc_nbr_loc)));
        PMUNocMsg m = unpack(noc_load_responses.first);
        noc_load_responses.deq;
        MsgStoreLoad sl = m.body;
        // A bounded burst preserves the stored successor for parallel reads.
        // Release-on-End instead terminates at the captured final tile, even
        // when the remote page still has stale links beyond that tile.
        if (!rg_pr_reading && rg_release_on_et && rg_data_stream_closed
            &&& rg_et_last_loc matches tagged Valid .tail
            &&& sl.loc == tail)
            sl.next = tagged Invalid;
        cnt_tiles_loaded <= cnt_tiles_loaded + 1;
        PMUTaggedTile rsp_data = sl.data;
        Bool frame_done = !isValid(sl.next);
        if (sl.next matches tagged Valid .nloc)
            frame_done = frame_done || nloc.vp != sl.loc.vp;

        if (rg_pr_reading) begin
            Bool last_repeat = (rg_internal_repeat_max == 0)
                || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
            rsp_data = stampParallelTile(rsp_data, rg_pr_tile_in_chunk,
                rg_pr_row_in_mgroup, rg_pr_chunk_col, rg_pr_read_mgroup_idx);
            let advance <- advanceParallelRead(sl.loc, sl.next, True, False);
            // The responder streams the remainder of this page/bounded burst.
            // Only a row switch queues a new head here; page crossings use ack.
            load_buf.enq(pack(LoadBufEntry {
                data: rsp_data, loc: sl.loc, next: tpl_1(advance),
                dealloc: last_repeat && frame_done,
                next_issued: False, par_read: True,
                pt_preview: False, pt_resolve: False
            }));
            if (last_repeat) pw_capacity_parallel_arrival.send();
            if (frame_done) begin
                cnt_neighbor_lines_read <= cnt_neighbor_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end
        end else begin
            Bool nbr_load_dealloc;
            StopToken nbr_load_st;
            if (rg_internal_repeat_max > 0) begin
                Bool is_last = (rg_loads_initiated == rg_internal_repeat_max);
                nbr_load_dealloc = is_last ? rg_repeat_dealloc : False;
                nbr_load_st = is_last ? rg_repeat_st : 0;
            end else begin
                nbr_load_dealloc = issueContext().dealloc;
                nbr_load_st = issueContext().st;
            end

            // Release-on-end-token and passthrough retain natural stop levels.
            if (!isValid(sl.next) && !rg_release_on_et && !rg_passthrough)
                rsp_data.st = (isValid(rg_accum_rank) && !rg_parallel_active)
                    ? nbr_load_st : rg_rank + nbr_load_st;
            rsp_data.t_st = drainTileSt(rg_token_promotes_t_st, nbr_load_dealloc, rg_rank, nbr_load_st, rsp_data.t_st);
            if (frame_done) begin
                cnt_neighbor_lines_read <= cnt_neighbor_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end
            LoadBufEntry entry = LoadBufEntry {
                data: rsp_data, loc: sl.loc, next: sl.next,
                dealloc: nbr_load_dealloc,
                next_issued: False,
                par_read: False,
                pt_preview: False, pt_resolve: False
            };
            enqLoadBuf(entry);
        end
    endrule

    // ================================================================
    // Transit routing (dealloc, upd, and req_data transit only)
    // ================================================================
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule phase4_transit_dealloc (fifo_in_dealloc[d].notEmpty);
            PMUDeallocMsg m = unpack(fifo_in_dealloc[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_dealloc[d].deq;
                fifo_staged_dealloc.enq(m.body.loc.vp);
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd &&& fifo_out_dealloc[pack(dd)].notFull) begin
                    fifo_in_dealloc[d].deq;
                    fifo_out_dealloc[pack(dd)].enq(pack(m));
                end
            end
        endrule

        PMUUpdMsg transit_upd = unpack(fifo_in_upd[d].first);
        rule phase4_transit_upd (transit_upd.hdr.target_x != px || transit_upd.hdr.target_y != py);
            PMUUpdMsg m = transit_upd;
            let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
            if (next_dir matches tagged Valid .dd) begin
                fifo_in_upd[d].deq;
                fifo_out_upd[pack(dd)].enq(pack(m));
            end
        endrule

        rule phase4_transit_req_data (fifo_in_req_data[d].notEmpty
            &&& reqDataNotLocal(fifo_in_req_data[d].first, px, py));
            PMUReqDataMsg m = unpack(fifo_in_req_data[d].first);
            let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
            if (next_dir matches tagged Valid .dd) begin
                fifo_in_req_data[d].deq;
                fifo_out_req_data[pack(dd)].enq(pack(m));
            end
        endrule
    end

    // Arbitrate before resolving the VP so the four input directions share
    // one mapping-table read port, just as they share the link-update FIFO.
    Maybe#(Bit#(2)) local_upd_dir = tagged Invalid;
    PMUUpdMsg local_upd_msg = ?;
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (!isValid(local_upd_dir) && fifo_in_upd[d].notEmpty) begin
            PMUUpdMsg m = unpack(fifo_in_upd[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                local_upd_dir = tagged Valid fromInteger(d);
                local_upd_msg = m;
            end
        end
    end
    VPMapping local_upd_map = fromMaybe(unpack(0), v2p_read_C(local_upd_msg.body.prev.vp));
    // Eviction only selects completed pages, so an off-chip predecessor has
    // already received its terminal store. Keep readiness in the rule guard:
    // an empty/waiting update must not compete with stores for link_upd_fifo.
    rule phase4_receive_upd (isValid(local_upd_dir)
            && (local_upd_map.kind == LOC_OFFCHIP
                || hosted_page_progress.sub(truncate(pack(local_upd_map.set))).complete));
        fifo_in_upd[fromMaybe(0, local_upd_dir)].deq;
        link_upd_fifo.enq(pack(LinkUpdLocal {
            prev_vp: local_upd_msg.body.prev.vp, prev_idx: local_upd_msg.body.prev.idx,
            next_ref: local_upd_msg.body.next_ref, kind: NEXT_SET }));
    endrule

    rule process_staged_dealloc (!fifo_nbr_evict_insert.notEmpty
            && (!rg_evicting || fifo_staged_dealloc.first != rg_evict_vp));
        let vp = fifo_staged_dealloc.first;
        fifo_staged_dealloc.deq;
        // A delayed/duplicate release can arrive after its VP was retired.
        // resolveA defaults an absent mapping to on-chip set zero; using that
        // default here would free an unrelated live lease and corrupt its data.
        // Match the local retirement path: only mapped VPs own storage to free.
        if (v2p_read_A(vp) matches tagged Valid .dref_map) begin
            if (dref_map.kind == LOC_OFFCHIP) begin
                oc_freelist.free_safe(dref_map.set);
            end else begin
                if (ec_member.sub(ec_idx(dref_map.set)) == tagged Valid vp)
                    fifo_evict_remove.enq(dref_map.set);
                else
                    freelist.free_safe(dref_map.set);
                writeNextKind(onAddr(dref_map.set, 0), NEXT_PENDING);
            end
            fifo_pending_vp_free.enq(vp);
        end
    endrule

    // ================================================================
    // Handle neighbor load requests (BRAM: split into req + rsp using portB)
    // ================================================================
    // A neighbor read request that is never served is invisible: the requester
    // clears rg_next_pending_load when it sends and has no retry or timeout, and
    // the responder neither serves nor dequeues a request it cannot handle. Watch
    // the responder queue directly rather than the rule, so a request that parks
    // because the rule is permanently blocked is reported too (GH #2).
    // NB: this rule must not read any signal that phase4_handle_req_data
    // WRITES. Reading the request FIFOs already orders it before that rule's
    // deq; adding a reverse dependency (e.g. a PulseWire the rule sends) closes
    // a scheduling cycle and BSC drops phase4_handle_req_data entirely (G0021
    // "can never fire"), which silently disables every neighbor read.
    Reg#(UInt#(32)) rg_req_blocked_ctr <- mkReg(0);

    // Requester-side counterpart: a remote read is fire-and-forget
    // (phase8_issue_load_req clears rg_next_pending_load on send, with no retry
    // or timeout), so a response that never arrives leaves the read path parked
    // with rg_next_to_dequeue still Valid and nothing in flight -- a state every
    // existing probe reports as healthy. This is exactly how the scratch PMU
    // looked when tiny_linear_two wedged at cycle 3,648,664 (GH #2).
    Reg#(UInt#(32)) rg_read_stuck_ctr <- mkReg(0);
    rule count_read_stuck (configured == CONFIGURED);
        Bool waiting = isValid(rg_next_to_dequeue)
                    && !load_buf.notEmpty
                    && !rg_load_bram_pending[1]
                    && !rg_nbr_bram_pending[0]
                    && !isValid(rg_next_pending_load);
        if (waiting) begin
            rg_read_stuck_ctr <= rg_read_stuck_ctr + 1;
            if (`DEBUG_PMU_WATCH != 0 && rg_read_stuck_ctr == 3000) begin
                PMUReadReq q = fromMaybe(?, rg_next_to_dequeue);
                $display("[%0t] PMU[%0d,%0d] BUG READ_STUCK: awaiting response >3k cycles for vp=%0d idx=%0d owner=(%0d,%0d) dealloc=%0d st=%0d",
                         $time, px, py, q.vp, q.idx, q.x, q.y,
                         pack(q.dealloc), q.st);
            end
        end else
            rg_read_stuck_ctr <= 0;
    endrule
    rule count_req_data_blocked;
        Bool any_req = fifo_in_req_data[0].notEmpty || fifo_in_req_data[1].notEmpty
                    || fifo_in_req_data[2].notEmpty || fifo_in_req_data[3].notEmpty;
        PMUReqDataMsg head_msg = ?;
        Bool have_head = False;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (!have_head && fifo_in_req_data[i].notEmpty) begin
                head_msg = unpack(fifo_in_req_data[i].first);
                have_head = True;
            end
        if (any_req) begin
            rg_req_blocked_ctr <= rg_req_blocked_ctr + 1;
            if (`DEBUG_PMU_WATCH != 0 && rg_req_blocked_ctr == 3000)
                $display("[%0t] PMU[%0d,%0d] BUG REQ_DATA_PARKED: head targets (%0d,%0d) vp=%0d idx=%0d; oc_nbr=%0d evicting=%0d nbr_bram=%0d load_bram=%0d nbr_load=%0d dir=%0d",
                         $time, px, py,
                         head_msg.hdr.target_x, head_msg.hdr.target_y,
                         head_msg.body.loc.vp, head_msg.body.loc.idx,
                         pack(isValid(rg_oc_nbr_loc)), pack(rg_evicting),
                         pack(rg_nbr_bram_pending[0]), pack(rg_load_bram_pending[1]),
                         pack(isValid(rg_next_neighbor_load)), rg_neighbor_load_dir);
        end else
            rg_req_blocked_ctr <= 0;
    endrule

    Maybe#(Bit#(2)) neighbor_req_dir = tagged Invalid;
    PMUReqDataMsg neighbor_req_msg = ?;
    for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
        if (!isValid(neighbor_req_dir) && fifo_in_req_data[i].notEmpty) begin
            PMUReqDataMsg candidate = unpack(fifo_in_req_data[i].first);
            if (candidate.hdr.target_x == px && candidate.hdr.target_y == py
                && (!isValid(rg_next_neighbor_load) || rg_neighbor_load_dir == fromInteger(i))) begin
                neighbor_req_dir = tagged Valid fromInteger(i);
                neighbor_req_msg = candidate;
            end
        end
    end

    VPStorageLoc neighbor_req_loc = fromMaybe(neighbor_req_msg.body.loc, rg_next_neighbor_load);
    VPMapping neighbor_req_map = resolveB(neighbor_req_loc.vp);
    NextKind neighbor_req_nk = readNextKind(onAddr(neighbor_req_map.set, neighbor_req_loc.idx));
    UInt#(8) neighbor_frames_left = isValid(rg_next_neighbor_load)
        ? rg_nbr_frames_left : neighbor_req_msg.body.frame_limit;
    // The final bounded release-on-End read needs payload, not a successor.
    // This includes partial pages and singletons. A pending link alone cannot
    // prove that the payload has arrived, so consult the current lease's frontier.
    HostedPageProgress neighbor_progress = hosted_page_progress.sub(truncate(pack(neighbor_req_map.set)));
    Bool neighbor_terminal_committed = neighbor_req_msg.body.discard_successor
        && neighbor_frames_left == 1
        && isValid(neighbor_progress.last_committed)
        && neighbor_req_loc.idx <= fromMaybe(0, neighbor_progress.last_committed);
    NextKind neighbor_effective_nk = neighbor_req_nk == NEXT_PENDING
        && neighbor_terminal_committed ? NEXT_NONE : neighbor_req_nk;
    Bool neighbor_req_ready = isValid(neighbor_req_dir)
        && (neighbor_req_map.kind == LOC_ONCHIP
            ? neighbor_effective_nk != NEXT_PENDING : (!oc_read_active && oc_rd_grant_w));
    // Charge the storage owner for each admitted off-chip read burst, just
    // like a local read. A parked burst retains its paid admission when it
    // resumes; incoming requests must not start reads on the issuer's credit.
    Bool neighbor_read_credit_wanted = !oc_read_active && !rg_evicting
        && rg_accum_owner_state == ACCUM_OWNER_IDLE && !owner_lookup_reserved
        && !rg_nbr_bram_pending[0] && !rg_load_bram_pending[1] && neighbor_replies.notFull
        && ((isValid(neighbor_req_dir) && neighbor_req_map.kind == LOC_OFFCHIP
                && !isValid(rg_oc_nbr_loc))
            || (isValid(rg_oc_nbr_loc) && rg_oc_nbr_retry_credit));

    (* preempts = "accum_owner_start, phase4_handle_req_data" *)
    (* preempts = "phase4_handle_req_data, phase7_accum_rmw_req" *)
    (* preempts = "phase4_handle_req_data, phase7_accum_drain_req" *)
    (* preempts = "(phase8_issue_load_req, phase8_issue_load_req_small), phase4_handle_req_data" *)
    rule phase4_handle_req_data (rg_accum_owner_state == ACCUM_OWNER_IDLE &&& !owner_lookup_reserved
                                &&& !isValid(rg_oc_nbr_loc) &&& !rg_evicting
                                &&& !rg_nbr_bram_pending[1] &&& neighbor_reply_queue.hasReadSpace
                                &&& !rg_load_bram_pending[1] &&& neighbor_req_ready);
        Maybe#(Bit#(2)) found_dir = neighbor_req_dir;
        PMUReqDataMsg found_msg = neighbor_req_msg;
        if (found_dir matches tagged Valid .d) begin
            VPStorageLoc loc = neighbor_req_loc;
            MsgReqLoad rl = found_msg.body;
            VPMapping loc_map = neighbor_req_map;
            rg_nbr_saved_map <= loc_map;

            if (loc_map.kind == LOC_ONCHIP) begin
                NextKind nk_val = neighbor_effective_nk;
                // NB: a NEXT_PENDING frame is neither served nor dequeued, so a
                // request for a page that was deallocated (dealloc resets frame
                // 0 to NEXT_PENDING) parks forever and head-of-line blocks this
                // neighbor's whole request queue. count_req_data_blocked watches
                // for that from the queue side (GH #2).
                if (nk_val != NEXT_PENDING) begin
                    mem_bram.portB.request.put(BRAMRequest {
                        write: False, responseOnWrite: False,
                        address: onAddr(loc_map.set, loc.idx), datain: ?
                    });
                    rg_nbr_bram_pending[1] <= True;
                    rg_nbr_saved_nk  <= nk_val;
                    rg_nbr_saved_loc <= loc;
                    rg_nbr_saved_msg <= found_msg;
                    rg_nbr_saved_dir <= truncate(d);

                    Maybe#(VPStorageLoc) nxt_in_set = tagged Invalid;
                    PMUFrameId max_idx = frpsMaxIdx(loc_map.kind);
                    UInt#(8) frames_left = isValid(rg_next_neighbor_load)
                        ? rg_nbr_frames_left : found_msg.body.frame_limit;
                    if (nk_val == NEXT_FRAME && loc.idx < max_idx && frames_left != 1)
                        nxt_in_set = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);

                    if (!isValid(nxt_in_set))
                        fifo_in_req_data[d].deq;

                    rg_next_neighbor_load <= nxt_in_set;
                    rg_nbr_frames_left <= frames_left == 0 ? 0 : frames_left - 1;
                    rg_neighbor_load_dir <= truncate(d);
                end
            end else if (!oc_read_active
                         && rg_accum_owner_state == ACCUM_OWNER_IDLE) begin
                oc_read_active      <= True;
                start_offchip_latency <= True;
                rg_oc_nbr_loc       <= tagged Valid loc;
                rg_oc_nbr_frames_left <= neighbor_frames_left;
                rg_oc_nbr_discard_successor <= found_msg.body.discard_successor;
                rg_oc_nbr_retry_credit <= False;
                rg_next_neighbor_load <= tagged Invalid;
                rg_oc_nbr_ox        <= found_msg.hdr.origin_x;
                rg_oc_nbr_oy        <= found_msg.hdr.origin_y;
                fifo_in_req_data[d].deq;
            end
        end
    endrule

    (* preempts = "phase4_handle_req_data_rsp, phase7_accum_rmw_rsp" *)
    (* preempts = "phase4_handle_req_data_rsp, phase7_accum_drain_rsp" *)
    (* preempts = "phase8_issue_load_rsp, phase4_handle_req_data_rsp" *)
    rule phase4_handle_req_data_rsp (rg_nbr_bram_pending[0]);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        VPStorageLoc loc = rg_nbr_saved_loc;
        NextKind nk_val = rg_nbr_saved_nk;
        PMUReqDataMsg found_msg = rg_nbr_saved_msg;
        MsgReqLoad rl = found_msg.body;
        VPMapping loc_map = rg_nbr_saved_map;

        `PMU_L2(("[%0t] PMU[%0d,%0d] LOAD NEIGHBOR RSP: for (%0d,%0d) vp=%0d idx=%0d tile=%h nk=%0d",
                    $time, px, py, found_msg.hdr.origin_x, found_msg.hdr.origin_y, loc.vp, loc.idx, tt.t, nk_val));

        Maybe#(VPStorageLoc) nxt_snd = tagged Invalid;
        if (nk_val == NEXT_FRAME && loc.idx < frpsMaxIdx(loc_map.kind))
            nxt_snd = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
        else if (nk_val == NEXT_SET) begin
            VPReference np_ref = mem_np.sub(truncate(pack(loc_map.set)));
            nxt_snd = tagged Valid vpRefToLoc(np_ref, 0);
        end

        neighbor_replies.enq(pack(
            msgLoad(px, py, loc, tt, nxt_snd,
                found_msg.hdr.origin_x, found_msg.hdr.origin_y)));

        rg_nbr_bram_pending[0] <= False;
    endrule

    (* preempts = "send_neighbor_reply, phase7_store" *)
    rule send_neighbor_reply;
        noc_out_fifo.enq(neighbor_replies.first);
        neighbor_replies.deq;
    endrule

    function UInt#(8) distance(PMUCoord x1, PMUCoord y1, PMUCoord x2, PMUCoord y2);
        return extend((x1 > x2) ? (x1 - x2) : (x2 - x1)) + extend((y1 > y2) ? (y1 - y2) : (y2 - y1));
    endfunction

    function Bool other_is_further(
        PMUCoord me_x, PMUCoord me_y,
        PMUCoord other_x, PMUCoord other_y,
        PMUCoord source_x, PMUCoord source_y
    );
        return distance(other_x, other_y, source_x, source_y) > distance(me_x, me_y, source_x, source_y);
    endfunction

    // ================================================================
    // Handle incoming space requests
    // ================================================================
    Bool have_space_request = False;
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1)
        have_space_request = have_space_request
            || (fifo_in_req_space[d].notEmpty && fifo_out_rsp_space[d].notFull);
    // A spare page may leave rg_next_free only once per cycle. The register is
    // a ConfigReg, so promotion could otherwise return a borrowed spare to its
    // host while this rule passes the same page to a neighbor (GH #84).
    (* preempts = "accum_promote_prefetch, phase6c_space_req" *)
    rule phase6c_space_req (!rg_small_setup && !w_reconfiguring && have_space_request);
        Maybe#(Bit#(2)) found_dir = tagged Invalid;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (!isValid(found_dir) && fifo_in_req_space[i].notEmpty && fifo_out_rsp_space[i].notFull)
                found_dir = tagged Valid fromInteger(i);

        if (found_dir matches tagged Valid .d) begin
            fifo_in_req_space[d].deq;
            PMUReqSpaceMsg request = unpack(fifo_in_req_space[d].first);

            Bool nf_is_onchip = False;
            if (rg_next_free matches tagged Valid .nf &&& nf.idx == 0) begin
                if (!vpLocIsLocal(nf, px, py))
                    nf_is_onchip = True;
                else
                    nf_is_onchip = w_nf_vp_map.kind == LOC_ONCHIP;
            end

            if (isBusyStoring()) begin
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
            end else if (rg_next_free matches tagged Valid .nf
                         &&& nf.idx == 0
                         &&& nf_is_onchip) begin
                if (other_is_further(
                    px, py,
                    request.hdr.origin_x, request.hdr.origin_y,
                    nf.x, nf.y)) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: %s vp=%0d to dir %0d",
                             $time, px, py,
                             vpLocIsLocal(nf, px, py) ? "giving local" : "passing remote",
                             nf.vp, d));
                    fifo_out_rsp_space[d].enq(pack(msgRspYes(px, py, vpLocToRef(nf))));
                    if (vpLocIsLocal(nf, px, py)) begin
                        hosted_page_progress.upd(truncate(pack(w_nf_vp_map.set)), HostedPageProgress {
                            last_committed: tagged Invalid, complete: False
                        });
                        // A filled page may wait for its cross-page link. Its
                        // old or uninitialized tail must never look traversable.
                        w_invalidate_hosted_tail <= 1 << pack(w_nf_vp_map.set);
                    end
                    rg_next_free <= tagged Invalid;
                    rg_current_vp_ref <= tagged Invalid;
                    rg_space_found_dir <= tagged Invalid;
                end else begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: anti-thrash block, NO to dir %0d",
                             $time, px, py, d));
                    fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
                end
            end else begin
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
            end
        end
    endrule

    // ================================================================
    // Handle space responses
    // ================================================================
    function Bool hasSpaceResponse();
        Bool found = False;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (fifo_in_rsp_space[i].notEmpty) found = True;
        return found;
    endfunction

    (* preempts = "phase6d_handle_space_rsp, drain_pending_vp_free" *)
    (* preempts = "phase6d_handle_space_rsp, phase6c_space_req" *)
    rule phase6d_handle_space_rsp (!rg_small_setup &&& rg_space_req_in_flight &&& hasSpaceResponse);

        Maybe#(Bit#(2)) best_dir = tagged Invalid;
        UInt#(8) best_dist = 255;
        UInt#(8) num_responses = 0;
        Bool any_yes = False;

        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
            if (fifo_in_rsp_space[i].notEmpty) begin
                num_responses = num_responses + 1;
                PMURspSpaceMsg r = unpack(fifo_in_rsp_space[i].first);
                if (r.body matches tagged Valid .space &&& !rg_got_space_yes) begin
                    any_yes = True;
                    UInt#(8) dx = extend((space.loc.x > px) ? (space.loc.x - px) : (px - space.loc.x));
                    UInt#(8) dy = extend((space.loc.y > py) ? (space.loc.y - py) : (py - space.loc.y));
                    UInt#(8) mdist = dx + dy;
                    if (!isValid(best_dir) || mdist < best_dist) begin
                        best_dir = tagged Valid fromInteger(i);
                        best_dist = mdist;
                    end
                end
            end
        end

        Bool accepted_any = rg_got_space_yes;
        Maybe#(VPReference) dealloc_ref_0 = tagged Invalid;
        Maybe#(VPReference) dealloc_ref_1 = tagged Invalid;

        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
            if (fifo_in_rsp_space[i].notEmpty) begin
                PMURspSpaceMsg r = unpack(fifo_in_rsp_space[i].first);
                fifo_in_rsp_space[i].deq;

                if (r.body matches tagged Valid .space) begin
                    Bool is_best = isValid(best_dir) && fromMaybe(0, best_dir) == fromInteger(i);
                    if (is_best && !rg_got_space_yes) begin
                        `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_RSP: ACCEPT dir %0d vp=%0d at (%0d,%0d) dist=%0d",
                                 $time, px, py, i, space.loc.vp, space.loc.x, space.loc.y, best_dist));
                        rg_next_free <= tagged Valid vpRefToLoc(space.loc, 0);
                        rg_current_vp_ref <= tagged Valid space.loc;
                        rg_space_found_dir <= tagged Valid fromInteger(i);
                        accepted_any = True;
                    end else begin
                        if (!isValid(dealloc_ref_0))
                            dealloc_ref_0 = tagged Valid space.loc;
                        else
                            dealloc_ref_1 = tagged Valid space.loc;
                    end
                end
            end
        end

        Bool need_pending = False;
        VPReference pending_ref = ?;

        if (dealloc_ref_0 matches tagged Valid .ref0) begin
            let ddir = routingDirection(px, py, ref0.x, ref0.y);
            if (ddir matches tagged Valid .dd) begin
                fifo_out_dealloc[pack(dd)].enq(pack(
                    msgDealloc(px, py, ref0, ref0.x, ref0.y)));
                if (dealloc_ref_1 matches tagged Valid .ref1) begin
                    need_pending = True;
                    pending_ref = ref1;
                end
            end else begin
                need_pending = True;
                pending_ref = ref0;
            end
        end

        if (need_pending)
            fifo_pending_remote_dealloc.enq(pending_ref);

        if (rg_space_resps_pending <= num_responses) begin
            rg_space_req_in_flight <= False;
            rg_space_resps_pending <= 0;
            if (!accepted_any && !vp_freelist.is_empty()) begin
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    offchip_hosted_last_committed.upd(truncate(pack(os)), tagged Invalid);
                    Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                    if (oc_vp matches tagged Valid .v) begin
                        v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os });
                        rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                        rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                        rg_space_found_dir <= tagged Invalid;
                        cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                    end
                end
            end
            rg_got_space_yes <= False;
        end else begin
            rg_space_resps_pending <= rg_space_resps_pending - num_responses;
            rg_got_space_yes <= accepted_any;
        end
    endrule

    // ================================================================
    // Allocate free space (local -> neighbor -> off-chip)
    // ================================================================
    function Bool allocationCanProgress();
        Bool can_request = False;
        if (valueOf(BFS_DEPTH) > 0)
            for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1)
                can_request = can_request || (neighbors[d] && fifo_out_req_space[d].notFull);
        return can_request || (!vp_freelist.is_empty()
                               && (!freelist.is_empty() || !oc_freelist.is_empty()));
    endfunction

    (* preempts = "phase6_alloc, drain_pending_vp_free" *)
    (* preempts = "phase6_alloc, phase6c_space_req" *)
    // An unsuccessful attempt must not starve the VP-free rule it preempts.
    // Remote allocation can still proceed without a free local VP.
    rule phase6_alloc ((!rg_small_requested || (rg_small_ready
                            && !freelist.is_empty() && !vp_freelist.is_empty())) &&& (!rg_shuffle || (rg_shuffle_mask != 0 && !rg_shuffle_draining))
                      &&& !isValid(rg_next_free) &&& !rg_space_req_in_flight
                      &&& !w_restoring &&& !rg_evicting &&& allocationCanProgress());
        Bool have_vp = !vp_freelist.is_empty();
        Maybe#(PMUSetId) alloc_set = tagged Invalid;
        if (have_vp)
            alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            Maybe#(VirtualPointer) alloc_vp <- vp_freelist.alloc();
            if (alloc_vp matches tagged Valid .v) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: onchip set=%0d vp=%0d", $time, px, py, s, v));
                v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_ONCHIP, set: s });
                cnt_sets_allocated <= cnt_sets_allocated + 1;
                rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                rg_space_found_dir <= tagged Invalid;
            end
        end else if (valueOf(BFS_DEPTH) > 0) begin
            Bool s0 = neighbors[0] && fifo_out_req_space[0].notFull;
            Bool s1 = neighbors[1] && fifo_out_req_space[1].notFull;
            Bool s2 = neighbors[2] && fifo_out_req_space[2].notFull;
            Bool s3 = neighbors[3] && fifo_out_req_space[3].notFull;
            UInt#(8) num_sent = (s0?1:0) + (s1?1:0) + (s2?1:0) + (s3?1:0);

            if (s0) fifo_out_req_space[0].enq(pack(msgReqSpace(px, py)));
            if (s1) fifo_out_req_space[1].enq(pack(msgReqSpace(px, py)));
            if (s2) fifo_out_req_space[2].enq(pack(msgReqSpace(px, py)));
            if (s3) fifo_out_req_space[3].enq(pack(msgReqSpace(px, py)));

            if (num_sent > 0) begin
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
            end else if (have_vp) begin
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    offchip_hosted_last_committed.upd(truncate(pack(os)), tagged Invalid);
                    Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                    if (oc_vp matches tagged Valid .v) begin
                        v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os });
                        rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                        rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                        rg_space_found_dir <= tagged Invalid;
                        cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                    end
                end
            end
        end else if (have_vp) begin
            Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
            if (oc_set matches tagged Valid .os) begin
                offchip_hosted_last_committed.upd(truncate(pack(os)), tagged Invalid);
                Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                if (oc_vp matches tagged Valid .v) begin
                    v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os });
                    rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                    rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                    rg_space_found_dir <= tagged Invalid;
                    cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                end
            end
        end
    endrule

    // ================================================================
    // Prefetch next set (double-buffer rg_next_free)
    // ================================================================
    (* preempts = "prefetch_next_set, drain_pending_vp_free" *)
    (* preempts = "phase6_alloc, prefetch_next_set" *)
    // Fire only when the allocation can actually SUCCEED. This rule preempts
    // drain_pending_vp_free (and conflicts with the ack-dealloc drain), so
    // firing uselessly while the on-chip freelist is empty starves the very
    // dealloc pipeline that would free a set: vp frees back up ->
    // fifo_pending_vp_free fills -> drain_pending_ack_dealloc blocks ->
    // fifo_pending_ack_dealloc fills -> do_ack blocks -> the reader halts
    // permanently (GH issue #2: scratch PMU froze once its unread backlog
    // covered all 128 on-chip sets).
    rule prefetch_next_set (!w_reconfiguring &&& !rg_small_requested &&& (!rg_shuffle || (rg_shuffle_mask != 0 && !rg_shuffle_draining))
                            &&& !isValid(rg_prefetch_free)
                            &&& isValid(rg_next_free)
                            &&& !rg_space_req_in_flight
                            &&& !rg_evicting
                            &&& !w_restoring
                            &&& !freelist.is_empty()
                            &&& !vp_freelist.is_empty()
                            &&& configured == CONFIGURED);
        Bool have_vp = !vp_freelist.is_empty();
        Maybe#(PMUSetId) alloc_set = tagged Invalid;
        if (have_vp)
            alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            Maybe#(VirtualPointer) alloc_vp <- vp_freelist.alloc();
            if (alloc_vp matches tagged Valid .v) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] PREFETCH_ALLOC: onchip set=%0d vp=%0d", $time, px, py, s, v));
                VPMapping pf_map = VPMapping { kind: LOC_ONCHIP, set: s };
                v2p_write(pack(v), tagged Valid pf_map);
                rg_prefetch_free <= tagged Valid makeVPLoc(px, py, v, 0);
                rg_prefetch_vp_ref <= tagged Valid makeVPRef(px, py, v);
                rg_prefetch_free_map <= pf_map;
            end
        end
    endrule

    // ================================================================
    // Periodic re-poll neighbors when storing off-chip or non-local
    // ================================================================

    rule tick_repoll_timer (rg_repoll_timer > 0);
        rg_repoll_timer <= rg_repoll_timer - 1;
    endrule

    (* preempts = "phase6e_repoll, drain_pending_vp_free" *)
    (* preempts = "phase6e_repoll, phase7_store" *)
    (* preempts = "phase7_store, phase6d_handle_space_rsp" *)
    (* preempts = "phase6_alloc, phase6e_repoll" *)
    (* preempts = "phase6e_repoll, phase6c_space_req" *)
    (* preempts = "accum_promote_prefetch, phase6e_repoll" *)
    rule phase6e_repoll ((!rg_small_requested || rg_small_ready) &&& !w_reconfiguring &&& rg_next_free matches tagged Valid .nf
                                   &&& nf.idx == 0
                                   &&& !rg_space_req_in_flight
                                   &&& !rg_evicting
                                   &&& !isValid(rg_next_to_dequeue)
                                   &&& (vpLocIsLocal(nf, px, py) ? w_nf_vp_map.kind != LOC_ONCHIP : True)
                                   &&& rg_repoll_timer == 0);

        if (!freelist.is_empty() && !vp_freelist.is_empty()) begin
            Maybe#(PMUSetId) local_set <- freelist.alloc();
            if (local_set matches tagged Valid .s) begin
                Maybe#(VirtualPointer) local_vp <- vp_freelist.alloc();
                if (local_vp matches tagged Valid .v) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] REPOLL->LOCAL: returning old vp=%0d, using local set=%0d vp=%0d",
                            $time, px, py, nf.vp, s, v));
                    v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_ONCHIP, set: s });
                    if (vpLocIsLocal(nf, px, py)) begin
                        VPMapping nf_map = w_nf_vp_map;
                        if (nf_map.kind == LOC_OFFCHIP)
                            oc_freelist.free_safe(nf_map.set);
                        // $display("[%0t] DBG PMU[%0d,%0d] VP_ENQ(repoll_local): vp=%0d", $time, px, py, nf.vp);
                        fifo_pending_vp_free.enq(nf.vp);
                    end else begin
                        fifo_pending_remote_dealloc.enq(vpLocToRef(nf));
                    end
                    rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                    rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                    rg_space_found_dir <= tagged Invalid;
                end
            end
        end else if (vpLocIsLocal(nf, px, py) && w_nf_vp_map.kind == LOC_OFFCHIP && valueOf(BFS_DEPTH) > 0) begin
            Bool s0 = neighbors[0] && fifo_out_req_space[0].notFull;
            Bool s1 = neighbors[1] && fifo_out_req_space[1].notFull;
            Bool s2 = neighbors[2] && fifo_out_req_space[2].notFull;
            Bool s3 = neighbors[3] && fifo_out_req_space[3].notFull;
            UInt#(8) num_sent = (s0?1:0) + (s1?1:0) + (s2?1:0) + (s3?1:0);

            if (s0) fifo_out_req_space[0].enq(pack(msgReqSpace(px, py)));
            if (s1) fifo_out_req_space[1].enq(pack(msgReqSpace(px, py)));
            if (s2) fifo_out_req_space[2].enq(pack(msgReqSpace(px, py)));
            if (s3) fifo_out_req_space[3].enq(pack(msgReqSpace(px, py)));

            if (num_sent > 0) begin
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
                VPMapping nf_map = w_nf_vp_map;
                oc_freelist.free_safe(nf_map.set);
                cnt_oc_sets_freed_repoll <= cnt_oc_sets_freed_repoll + 1;
                // $display("[%0t] DBG PMU[%0d,%0d] VP_ENQ(repoll_bfs): vp=%0d", $time, px, py, nf.vp);
                fifo_pending_vp_free.enq(nf.vp);
                rg_next_free <= tagged Invalid;
                rg_current_vp_ref <= tagged Invalid;
                rg_space_found_dir <= tagged Invalid;
            end
        end
        rg_repoll_timer <= 16;
    endrule

    // ================================================================
    // Lazy eviction: triggered when data is waiting and rg_next_free is off-chip
    // ================================================================

    function Maybe#(Tuple2#(EvictRank, PMUSetId)) findEvictCandidate();
`ifdef DISABLE_PMU_EVICTION
        return tagged Invalid;
`else
        StopToken my_evict_rank = effectiveEvictRank();
        Maybe#(Tuple2#(EvictRank, PMUSetId)) candidate = tagged Invalid;
        for (Integer r = valueOf(NUM_EVICT_RANKS) - 1; r >= 0; r = r - 1) begin
            if (!isValid(candidate) && fromInteger(r) > my_evict_rank) begin
                if (evict_head[r] matches tagged Valid .phys_set)
                    candidate = tagged Valid tuple2(fromInteger(r), phys_set);
            end
        end
        return candidate;
`endif
    endfunction

    (* preempts = "start_eviction, phase7_store" *)
    (* preempts = "start_eviction, apply_evict_remove" *)
    (* preempts = "start_eviction, phase6e_repoll" *)
    (* preempts = "start_eviction, phase6b_prefer_onchip" *)
    (* preempts = "start_eviction, apply_nbr_evict_insert" *)
    (* preempts = "start_eviction, apply_ec_patch" *)
    (* preempts = "start_eviction, drain_ec_patch_overflow" *)
    // Promotion and eviction both consume the same unused off-chip spare.
    // Prefer the already-reserved SRAM page; never free an eviction's target.
    (* preempts = "accum_promote_prefetch, start_eviction" *)
    (* preempts = "accum_owner_start, start_eviction" *)
    rule start_eviction (rg_accum_owner_state == ACCUM_OWNER_IDLE
                         &&& !fifo_evict_remove.notEmpty
                         &&& !fifo_ec_patch.notEmpty &&& !isValid(rg_ec_patch_overflow)
                         &&& !rg_accum_bram_pending[1] &&& !rg_small_requested &&& !w_reconfiguring &&& rg_next_free matches tagged Valid .nf
                         &&& nf.idx == 0
                         &&& vpLocIsLocal(nf, px, py)
                         &&& w_nf_vp_map.kind == LOC_OFFCHIP
                         &&& isValid(w_data_in_msg)
                         &&& !rg_evicting
                         &&& findEvictCandidate() matches tagged Valid {.selected_rank, .cand_set});
        EvictListEntry cand = ec_read_A(cand_set);
        VPMapping cand_map = resolveA(cand.vp);

        if (ec_member.sub(ec_idx(cand_set)) == tagged Valid cand.vp
            && cand.rank == extend(selected_rank)
            && cand_map.kind == LOC_ONCHIP && cand_map.set == cand_set) begin
            VPMapping nf_map = w_nf_vp_map;

            `PMU_L1(("[%0t] PMU[%0d,%0d] EVICT_START: src_set=%0d vp=%0d rank=%0d -> dst_oc_set=%0d",
                     $time, px, py, cand_set, cand.vp, cand.rank, nf_map.set));

            rg_evicting <= True;
            rg_evict_src_set <= cand_set;
            rg_evict_dst_set <= nf_map.set;
            rg_evict_vp <= cand.vp;
            rg_evict_nf_vp <= nf.vp;
            rg_evict_idx <= 0;
            rg_evict_phase <= 0;
            rg_next_free <= tagged Invalid;
            rg_current_vp_ref <= tagged Invalid;
            ec_member.upd(ec_idx(cand_set), tagged Invalid);

            if (!isValid(cand.prev_set))
                evict_head[cand.rank] <= cand.next_set;

            if (cand.prev_set matches tagged Valid .prev)
                rg_ec_patch_overflow <= tagged Valid pack(EcPatch {
                    target: prev,
                    new_prev_set: tagged Invalid,
                    new_next_set: tagged Valid cand.next_set
                });
            if (cand.next_set matches tagged Valid .nxt)
                fifo_ec_patch.enq(pack(EcPatch {
                    target: nxt,
                    new_prev_set: tagged Valid cand.prev_set,
                    new_next_set: tagged Invalid
                }));
        end else begin
            // Use the selected list, not a rank left by a previous lease.
            // A corrupt self-link must not monopolize store arbitration.
            evict_head[selected_rank] <= (cand.rank == extend(selected_rank)
                && cand.next_set != tagged Valid cand_set) ? cand.next_set : tagged Invalid;
        end
    endrule

    (* preempts = "phase7_accum_rmw_req, do_eviction_step" *)
    (* preempts = "phase7_accum_drain_req, do_eviction_step" *)
    (* preempts = "phase8_issue_load_req, do_eviction_step" *)
    rule do_eviction_step (rg_evicting &&& !rg_evict_bram_pending
                           &&& !rg_load_bram_pending[1]
                           &&& rg_evict_phase <= extend(evict_max_phase));
        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: onAddr(rg_evict_src_set, rg_evict_idx), datain: ?
        });
        rg_evict_saved_nk <= readNextKind(onAddr(rg_evict_src_set, rg_evict_idx));
        rg_evict_bram_pending <= True;
    endrule

    (* preempts = "phase7_accum_rmw_rsp, do_eviction_finish_step" *)
    (* preempts = "phase7_accum_drain_rsp, do_eviction_finish_step" *)
    (* preempts = "phase8_issue_load_rsp, do_eviction_finish_step" *)
    // Hold the SRAM response and mapping until the off-chip write is granted.
    // Eviction copies consume the same per-tile write budget as normal stores
    // and owner RMW; copying metadata is part of that tile transaction.
    rule do_eviction_finish_step (rg_evicting &&& rg_evict_bram_pending &&& oc_wr_grant_w);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        NextKind nk = rg_evict_saved_nk;

        oc_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: ocAddr(rg_evict_dst_set, rg_evict_idx), datain: tt
        });
        oc_nk_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: ocAddr(rg_evict_dst_set, rg_evict_idx), datain: nk
        });

        if (nk == NEXT_SET) begin
            VPReference np_val = mem_np.sub(truncate(pack(rg_evict_src_set)));
            oc_np_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: truncate(pack(rg_evict_dst_set)), datain: np_val
            });
        end

        cnt_evicted_tiles_written <= cnt_evicted_tiles_written + 1;
        rg_evict_idx <= rg_evict_idx + 1;
        rg_evict_phase <= rg_evict_phase + 1;
        rg_evict_bram_pending <= False;
    endrule

    (* preempts = "do_eviction_complete, drain_pending_vp_free" *)
    rule do_eviction_complete (rg_evicting &&& !rg_evict_bram_pending
                               &&& rg_evict_phase > extend(evict_max_phase));
        // All copied payload writes precede this completion. Publish the
        // valid hosted frontier on the same commit as the new mapping, before
        // freeing the source SRAM page; partial-page frontiers stay partial.
        offchip_hosted_last_committed.upd(truncate(pack(rg_evict_dst_set)),
            hosted_page_progress.sub(truncate(pack(rg_evict_src_set))).last_committed);
        v2p_write(pack(rg_evict_vp), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: rg_evict_dst_set });
        freelist.free_safe(rg_evict_src_set);
        fifo_pending_vp_free.enq(rg_evict_nf_vp);
        cnt_evictions <= cnt_evictions + 1;
        rg_evicting <= False;
    endrule

    // ================================================================
    // Drain pending remote dealloc
    // ================================================================
    rule drain_pending_dealloc;
        VPReference vr = fifo_pending_remote_dealloc.first;
        let dir = routingDirection(px, py, vr.x, vr.y);
        if (dir matches tagged Valid .dd) begin
            fifo_out_dealloc[pack(dd)].enq(pack(msgDealloc(px, py, vr, vr.x, vr.y)));
            fifo_pending_remote_dealloc.deq;
        end
    endrule

    rule drain_ack_remote_dealloc;
        VPReference vr = fifo_ack_remote_dealloc.first;
        let dir = routingDirection(px, py, vr.x, vr.y);
        if (dir matches tagged Valid .dd) begin
            fifo_out_dealloc[pack(dd)].enq(pack(msgDealloc(px, py, vr, vr.x, vr.y)));
            fifo_ack_remote_dealloc.deq;
        end
    endrule

    (* descending_urgency = "drain_pending_ack_dealloc, phase7_store" *)
    (* preempts = "drain_emit_nk_none, drain_pending_ack_dealloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase6b_prefer_onchip" *)
    (* preempts = "drain_pending_ack_dealloc, phase6_alloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase6d_handle_space_rsp" *)
    (* preempts = "drain_pending_ack_dealloc, phase6e_repoll" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_step" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_finish_step" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_complete" *)
    (* preempts = "drain_pending_ack_dealloc, phase5_noc_receive_store" *)
    (* preempts = "drain_pending_ack_dealloc, apply_link_update" *)
    (* preempts = "drain_pending_ack_dealloc, apply_pending_nk_none" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc_1" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc_2" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc_3" *)
    (* preempts = "drain_pending_ack_dealloc, phase7_accum_rmw_req" *)
    (* preempts = "drain_pending_ack_dealloc, phase7_accum_drain_req" *)
    (* descending_urgency = "drain_pending_ack_dealloc, phase8_issue_load_req" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_handle_req_data" *)
    (* preempts = "drain_pending_ack_dealloc, drain_pending_vp_free" *)
    (* preempts = "drain_pending_vp_free, small_check_capacity" *)
    (* preempts = "drain_pending_ack_dealloc, small_check_capacity" *)
    (* preempts = "drain_pending_ack_dealloc, accum_owner_start" *)
    rule drain_pending_ack_dealloc (fifo_pending_ack_dealloc.notEmpty
            && (!rg_evicting || fifo_pending_ack_dealloc.first != rg_evict_vp)
            && (rg_accum_owner_state == ACCUM_OWNER_IDLE
                || fifo_pending_ack_dealloc.first != rg_owner_request.body.loc.vp));
        VirtualPointer vp = fifo_pending_ack_dealloc.first;
        let vp_entry = v2p_read_C(vp);
        if (isValid(vp_entry)) begin
            VPMapping vp_map = fromMaybe(unpack(0), vp_entry);
            (* split *)
            if (vp_map.kind == LOC_OFFCHIP) begin
                oc_freelist.free_safe(vp_map.set);
                oc_nk_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: ocAddr(vp_map.set, 0), datain: NEXT_PENDING
                });
                cnt_oc_sets_freed <= cnt_oc_sets_freed + 1;
            end else begin
                writeNextKind(onAddr(vp_map.set, 0), NEXT_PENDING);
                // With no older removal or patch in flight, reclaim this
                // entry immediately using the same unlink operation. The
                // deferred path remains available when ordering is unsettled.
                if (ec_member.sub(ec_idx(vp_map.set)) == tagged Valid vp) begin
                    if (!fifo_evict_remove.notEmpty && !fifo_ec_patch.notEmpty
                        && !isValid(rg_ec_patch_overflow)) begin
                        EvictListEntry entry = ec_read_A(vp_map.set);
                        if (!isValid(entry.prev_set))
                            evict_head[entry.rank] <= entry.next_set;
                        else begin
                            PMUSetId prev = fromMaybe(?, entry.prev_set);
                            EvictListEntry prev_entry = ec_read_A(prev);
                            ec_write(prev, EvictListEntry {
                                vp: prev_entry.vp, rank: prev_entry.rank,
                                next_set: entry.next_set, prev_set: prev_entry.prev_set });
                        end
                        if (entry.next_set matches tagged Valid .nxt)
                            fifo_ec_patch.enq(pack(EcPatch {
                                target: nxt,
                                new_prev_set: tagged Valid entry.prev_set,
                                new_next_set: tagged Invalid }));
                        `PMU_L1(("[%0t] PMU[%0d,%0d] FUSED_RECLAIM vp=%0d set=%0d", $time, px, py, vp, vp_map.set));
                        ec_member.upd(ec_idx(vp_map.set), tagged Invalid);
                        freelist.free_safe(vp_map.set);
                    end else
                        fifo_evict_remove.enq(vp_map.set);
                end else
                    freelist.free_safe(vp_map.set);
                cnt_sets_freed <= cnt_sets_freed + 1;
            end
            fifo_pending_vp_free.enq(vp);
        end
        fifo_pending_ack_dealloc.deq;
    endrule

    Wire#(Maybe#(ChannelMessageBits)) w_data_out_msg <- mkDWire(tagged Invalid);

    // GH #18: decouple presenting a beat from retiring it.
    //
    // Previously one beat could be outstanding: `attach` was blocked until
    // `do_ack` had finished the retirement bookkeeping, so the read path emitted
    // one beat every two cycles regardless of buffering. Retiring before
    // presenting in the same cycle is not an option -- it closes an ordering
    // cycle through eviction (do_ack -> attach -> start_eviction ->
    // apply_evict_remove -> drain_pending_ack_dealloc -> do_ack).
    //
    // Instead, load_buf is dequeued when the consumer acks, so the next head is
    // visible on the following cycle, and the acked entry waits in retire_q for
    // bookkeeping that may lag. Presentation never waits on retirement, so no
    // do_ack -> attach edge exists and the schedule stays acyclic.
    FIFOF#(LoadBufEntryBits) retire_q <- mkSizedFIFOF(2);
    Wire#(Maybe#(LoadBufEntryBits)) w_presented <- mkDWire(tagged Invalid);
    // A pt_resolve entry is never presented: the frame's payload already left
    // as its preview. attach hands it to retirement itself, as if acked.
    PulseWire pw_retire_unpresented <- mkPulseWire;

    rule attach if (load_buf.notEmpty &&& retire_q.notFull);
        w_presented <= tagged Valid load_buf.first;
        LoadBufEntry e = unpack(load_buf.first);
        if (rg_shuffle) begin
            Bool final_tile = rg_shuffle_in_final_tile || e.loc == rg_shuffle_read_final_tile;
            if (final_tile)
                e.data.t_st = rg_shuffle_out_t_st;
            if (e.loc == rg_shuffle_read_tail)
                e.data.st = rg_shuffle_out_st;
        end
        if (e.pt_resolve)
            pw_retire_unpresented.send();
        else
            w_data_out_msg <= tagged Valid pack(ChannelMessage {
                body: tagged Tag_Data tuple3(
                    tagged Tag_Tile e.data.t, e.data.st, e.data.t_st),
                id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
            });
    endrule

    // Is this the final data beat of the stream, i.e. the one the trailing
    // Tag_EndToken must follow?
    //
    // Parallel reads keep using data.et, which the read side stamps from the
    // rg_par_matrix_et latch on (is_terminator && is_last_repeat) -- a read-time
    // decision, not stored tile data. Non-parallel reads cannot use `dealloc`
    // alone: it marks the last read of EVERY chunk, and the per-tile et bit used
    // to narrow that to the last chunk. Compare against the location of the final
    // stored tile instead, snapshotted on the end-token beat.
    function Bool isFinalDataBeat(LoadBufEntry e);
        if (e.par_read)
            return e.data.et == 1;
        else if (rg_et_last_loc matches tagged Valid .fl)
            return e.dealloc && rg_data_stream_closed
                   && vpLocSamePage(e.loc, fl) && e.loc.idx == fl.idx;
        else
            return False;
    endfunction

    PulseWire do_deq <- mkPulseWire;
    rule deq if (do_deq || pw_retire_unpresented);
        load_buf.deq;
    endrule

    (*preempts = "deq, deq_failed" *)
    rule deq_failed if (do_deq);
        `PMU_L2(("[%0t] PMU[%0d,%0d] DATA_OUT: deq failed", $time, px, py));
    endrule

    PulseWire pw_shuffle_bucket_retired <- mkPulseWire;

    // Keep shuffle metadata writes out of ordinary retirement. Sharing these
    // registers with phase7_store makes BSC serialize stores and retirement
    // even in non-shuffle modes, halving resident Bufferize throughput.
    rule retire_shuffle_bucket (pw_shuffle_bucket_retired);
        Bit#(128) remaining = rg_shuffle_valid & ~(1 << rg_shuffle_bucket);
        rg_shuffle_valid <= remaining;
        rg_shuffle_reading <= False;
        rg_shuffle_announced <= False;
        if (remaining == 0) begin
            rg_shuffle_group_open <= False;
            rg_shuffle_draining <= False;
            rg_shuffle_logical_start <= True;
        end
    endrule

    PulseWire pw_capacity_matrix_retired <- mkPulseWire;

    Wire#(Maybe#(VPStorageLoc)) w_retired_continuation <- mkDWire(tagged Invalid);

    rule do_ack (retire_q.notEmpty);
        LoadBufEntry e = unpack(retire_q.first);
        Bool final_store_retired = False;
        // Ordinary streams returned capacity at their final storage read.
`ifdef STORAGE_CAPACITY_TRACE
        if (!rg_shuffle && !rg_passthrough && !e.par_read
            && e.dealloc && !isValid(e.next))
            $display("[%0t] STORAGE_FINAL_RETIRED[%0d,%0d]", $time, px, py);
`endif
        if (rg_shuffle && !isValid(e.next)) begin
            if (e.loc != rg_shuffle_read_tail)

`ifdef RTL_FREEZE
                        pw_internal_errors[28].send();
`else
                        $fatal(1, "PMU[%0d,%0d] shuffle bucket %0d ended before its stored tail", px, py, rg_shuffle_bucket);
`endif

            pw_shuffle_bucket_retired.send();
        end
        if (!e.par_read && e.dealloc &&& rg_last_stored_loc matches tagged Valid .last_loc
                &&& vpLocSamePage(e.loc, last_loc) &&& e.loc.idx == last_loc.idx)
            final_store_retired = True;
        // $display("[%0t] DBG DO_ACK: vp=%0d idx=%0d dealloc=%0d has_next=%0d",
        //          $time, e.loc.vp, e.loc.idx, e.dealloc, isValid(e.next));
        `PMU_L1(("[%0t] PMU[%0d,%0d] DATA_OUT: vp=%0d idx=%0d origin x=%0d y=%0d tile=%h st=%0d preview=%0d resolve=%0d",
        $time, px, py, e.loc.vp, e.loc.idx, e.loc.x, e.loc.y, e.data.t, e.data.st,
        pack(e.pt_preview), pack(e.pt_resolve)));
        if (!e.pt_resolve)
            cnt_data_out <= cnt_data_out + 1;

        if (rg_pr_reading) begin
            if (e.next matches tagged Valid .nloc) begin
                PMUReadReq nreq = PMUReadReq {
                    x: nloc.x, y: nloc.y, vp: nloc.vp, idx: nloc.idx,
                    dealloc: False, st: 0 };
                rg_next_to_dequeue <= tagged Valid nreq;
            end else begin
                rg_pr_reading <= False;
                rg_next_to_dequeue <= tagged Invalid;

                UInt#(8) n_chunks = rg_parallel_linear_to_blocked
                                        ? rg_parallel_n
                                        : rg_par_rows_per_mgroup;
                UInt#(8) heads_per_mg = rg_parallel_linear_to_blocked
                                            ? rg_par_rows_per_mgroup
                                            : rg_parallel_n;
                Bool last_cc = (rg_pr_chunk_col + 1 >= n_chunks);
                Bool last_mg = (rg_pr_read_mgroup_idx + 1 >= rg_parallel_m);
                // Output stop-token level this just-finished sub-block terminates
                // on (mirrors phase8_issue_load_rsp / golden model). A repeat
                // SECTION is the run of sub-blocks up to and including the one
                // whose level reaches rg_repeat_rank.
                StopToken sect_st = rg_parallel_linear_to_blocked
                    ? ((last_cc && last_mg) ? 4 : (last_cc ? 3 : 2))
                    : ((last_cc && last_mg) ? 2 : 1);
                Bool is_section_end = (sect_st >= rg_repeat_rank);
                Bool repeats_remain = (rg_internal_repeat_max > 0
                    && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max);

                if (is_section_end && repeats_remain) begin
                    // Replay the whole st>=repeat_rank section: restore the read
                    // cursor to the section start and re-emit its head ref. The
                    // accept-token path consumes it and re-reads the section
                    // (chunk_col / m-group advances within the section then flow
                    // normally, including rank>=4 m-group self-issue below).
                    rg_internal_repeat_ctr <= rg_internal_repeat_ctr + 1;
                    rg_parallel_heads <= rg_sect_start_heads;
                    rg_pr_chunk_col <= rg_sect_start_chunk_col;
                    rg_pr_read_mgroup_idx <= rg_sect_start_mgroup;
                    VPStorageLoc sect_head = rg_sect_start_heads[0];
                    rg_par_pending_token <= tagged Valid TokenOut {
                        head: vpLocToRef(sect_head), st: 0, t_st: 0, et: 0 };
                    `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: section done (st=%0d), repeat %0d/%0d",
                             $time, px, py, sect_st, rg_internal_repeat_ctr + 1, rg_internal_repeat_max));
                end else begin
                    if (is_section_end) begin
                        rg_internal_repeat_ctr <= 0;
                        rg_par_new_section <= True;
                    end
                    UInt#(8) next_cc = rg_pr_chunk_col + 1;
                    if (next_cc < n_chunks) begin
                        rg_pr_chunk_col <= next_cc;
                        VPStorageLoc first_head = rg_parallel_heads[0];
                        // For a parallel-accum read, ride the stream end token on the
                        // ref that drives the FINAL sub-block (last chunk of the last
                        // m-group of the final matrix) so the RMU acks ref-end only
                        // after the whole matrix is read and its data end token (on
                        // the final data tile) has gone out. L2B/non-accum reads
                        // carry their end token on the store-emitted tokens, so leave
                        // those refs at et=0.
                        Bool drives_final_subblk = rg_par_accum_read
                            && (rg_par_matrix_et == 1)
                            && (next_cc + 1 == n_chunks)
                            && (rg_pr_read_mgroup_idx + 1 == rg_parallel_m);
                        rg_par_pending_token <= tagged Valid TokenOut {
                            head: vpLocToRef(first_head), st: 0, t_st: 0,
                            et: (drives_final_subblk ? 1 : 0) };
                        `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: sub-block done, emitting ref for chunk_col %0d",
                                 $time, px, py, next_cc));
                    end else begin
                        rg_pr_chunk_col <= 0;
                        UInt#(8) next_mg = rg_pr_read_mgroup_idx + 1;
                        if (next_mg >= rg_parallel_m) begin
                            // Reordering means the final physical store need not
                            // be the final output. Record retirement only after
                            // the entire matrix's last repeat. Close can arrive
                            // before, with, or after this retirement; the later
                            // CReg port in phase7 observes the simultaneous case.
                            final_store_retired = True;
                            // Matrix fully read on its last repeat: reset the
                            // parallel counters/head-table cursor and release the
                            // input backpressure for the next matrix.
                            rg_pr_read_mgroup_idx <= 0;
                            rg_all_row_head_count <= 0;
                            rg_par_head_in_mgroup <= 0;
                            rg_parallel_mgroup_idx <= 0;
                            rg_par_matrix_buffered <= False;
                            pw_capacity_matrix_retired.send();
                            rg_par_matrix_et <= 0;
                            rg_par_matrix_head_st <= 0;
                            // Parallel-accum self-advance ends with the matrix;
                            // the next matrix re-arms it at its drain.
                            rg_par_accum_read <= False;
                            // rg_par_new_section is already set True above (matrix
                            // completion is a section end: st=4 >= repeat_rank), so
                            // do not write it again here -- a second write to the
                            // same register in one rule is illegal (G0004).
                            //
                            // Drop any stale read-side self-loop token left in the
                            // lookahead / pending slots from this matrix's final
                            // sub-block. Otherwise phase8_consume_lookahead would
                            // fire on it after the reset and re-issue an m-group-0
                            // load from vr_all_row_heads[0] -- but those heads have
                            // just been deallocated (last-repeat set frees), and the
                            // next matrix has not been stored yet (one-matrix-at-a-
                            // time blocks the store during the read), so the load
                            // targets freed memory and deadlocks. Clearing them makes
                            // the read wait for the next matrix's store-emitted head
                            // token (consumed via phase8_accept_token), exactly like
                            // the rank-4 matrix-to-matrix transition. The one-matrix
                            // backpressure guarantees the lookahead slot cannot hold
                            // a real next-matrix token here, so nothing is lost.
                            pw_lookahead_consumed.send();
                            rg_par_pending_token <= tagged Invalid;
                            `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: matrix complete, resetting parallel state",
                                     $time, px, py));
                        end else begin
                            rg_pr_read_mgroup_idx <= next_mg;
                            // During a matrix-level (rank>=4) replay the store's
                            // m-group tokens do not re-arrive; self-issue the next
                            // m-group's head from the (still-resident) table. The
                            // parallel-accum read also self-advances m-groups
                            // (fill suppressed the per-m-group store tokens), so
                            // it needs the same self-issue regardless of repeat.
                            // A completed section resets the counter below, but
                            // this rule still observes its old value. Do not let
                            // a rank-3 replay synthesize readiness for the next
                            // m-group; wait for its store-emitted token instead.
                            if ((!is_section_end && rg_internal_repeat_ctr > 0) || rg_par_accum_read) begin
                                UInt#(7) nmg_base = truncate(next_mg * heads_per_mg);
                                VPStorageLoc nmg_head = vr_all_row_heads[nmg_base];
                                // When each m-group is a single chunk (n_chunks==1),
                                // the final sub-block is driven by this m-group-
                                // advance ref, so ride the end token here for the
                                // last m-group of the final matrix (chunk-advance ref
                                // above never fires in that case).
                                Bool drives_final_subblk = rg_par_accum_read
                                    && (rg_par_matrix_et == 1)
                                    && (n_chunks <= 1)
                                    && (next_mg + 1 == rg_parallel_m);
                                rg_par_pending_token <= tagged Valid TokenOut {
                                    head: vpLocToRef(nmg_head), st: 0, t_st: 0,
                                    et: (drives_final_subblk ? 1 : 0) };
                            end
                            `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: m-group %0d complete",
                                     $time, px, py, rg_pr_read_mgroup_idx));
                        end
                    end
                end
            end
        end else if (e.pt_preview) begin
            // The reader is still parked on this frame (rg_pt_tail_sent). Its
            // pt_resolve read retires it and continues the stream; a preview
            // carries no successor and must not end the read here.
            noAction;
        end else if (rg_chained_chunks > 0) begin
            // The issue side has already started a later chunk. Retiring this
            // older chunk must neither reissue it nor consume another token.
            if (!isValid(e.next)) begin
                if (rg_internal_repeat_max > 0
                    && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max) begin
                    rg_internal_repeat_ctr <= rg_internal_repeat_ctr + 1;
                end else begin
                    if (rg_internal_repeat_max > 0)
                        rg_internal_repeat_ctr <= 0;
                    pw_chained_chunk_retired.send();
                    if (rg_chained_chunks == 1)
                        rg_next_to_dequeue <= rg_chained_issue_context;
                end
            end
        end else if (e.next matches tagged Valid .nloc) begin
            Bool cont_dealloc = isValid(rg_next_to_dequeue) ? rg_next_to_dequeue.Valid.dealloc : False;
            StopToken cont_st = isValid(rg_next_to_dequeue) ? rg_next_to_dequeue.Valid.st : rg_repeat_st;
            PMUReadReq nreq = PMUReadReq {
                x: nloc.x, y: nloc.y, vp: nloc.vp, idx: nloc.idx,
                dealloc: cont_dealloc,
                st: cont_st };
            rg_next_to_dequeue <= tagged Valid nreq;
        end else begin
            if (rg_internal_repeat_max > 0
                && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max) begin
                rg_internal_repeat_ctr <= rg_internal_repeat_ctr + 1;
                rg_next_to_dequeue <= tagged Invalid;
            end else begin
                if (rg_internal_repeat_max > 0)
                    rg_internal_repeat_ctr <= 0;
                Maybe#(VPStorageLoc) retire_lookahead = rg_token_lookahead_loc;
                Bool retire_dealloc = rg_token_lookahead_dealloc;
                StopToken retire_st = rg_token_lookahead_st;
                if (retire_lookahead matches tagged Valid .la_loc) begin
                    if (rg_small_ready) rg_small_read_iteration <= 1;
                    rg_chained_issue_context <= tagged Invalid;
                    Bool la_dealloc = retire_dealloc;
                    StopToken la_st = retire_st;
                    if (rg_internal_repeat_max > 1) begin
                        rg_repeat_base <= la_loc;
                        rg_repeat_st <= la_st;
                        rg_repeat_dealloc <= retire_dealloc;
                        rg_loads_initiated <= 1;
                        la_dealloc = False;
                    end
                    rg_next_to_dequeue <= tagged Valid PMUReadReq {
                        x: la_loc.x, y: la_loc.y, vp: la_loc.vp, idx: 0,
                        dealloc: la_dealloc, st: la_st
                    };
                    rg_next_pending_load <= tagged Valid la_loc;
                    pw_lookahead_consumed.send();
                    `PMU_L1(("[%0t] PMU[%0d,%0d] DO_ACK_CONSUME_LOOKAHEAD: vp=%0d",
                             $time, px, py, la_loc.vp));
                end else begin
                    rg_next_to_dequeue <= tagged Invalid;
                end
            end
        end

        // Crossing to a new PAGE is what arms the next load: phase5_noc_receive_load
        // only delivers tiles, so if this is skipped no further request is ever
        // issued and the read path stops dead with every probe looking healthy.
        // Comparing VP numbers alone missed the case where the NEXT_SET successor
        // reuses the number of the page just finished (GH #2, cycle 3,648,664).
        // A page read over the NoC has no self-chain: the responder streams the
        // frames of one set and hands back the NEXT_SET target, so this is the
        // only place the following page is ever requested. Identify pages by
        // owner AND number -- VP spaces are per-PMU and numbers get recycled, so
        // a successor that happens to reuse the current number is still a
        // different page (GH #2: that collision stopped the read dead at cycle
        // 3,648,664, with nothing in flight and every probe reading healthy).
        Bool next_is_new_page = case (e.next) matches
            tagged Valid .nloc : !vpLocSamePage(nloc, e.loc);
            default            : False;
        endcase;
        Bool next_already_issued = e.next_issued;

        if (e.next matches tagged Valid .nloc
            &&& rg_chained_chunks == 0
            &&& next_is_new_page &&& !next_already_issued) begin
            `PMU_L1(("[%0t] PMU[%0d,%0d] ACK_BATON: from vp=%0d idx=%0d owner=(%0d,%0d) to vp=%0d owner=(%0d,%0d) pend_valid=%0d",
                     $time, px, py, e.loc.vp, e.loc.idx, e.loc.x, e.loc.y,
                     nloc.vp, nloc.x, nloc.y,
                     pack(isValid(rg_next_pending_load))));
            if (!isValid(rg_next_pending_load)) begin
                rg_next_pending_load <= e.next;
                w_retired_continuation <= e.next;
            end
        end

        // Assertion (GH #2): on a plain sequential walk the only legal same-page
        // successor is the next frame. Anything else means the walk followed a
        // stale NEXT_SET/np link -- the metadata of a recycled set -- and is
        // about to re-enter a page it just finished (which it then deallocates,
        // leaving the follow-up request unanswerable).
        // Excluded: parallel reads walk m-group row heads and repeats re-read a
        // frame, so both revisit indices by design.
        if (`DEBUG_PMU_WATCH != 0) begin
            if (e.next matches tagged Valid .nloc
                &&& !e.par_read &&& !rg_par_accum_read
                &&& rg_internal_repeat_max == 0
                &&& nloc.vp == e.loc.vp
                &&& nloc.x == e.loc.x &&& nloc.y == e.loc.y
                &&& nloc.idx != e.loc.idx + 1)
                $display("[%0t] PMU[%0d,%0d] BUG SELF_LOOP_NEXT: at vp=%0d idx=%0d owner=(%0d,%0d) next idx=%0d dealloc=%0d",
                         $time, px, py, e.loc.vp, e.loc.idx, e.loc.x, e.loc.y,
                         nloc.idx, pack(e.dealloc));
        end

        if (e.dealloc) begin
            Bool e_local = vpLocIsLocal(e.loc, px, py);
            if (e.par_read) begin
                // Parallel reads overload e.next for sub-block traversal control,
                // so the generic last_frame heuristic below does not apply. The
                // load-issue stage already set dealloc exactly on the read that
                // consumed a row's last frame (set boundary) on the last repeat,
                // so free that row's set now. (Each row is its own VP; freeing it
                // reclaims all of the row's frames at once.)
                if (e_local)
                    fifo_pending_ack_dealloc.enq(e.loc.vp);
                else
                    fifo_ack_remote_dealloc.enq(vpLocToRef(e.loc));
            end else begin
                VPMapping e_map = e_local ? resolveB(e.loc.vp)
                                          : VPMapping { kind: LOC_ONCHIP, set: 0 };
                PMUFrameId max_idx = frpsMaxIdx(e_map.kind);
                Bool last_frame = (e.loc.idx == max_idx)
                    || !isValid(e.next)
                    || (isValid(e.next) && !vpLocSamePage(fromMaybe(?, e.next), e.loc));
                if (last_frame && e_local) begin
                    if (rg_small_ready)
                        small_free.enq(makeVPLoc(px, py, e.loc.vp, 0));
                    else fifo_pending_ack_dealloc.enq(e.loc.vp);
                end else if (last_frame && !e_local) begin
                    fifo_ack_remote_dealloc.enq(vpLocToRef(e.loc));
                end
            end
        end

        if (final_store_retired)
            rg_last_store_retired[0] <= True;
        // End may arrive after the final parallel load was issued, so its
        // read-time et bit alone cannot cover every close/retirement ordering.
        if (isFinalDataBeat(e)
            || (e.par_read && final_store_retired && rg_data_stream_closed))
            rg_data_et_pending[0] <= True;
        retire_q.deq;
    endrule

    rule display_fifo_pending_ack_dealloc_full if (`PMU_PERF_COUNTERS_DISPLAY != 0 && `DEBUG_PMU_WATCH != 0 && !fifo_pending_ack_dealloc.notFull);
        $display("PMU[%0d,%0d] FIFO_PENDING_ACK_DEALLOC is full", px, py);
    endrule


    // Keep the outgoing request port outside do_ack: putting its FIFO write
    // in retirement serializes retirement with local read issuance. The wire
    // publishes only the continuation established by retirement in this cycle.
    rule issue_retired_remote_page (!rg_retirement_request_sent
                                   && !load_buf.notEmpty && !rg_load_bram_pending[1]
                                   && !rg_accum_bram_pending[1] && !rg_nbr_bram_pending[0]
                                   && !rg_evict_bram_pending && !oc_read_active
                                   && rg_accum_owner_state == ACCUM_OWNER_IDLE
                                   && !owner_lookup_reserved && !w_reconfiguring && !w_restoring
                                   && configured == CONFIGURED
                                   &&& w_retired_continuation matches tagged Valid .loc
                                   &&& !vpLocIsLocal(loc, px, py));
        let dir = routingDirection(px, py, loc.x, loc.y);
        if (dir matches tagged Valid .dd) begin
            if (fifo_out_req_data[pack(dd)].notFull) begin
                fifo_out_req_data[pack(dd)].enq(pack(remoteLoadRequest(loc)));
                rg_retirement_request_sent <= True;
            end
        end
    endrule

    // The normal issue rule is suppressed while this marker is set. Clear
    // the already-issued cursor without requiring SRAM ownership or further
    // consumer progress; a full returning burst cannot block this cleanup.
    rule clear_retired_remote_page (rg_retirement_request_sent);
        rg_next_pending_load <= tagged Invalid;
        rg_retirement_request_sent <= False;
    endrule

    Wire#(Bool) w_data_out_activity <- mkDWire(False);
    Wire#(Bool) w_token_out_activity <- mkDWire(False);

    PulseWire ack_data_out <- mkPulseWire;
    (* fire_when_enabled *)
    rule do_ack_data_out if (ack_data_out);
        w_data_out_activity <= True;
        // ack() cannot say WHICH beat it acked, so recompute what dataout offered.
        // A trailing Tag_EndToken has no load_buf entry behind it, so it must not
        // arm the entry-retirement path.
        if (isValid(w_data_out_msg))
            do_deq.send();
        else
            rg_data_et_pending[1] <= False;
    endrule

    (* fire_when_enabled *)
    rule track_shuffle_final_tile (rg_shuffle && ack_data_out
                                  &&& w_presented matches tagged Valid .raw);
        LoadBufEntry e = unpack(raw);
        if (e.loc == rg_shuffle_read_final_tile)
            pw_shuffle_enter_final.send();
    endrule

    // attach only presents while retire_q has room, so this enq always has a slot;
    // the watchdog exists because a dropped push would silently strand a page.
    rule push_retire ((ack_data_out || pw_retire_unpresented)
                      &&& w_presented matches tagged Valid .eb);
        retire_q.enq(eb);
    endrule
    (* preempts = "push_retire, push_retire_failed" *)
    rule push_retire_failed ((ack_data_out || pw_retire_unpresented) &&& isValid(w_presented));
        $display("[%0t] PMU[%0d,%0d] BUG RETIRE_Q_PUSH_DROPPED", $time, px, py);
    endrule

    // Parallel store refs announce row-group readiness. Exposing one during
    // an active sub-block lets lookahead spend it as a read-continuation ref;
    // the displaced continuation can then be overwritten by the next do_ack.
    // Admit store refs only at first-pass row-group boundaries. Replays and
    // intra-group steps are driven by the read-side continuation slot.
    function Bool storeTokenVisible();
        return isValid(rg_pending_token_out[0])
            && (!rg_parallel_active || (!rg_pr_reading
                && !isValid(rg_next_to_dequeue) && rg_pr_chunk_col == 0
                && rg_internal_repeat_ctr == 0));
    endfunction
    Wire#(Bool) w_store_token_visible <- mkDWire(False);
    rule snapshot_store_token_visible;
        w_store_token_visible <= storeTokenVisible();
    endrule

    PulseWire ack_token_out <- mkPulseWire;
    (* fire_when_enabled *)
    rule do_ack_token_out if (ack_token_out);
        // dataout() emits only ONE token, prioritizing the store-side
        // eligible rg_pending_token_out over the read-side rg_par_pending_token. Clear
        // only the one that was actually emitted; clearing both would silently
        // drop the lower-priority read self-loop ref when the two contend in the
        // same cycle (store m-group head vs read chunk-col/section ref), stalling
        // the parallel read. This collision happens once one-matrix-at-a-time
        // backpressure makes the store run concurrently with the read.
        if (w_store_token_visible)
            rg_pending_token_out[1] <= tagged Invalid;
        else if (isValid(rg_par_pending_token))
            rg_par_pending_token <= tagged Invalid;
        else
            // Neither slot was occupied, so what dataout offered was the trailing
            // Tag_EndToken.
            rg_token_et_pending[1] <= False;
        w_token_out_activity <= True;
    endrule

    // The token path has nothing further to emit: both ref slots are empty (checked
    // by dataout) and no accumulator drain is still in flight that would produce one
    // more ref after the end token. Without this the trailing ref end token could
    // overtake an accum drain token that lands a couple of cycles later.
    Bool token_stream_quiet = !rg_accum_waiting && !rg_accum_bram_pending[1]
                              && !rg_accum_dirty
                              && !rg_accum_reducing;

    rule snapshot_oc_rd_credit_wanted (!w_reconfiguring && !w_restoring);
        Bool rd_w = False;
        if (isValid(rg_next_pending_load) && !oc_read_active && configured == CONFIGURED) begin
            VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
            if (vpLocIsLocal(loc, px, py)) begin
                VPMapping loc_map = w_pending_load_vp_map;
                rd_w = (loc_map.kind == LOC_OFFCHIP);
            end
        end
        rg_oc_rd_want_snap <= rd_w || neighbor_read_credit_wanted
            || (rg_accum_owner_state == ACCUM_OWNER_READ && rg_owner_mapping.kind == LOC_OFFCHIP);
    endrule

    // Split from the read snapshot: this one observes same-cycle data input,
    // which may depend on the reader's final-read publication.
    rule snapshot_oc_wr_credit_wanted (!w_reconfiguring && !w_restoring);
        Bool wr_w = False;
        if (rg_next_free matches tagged Valid .nf_guard
            &&& configured == CONFIGURED
            // Request for queued store data, not an idle off-chip spare. Keep
            // requesting through a burst without waiting for a grant or banking
            // one. Owner RMW and eviction advertise their own demand below.
            &&& w_data_in_msg matches tagged Valid .store_msg
            &&& store_msg.body matches tagged Tag_Data {.store_data, .*, .*}
            &&& store_data matches tagged Tag_Tile .store_tile
            &&& (!isValid(rg_accum_rank) || !rg_accum_filled)) begin
            VPStorageLoc loc = nf_guard;
            Bool is_local = vpLocIsLocal(loc, px, py);
            VPMapping loc_map = is_local ? w_nf_vp_map
                                         : VPMapping { kind: LOC_ONCHIP, set: 0 };
            wr_w = is_local && loc_map.kind == LOC_OFFCHIP
                && !(isValid(rg_accum_rank) && !rg_parallel_active
                     && loc.idx == 0 && rg_accum_reclaim_grace != 0);
        end
        rg_oc_wr_want_snap <= wr_w
            || (rg_evicting && rg_evict_bram_pending)
            || (rg_accum_owner_state == ACCUM_OWNER_WRITE && rg_owner_mapping.kind == LOC_OFFCHIP);
    endrule

    rule small_begin_release (rg_small_ready && rg_data_stream_closed && rg_token_stream_closed
                          && !isValid(rg_token_lookahead_loc) && rg_chained_chunks == 0
                          && !isValid(rg_next_to_dequeue) && !isValid(rg_next_pending_load)
                          && !retire_q.notEmpty && !load_buf.notEmpty
                          && !rg_load_bram_pending[1] && !w_reconfiguring);
        rg_small_ready <= False;
        rg_small_releasing <= True;
        rg_small_release_idx <= 0;
    endrule

    rule small_release (rg_small_releasing && rg_small_count != 0 && !w_reconfiguring);
        match {.vp, .ps} = small_reservations.sub(truncate(pack(rg_small_release_idx)));
        freelist.free_safe(ps);
        vp_freelist.free_safe(vp);
        v2p_write(pack(vp), tagged Invalid);
        mem_nk_head.upd(truncate(pack(ps)), NEXT_PENDING);
        rg_small_count <= rg_small_count - 1;
        rg_small_release_idx <= rg_small_release_idx + 1;
        cnt_sets_freed <= cnt_sets_freed + 1;
        if (rg_small_count == 1) begin
            rg_small_releasing <= False;
            rg_small_requested <= False;
            rg_internal_repeat_max <= rg_small_repeats > 1 ? rg_small_repeats : 0;
        end
    endrule

    // Debug-only stall probe: dump the pending-load state periodically so a
    // silently-wedged read path (GH #2) is visible in the log.
    Reg#(UInt#(32)) rg_stall_probe_ctr <- mkReg(0);
    rule state_probe (configured == CONFIGURED);
        rg_stall_probe_ctr <= rg_stall_probe_ctr + 1;
        if (rg_stall_probe_ctr % 8192 == 8190) begin
            `PMU_L1(("[%0t] PMU[%0d,%0d] STATE_PROBE: lbuf_ne=%0d pend_ack=%0d ackdl_ne=%0d vpfree_ne=%0d vpfl_empty=%0d pf_valid=%0d nf_valid=%0d evicting=%0d pend_load=%0d",
                     $time, px, py, pack(load_buf.notEmpty),
                     pack(retire_q.notEmpty),
                     pack(fifo_pending_ack_dealloc.notEmpty),
                     pack(fifo_pending_vp_free.notEmpty),
                     pack(vp_freelist.is_empty()),
                     pack(isValid(rg_prefetch_free)), pack(isValid(rg_next_free)),
                     pack(rg_evicting), pack(isValid(rg_next_pending_load))));
        end
    endrule
    rule stall_probe (isValid(rg_next_pending_load));
        if (rg_stall_probe_ctr % 8192 == 8191) begin
            VPStorageLoc pl = fromMaybe(?, rg_next_pending_load);
            NextKind pnk = (w_pending_load_vp_map.kind == LOC_ONCHIP)
                ? readNextKind(onAddr(w_pending_load_vp_map.set, pl.idx))
                : NEXT_PENDING;
            `PMU_L1(("[%0t] PMU[%0d,%0d] STALL_PROBE: pend vp=%0d idx=%0d kind=%0d set=%0d nk=%0d oc_active=%0d grant=%0d want=%0d lbuf_nf=%0d lbp=%0d abp=%0d nbp=%0d ebp=%0d",
                     $time, px, py, pl.vp, pl.idx,
                     pack(w_pending_load_vp_map.kind), w_pending_load_vp_map.set,
                     pnk, pack(oc_read_active), pack(oc_rd_grant_w),
                     pack(rg_oc_rd_want_snap), pack(load_buf.notFull),
                     pack(rg_load_bram_pending[1]), pack(rg_accum_bram_pending[1]),
                     pack(rg_nbr_bram_pending[0]), pack(rg_evict_bram_pending)));
        end
    endrule

    // ================================================================
    // CommitIFC interfaces
    // ================================================================
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            ChannelMessage cm_din = unpack(bits);
            w_data_in_msg <= tagged Valid cm_din;
        endmethod
        method Bool accept();
            return w_data_in_accept;
        endmethod
    endinterface

    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            w_token_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept();
            return w_token_in_accept;
        endmethod
    endinterface

    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout();
            Maybe#(ChannelMessageBits) result = tagged Invalid;
            result = w_data_out_msg;
            // Trailing end token: a second beat after the final real message,
            // which is why it can only be presented when there is no real message
            // to present. Ordering is safe because isFinalDataBeat only arms it
            // once that final message has been acked.
            if (!retire_q.notEmpty && !isValid(w_data_out_msg) && rg_data_et_pending[0]
                    && (!rg_shuffle || !rg_token_et_pending[0]))
                result = tagged Valid pack(ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                });
            return result;
        endmethod
        method Action ack();
            ack_data_out.send();
        endmethod
    endinterface

    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout();
            // A store ref becomes visible only after its terminal metadata update
            // has been scheduled. Read-side continuation refs are already registered.
            // do_ack_token_out must use this same store-priority snapshot.
            Maybe#(TokenOut) tok_val = storeTokenVisible()
                ? rg_pending_token_out[0] : tagged Invalid;
            if (!isValid(tok_val))
                tok_val = rg_par_pending_token;
            if (rg_shuffle && isValid(rg_shuffle_index_out))
                return rg_shuffle_index_out;
            else if (tok_val matches tagged Valid .tok) begin
                Ref_Inner ref_bits = zeroExtend(pack(tok.head));
                ChannelMessage tok_cm = ChannelMessage {
                    body: tagged Tag_Data tuple3(
                        tagged Tag_Ref tuple2(ref_bits, True), tok.st, tok.t_st),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                return tagged Valid pack(tok_cm);
            end else if (rg_token_et_pending[0]
                         && token_stream_quiet
                         // A parallel read is driven by a chain of refs. There are
                         // idle gaps between sub-blocks where both ref slots are
                         // temporarily empty, but the matrix is not finished. Do
                         // not let the trailing end token close the one-shot RMU
                         // output handshake during one of those gaps; the next ref
                         // would then be dropped and only the first sub-block would
                         // reach the downstream PMU.
                         && !(rg_parallel_active && rg_par_matrix_buffered)) begin
                // Trailing ref end token. Unlike the data side there is no "final
                // ref" to hang it off, so gate on the token path being quiet --
                // both slots empty AND no accumulator drain still in flight that
                // would emit one more ref after this.
                return tagged Valid pack(ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                });
            end else
                return tagged Invalid;
        endmethod
        method Action ack();
            if (rg_shuffle) pw_shuffle_index_ack.send();
            else ack_token_out.send();
        endmethod
    endinterface

    interface out_req_space = map(toGet, fifo_out_req_space);
    interface out_rsp_space = map(toGet, fifo_out_rsp_space);
    interface out_dealloc   = map(toGet, fifo_out_dealloc);
    interface out_upd       = map(toGet, fifo_out_upd);
    interface out_accum_ack       = map(toGet, fifo_out_accum_ack);
    interface out_req_data  = map(toGet, fifo_out_req_data);

    interface in_req_space = map(toPut, fifo_in_req_space);
    interface in_rsp_space = map(toPut, fifo_in_rsp_space);
    interface in_dealloc   = map(toPut, fifo_in_dealloc);
    interface in_upd       = map(toPut, fifo_in_upd);
    interface in_accum_ack       = map(toPut, fifo_in_accum_ack);
    interface in_req_data  = map(toPut, fifo_in_req_data);

    method Bool has_remote_output();
        Bool pending = noc_out_fifo.notEmpty;
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1)
            pending = pending || fifo_out_req_space[d].notEmpty
                || fifo_out_rsp_space[d].notEmpty || fifo_out_dealloc[d].notEmpty
                || fifo_out_accum_ack[d].notEmpty
                || fifo_out_upd[d].notEmpty || fifo_out_req_data[d].notEmpty;
        return pending;
    endmethod

`ifdef RTL_FREEZE
    interface memory_masters = cons(ext_tile.payload, cons(ext_tile.tags, cons(ext_kind.axi, cons(ext_page.axi, nil))));
    method Bool memory_pending = external_pending;
    method Bool memory_error = external_error || rg_internal_error;
`endif
    interface noc_out = toGet(noc_out_fifo);
    interface noc_in  = toPut(noc_in_fifo);

    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
        rg_spill_origin_x <= x;
        rg_spill_origin_y <= y;
        rg_cross_neighbors <= cross_dirs;
    endmethod

    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority, Maybe#(StopToken) new_accum_rank, UInt#(16) internal_repeat, StopToken repeat_rank_in, Bool repeat_promotes_in, Maybe#(ParallelConfig) parallel_cfg, Bool accum_reduces_t_st_level, Bool token_promotes_t_st_level, Bool passthrough_in) if (rg_small_count == 0 && rg_v2p_inited && rg_ec_inited && !retire_q.notEmpty && !rg_retirement_request_sent && !rg_load_bram_pending[1] && !rg_nbr_bram_pending[0] && !rg_accum_bram_pending[1] && rg_accum_owner_state == ACCUM_OWNER_IDLE && !rg_accum_waiting);
        w_reconfiguring <= True;
        rg_internal_repeat_max <= internal_repeat;
        rg_repeat_rank <= repeat_rank_in;
        rg_repeat_promotes <= repeat_promotes_in;
        rg_accum_reduces_t_st <= accum_reduces_t_st_level;
        rg_token_promotes_t_st <= token_promotes_t_st_level;
        rg_passthrough <= passthrough_in;
        rg_shuffle <= False;
        rg_shuffle_index_offset <= 0;
        // Sentinel rank selects blocking (release-on-end-token) mode.
        if (new_rank matches tagged Valid .rr &&& isReleaseOnEndTokenRank(rr))
            rg_release_on_et <= True;
        else
            rg_release_on_et <= False;
        rg_pt_reading <= False;
        rg_pt_end_stored <= False;
        rg_pt_tail_sent <= False;

        if (parallel_cfg matches tagged Valid .pcfg) begin
            UInt#(16) heads_per_group = pcfg.mode == Linear_To_Blocked
                ? zeroExtend(pcfg.rows_per_mgroup) : zeroExtend(pcfg.n);
            UInt#(16) total_heads = heads_per_group * zeroExtend(pcfg.m);
            if (pcfg.n == 0 || pcfg.m == 0 || pcfg.rows_per_mgroup == 0
                || pcfg.cols_per_chunk == 0 || heads_per_group > fromInteger(valueOf(MAX_PARALLEL_HEADS))
                || total_heads > 128)

`ifdef RTL_FREEZE
                        pw_internal_errors[29].send();
`else
                        $fatal(1, "invalid parallel layout dimensions or head-table capacity");
`endif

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
        rg_all_row_head_count <= 0;
        rg_par_head_in_mgroup <= 0;
        rg_parallel_mgroup_idx <= 0;
        rg_pr_chunk_col <= 0;
        rg_pr_row_in_mgroup <= 0;
        rg_pr_tile_in_chunk <= 0;
        rg_pr_reading <= False;
        rg_pr_read_mgroup_idx <= 0;
        rg_par_matrix_buffered <= False;
        rg_par_new_section <= True;
        rg_par_matrix_et <= 0;
        rg_par_matrix_head_st <= 0;
        // End-token transport state is per-stream; a reconfigure starts a new one.
        rg_data_stream_closed  <= False;
        rg_token_stream_closed <= False;
        rg_et_last_loc         <= tagged Invalid;
        rg_last_stored_loc     <= tagged Invalid;
        rg_last_store_retired[1] <= False;
        rg_release_closed      <= False;
        rg_data_et_pending[0]  <= False;
        rg_token_et_pending[0] <= False;
        rg_last_store_st       <= 0;
        rg_last_store_t_st     <= 0;
        rg_accum_dirty         <= False;
        rg_sect_start_chunk_col <= 0;
        rg_sect_start_mgroup <= 0;

        if (new_rank matches tagged Valid .r) begin
            configured <= CONFIGURED;
            rg_rank <= r;
            rg_priority <= new_evict_priority;
        end else begin
            configured <= NOT_SELECTED;
        end

        rg_accum_rank <= new_accum_rank;
        rg_accum_filled <= False;
        rg_accum_singleton_ready <= False;
        rg_accum_head_index <= 0;
        rg_accum_first_head_index <= 0;
        rg_accum_reducing <= False;
        rg_par_accum_read <= False;

        rg_head <= tagged Invalid;
        rg_last_written <= tagged Invalid;
        rg_next_to_dequeue <= tagged Invalid;
        rg_chained_issue_context <= tagged Invalid;
        rg_chained_chunks <= 0;
        rg_next_pending_load <= tagged Invalid;
        rg_internal_repeat_ctr <= 0;
        rg_loads_initiated <= 0;
        rg_token_lookahead_loc <= tagged Invalid;

        if (rg_next_free matches tagged Valid .loc &&& loc.idx != 0) begin
            rg_next_free <= tagged Invalid;
            rg_current_vp_ref <= tagged Invalid;
        end
        if (rg_prefetch_free matches tagged Valid .pf) begin
            let pf_map = rg_prefetch_free_map;
            if (pf_map.kind == LOC_ONCHIP)
                freelist.free_safe(pf_map.set);
            else
                oc_freelist.free_safe(pf_map.set);
            vp_freelist.free_safe(pf.vp);
            v2p_write(pack(pf.vp), tagged Invalid);
        end
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
        rg_pending_token_out[0] <= tagged Invalid;
        rg_par_pending_token <= tagged Invalid;
    endmethod

    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset) if (configured == CONFIGURED);
        if (logical_rank == 0 || rg_rank < logical_rank || rg_rank == maxBound
            || rg_parallel_active || isValid(rg_accum_rank) || rg_passthrough
            || rg_internal_repeat_max != 0)

`ifdef RTL_FREEZE
                        pw_internal_errors[30].send();
`else
                        $fatal(1, "invalid shuffle configuration");
`endif

        w_reconfiguring <= True;
        if (num_buckets == 0 || num_buckets > 128)

`ifdef RTL_FREEZE
                        pw_internal_errors[31].send();
`else
                        $fatal(1, "invalid shuffle bucket count");
`endif

        rg_shuffle <= True;
        rg_shuffle_logical_rank <= logical_rank;
        rg_shuffle_num_buckets <= num_buckets;
        rg_shuffle_index_offset <= index_offset;
        // Dynamic bucket state returns to empty when its region retires. Do
        // not reset it here: ordinary registers must retain read-before-write
        // ordering between mask acceptance, stores, and bucket retirement.
        if (rg_prefetch_free matches tagged Valid .pf) begin
            let pf_map = rg_prefetch_free_map;
            if (pf_map.kind == LOC_ONCHIP)
                freelist.free_safe(pf_map.set);
            else
                oc_freelist.free_safe(pf_map.set);
            vp_freelist.free_safe(pf.vp);
            v2p_write(pack(pf.vp), tagged Invalid);
        end
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
    endmethod

    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length) if (rg_small_count == 0);
        rg_small_repeats <= repeats;
        rg_small_read_iteration <= 1;
        rg_small_requested <= enabled;
        rg_small_setup <= enabled;
        rg_small_checked <= False;
        rg_small_ready <= False;
        rg_small_releasing <= False;
        rg_small_slots <= truncate(slots);
        rg_small_store_idx <= 0;
        rg_small_length <= length;
        rg_small_sum <= 0;
        rg_small_read_wait <= 0;
        rg_small_release_idx <= 0;
        small_free.clear;
    endmethod

    method Action set_default();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            rg_last_written <= tagged Invalid;
            rg_next_to_dequeue <= tagged Invalid;
            rg_head <= tagged Invalid;
            rg_next_pending_load <= tagged Invalid;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool capacity_pool_active() = rg_small_ready;
    method UInt#(32) capacity_chunks_retired() = (pw_capacity_final_read ? 1 : 0) + (pw_capacity_pool_final_read ? 1 : 0)
        + (pw_capacity_final_loaded ? 1 : 0);
    method Bool capacity_final_read() = pw_capacity_final_read;
    method UInt#(2) capacity_parallel_tiles_read() =
        (pw_capacity_parallel_issue ? 1 : 0) + (pw_capacity_parallel_arrival ? 1 : 0);
    method Bool capacity_matrix_retired() = pw_capacity_matrix_retired;
    method Bool capacity_parallel() = rg_parallel_active;

    method Bool is_active();
        return rg_small_setup || rg_small_releasing || w_data_in_accept || w_token_in_accept || w_data_out_activity || w_token_out_activity || pw_shuffle_index_ack;
    endmethod

    method Action print_stats();
        $display("OWNER_PIPELINE issued=%0d forwarded=%0d", cnt_owner_pipelined, cnt_owner_forwarded);
        $display("ISSUER_WINDOW overlap=%0d", cnt_accum_overlap);
        $display("OFFCHIP_TRANSACTIONS stores=%0d reads=%0d eviction_writes=%0d",
                 cnt_offchip_tiles_written, cnt_offchip_tiles_read, cnt_evicted_tiles_written);
        if (`PMU_PERF_COUNTERS_DISPLAY != 0) begin
            UInt#(16) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
            UInt#(16) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
            $display("+----------------------------------------------------------");
            $display("| PMU [%0d,%0d]  (%0d on-chip sets, %0d off-chip sets, %0d tiles/set)",
                     px, py, valueOf(SETS), valueOf(OFFCHIP_SETS), valueOf(FRAMES_PER_SET));
            $display("+----------------------------------------------------------");
            $display("| Lines written:    %0d  (local: %0d, offchip: %0d, neighbor: %0d)",
                     cnt_lines_written, cnt_local_lines_written, cnt_offchip_lines_written, cnt_neighbor_lines_written);
            $display("| Lines read:       %0d  (local: %0d, offchip: %0d, neighbor: %0d)",
                     cnt_lines_read, cnt_local_lines_read, cnt_offchip_lines_read, cnt_neighbor_lines_read);
            UInt#(16) total_stored = cnt_tiles_stored_onchip + cnt_offchip_tiles_written
                                   + cnt_tiles_sent_neighbor + cnt_tiles_recv_neighbor;
            $display("| Tiles stored:     %0d  (onchip: %0d, offchip: %0d, sent_nbr: %0d, recv_nbr: %0d)",
                     total_stored, cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                     cnt_tiles_sent_neighbor, cnt_tiles_recv_neighbor);
            $display("| Tiles loaded:     %0d", cnt_tiles_loaded);
            $display("| Off-chip tiles:   %0d written, %0d read", cnt_offchip_tiles_written, cnt_offchip_tiles_read);
            $display("| Evictions:        %0d  (evicted tiles: %0d)", cnt_evictions, cnt_evicted_tiles_written);
            $display("| Data out (acks):  %0d", cnt_data_out);
            $display("+--");
            $display("| On-chip sets allocated: %0d   freed: %0d   in-use (now): %0d   peak: %0d / %0d",
                     cnt_sets_allocated, cnt_sets_freed, onchip_in_use,
                     cnt_peak_onchip_sets, valueOf(SETS));
            $display("| Off-chip sets allocated: %0d  freed: %0d   in-use (now): %0d   peak: %0d / %0d",
                     cnt_oc_sets_allocated, cnt_oc_sets_freed + cnt_oc_sets_freed_repoll, offchip_in_use,
                     cnt_peak_offchip_sets, valueOf(OFFCHIP_SETS));
            $display("| Total cycles: %0d", cnt_total_cycles);
            $display("+----------------------------------------------------------");
        end
    endmethod

    method Bool offchip_read_credit_wanted() = rg_oc_rd_want_snap;
    method Bool offchip_write_credit_wanted() = rg_oc_wr_want_snap;

    method Action offchip_read_credit_grant(Bool g);
`ifndef RTL_FREEZE
        oc_rd_grant_w <= g;
`endif
    endmethod
    method Action offchip_write_credit_grant(Bool g);
`ifndef RTL_FREEZE
        oc_wr_grant_w <= g;
`endif
    endmethod

endmodule

endpackage
`else
package BSV_PMU;

import Vector::*;
import Assert::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import Connectable::*;
import CommitIfc::*;
import RegFile::*;
import BRAM::*;
import DirectBRAM2Port::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUFreeList::*;
import VPFreeList::*;
import Configs::*;
import MemoryBackendIfc::*;

`ifdef DAM_RUNTIME_KNOBS
// DAM nodes: DLSM variant from DAM_MEMORY_VARIANT, read once at reset.
// Bit 0: Elasticy-Local (no borrowing, in-node or across seams).
// Bit 1: Elasticy-Distributed (no priority eviction).
import "BDPI" function ActionValue#(Bit#(32)) dam_memory_variant();
`endif

`include "DebugFlags.bsv"

`define PMU_L1(args) if (`DEBUG_PMU_L1 != 0) $display args
`define PMU_L2(args) if (`DEBUG_PMU_L2 != 0) $display args

// Compatibility name for direct PMU test benches.
// Re-export the shared interface so existing BSV_PMU callers can access
// methods through the compatibility alias without an additional import.
export MemoryBackendIfc::*;
export BSV_PMU_IFC, mkBSV_PMU, mkCRegSizedFIFOF;
export HostedPageProgress(..), AccumPending(..), AccumOwnerState(..), PMUStoreControl(..), PMULoadBuffer(..);
export FIFO_CAP, OC_TOTAL_ENTRIES, OC_ADDR_W, ON_TOTAL_ENTRIES, ON_ADDR_W;
export AccumReclaimCycles, AccumReclaimWait, AccumRequesters, AccumWindow, AccumOwnerCapacity, LB_CNT_W;
export firstShuffleBucket, frpsMaxIdx, ocAddr, onAddr, linkUpdatePrevVP, reqDataNotLocal, satSubTileSt, drainTileSt;

typedef MemoryBackendIfc BSV_PMU_IFC;

// A hosted page receives frame stores in order. Track committed payloads
// separately from chain completion: bounded release-on-End reads may finish
// at an interior frame before a successor or EOS store arrives.
typedef struct {
    Maybe#(PMUFrameId) last_committed;
    Bool complete;
} HostedPageProgress deriving (Bits, Eq, FShow);

typedef 2 FIFO_CAP;

typedef TMul#(OFFCHIP_SETS, OFFCHIP_FRPS) OC_TOTAL_ENTRIES;
typedef TLog#(OC_TOTAL_ENTRIES) OC_ADDR_W;

typedef TMul#(SETS, FRAMES_PER_SET) ON_TOTAL_ENTRIES;
typedef TLog#(ON_TOTAL_ENTRIES) ON_ADDR_W;
typedef TLog#(FIFO_PAGE_SLOTS) SharedPageBits;
typedef TLog#(FIFO_MAX_ENTRIES) SharedAddrBits;
typedef UInt#(TAdd#(SharedAddrBits, 1)) SharedSeq;
typedef TMul#(2, TILE_SIZE) RETILE_BUF_SLOTS;
typedef TLog#(RETILE_BUF_SLOTS) RetileSlotBits;
typedef UInt#(RetileSlotBits) RetileSlotIdx;
typedef Bit#(TMul#(TILE_SIZE, SizeOf#(Scalar))) RetileVec;
typedef TLog#(TILE_SIZE) RetileVecIdxBits;
typedef UInt#(RetileVecIdxBits) RetileVecIdx;
// Includes the page-count sentinel after filling every on-chip set.
// A performance preference only: allow two page times plus pipeline startup
// for a prior result to reclaim SRAM, then permit off-chip allocation anyway.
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
typedef enum { ACCUM_OWNER_IDLE, ACCUM_OWNER_LATENCY, ACCUM_OWNER_READ,
               ACCUM_OWNER_RESPONSE, ACCUM_OWNER_WRITE, ACCUM_OWNER_DONE }
    AccumOwnerState deriving (Bits, Eq, FShow);

typedef struct {
    Bool is_accum_fill;
    Bool singleton_accum_term;
    StopToken store_st;
    StopEval stop;
    Bool emit_now;
} PMUStoreControl deriving (Bits, Eq, FShow);

// Share this pure priority encoder across its callers; no state or rule changes.
(* noinline *)
function UInt#(7) firstShuffleBucket(Bit#(128) mask);
    UInt#(7) result = 0;
    for (Integer i = 127; i >= 0; i = i - 1)
        if (mask[i] == 1) result = fromInteger(i);
    return result;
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
    return (a > b) ? a - b : 0;
endfunction

// dfsim buffer.rs materialize_drains: when the token loop promotes a logical
// level, drained tiles at/above the buffer's logical floor (rank - 2) are
// lifted to rank + token_st - 2 (dealloc pass) / rank - 2 (replay pass).
function TileSt drainTileSt(Bool promotes, Bool dealloc, StopToken rank, StopToken token_st, TileSt t_st_in);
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

typedef TAdd#(TLog#(FRAMES_PER_SET), 1) LB_CNT_W;

interface PMULoadBuffer#(type t);
    interface FIFOF#(t) fifo;
    method Bool hasReadSpace;
endinterface

module mkCRegSizedFIFOF(PMULoadBuffer#(t))
    provisos (Bits#(t, tsz));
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

    // An earlier response may enqueue in the same cycle as a new read issues.
    // Allow room for both without depending combinationally on dequeue/ack.
    method Bool hasReadSpace = (cnt < fromInteger(n - 1));

    interface FIFOF fifo;
    method Bool notFull  = (cnt < fromInteger(n));
    method Bool notEmpty = (cnt > 0);

    method t first if (cnt > 0);
        return storage.sub(rHead);
    endmethod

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

// Bypass delivery retains the existing uncontended response latency. Track
// occupancy separately so request admission does not read a FIFO guard that
// must execute before response enqueue, opposite to retire-before-issue.
module mkNeighborReplyBuffer(PMULoadBuffer#(t)) provisos (Bits#(t, tsz));
    FIFOF#(t) queue <- mkSizedBypassFIFOF(2);
    Reg#(UInt#(2)) occupied <- mkReg(0);
    PulseWire enqueued <- mkPulseWire;
    PulseWire dequeued <- mkPulseWire;
    rule account (enqueued || dequeued);
        occupied <= occupied + (enqueued ? 1 : 0) - (dequeued ? 1 : 0);
    endrule
    // An older response may enqueue in this cycle. Leave room for it and
    // the one newly admitted SRAM read even while the link is blocked.
    method Bool hasReadSpace = occupied == 0;
    interface FIFOF fifo;
        method Bool notFull = queue.notFull;
        method Bool notEmpty = queue.notEmpty;
        method t first = queue.first;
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

module mkBSV_PMU#(
        PMUCoord px_local,
        PMUCoord py_local,
        Vector#(NUM_DIRS, Bool) neighbors_local,
        Bit#(4) stage_position)(BSV_PMU_IFC);

    // Config registers: set once before any traffic, so no schedule edges.
    Reg#(PMUCoord) rg_spill_origin_x <- mkConfigReg(0);
    Reg#(PMUCoord) rg_spill_origin_y <- mkConfigReg(0);
    Reg#(Bit#(NUM_DIRS)) rg_cross_neighbors <- mkConfigReg(0);
    PMUCoord px = px_local + rg_spill_origin_x;
    PMUCoord py = py_local + rg_spill_origin_y;
    // Memory-system variants (DAM_MEMORY_VARIANT); both off outside DAM nodes.
    Reg#(Bool) rg_local_only <- mkConfigReg(False);
    Reg#(Bool) rg_no_priority <- mkConfigReg(False);
`ifdef DAM_RUNTIME_KNOBS
    Reg#(Bool) rg_variant_read <- mkReg(False);
    rule read_memory_variant (!rg_variant_read);
        let v <- dam_memory_variant;
        rg_local_only <= v[0] == 1;
        rg_no_priority <= v[1] == 1;
        rg_variant_read <= True;
    endrule
`endif
    Vector#(NUM_DIRS, Bool) neighbors = rg_local_only ? replicate(False)
        : unpack(pack(neighbors_local) | rg_cross_neighbors);

    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(UInt#(16)) rg_small_repeats <- mkReg(1);
    Reg#(UInt#(16)) rg_small_read_iteration <- mkConfigReg(1);
    Reg#(Bool) rg_small_requested <- mkReg(False);
    Reg#(Bool) rg_small_setup <- mkReg(False);
    Reg#(Bool) rg_small_checked <- mkReg(False);
    Reg#(Bool) rg_small_ready <- mkReg(False);
    Reg#(Bool) rg_small_releasing <- mkReg(False);
    Reg#(PMUSetCount) rg_small_slots <- mkReg(0);
    Reg#(PMUSetCount) rg_small_count <- mkReg(0);
    Reg#(PMUSetId) rg_small_release_idx <- mkReg(0);
    Reg#(PMUFrameId) rg_small_store_idx <- mkReg(0);
    Reg#(UInt#(16)) rg_small_length <- mkReg(2);
    Reg#(Tile) rg_small_sum <- mkReg(0);
    Reg#(UInt#(2)) rg_small_read_wait <- mkReg(0);
    FIFOF#(VPStorageLoc) small_free <- mkSizedFIFOF(valueOf(SETS));
    RegFile#(Bit#(SETS_LOG), Tuple2#(VirtualPointer, PMUSetId)) small_reservations <- mkRegFileFull;


    Reg#(Maybe#(VPStorageLoc)) rg_last_written         <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(PMUReadReq))   rg_next_to_dequeue      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_pending_load    <- mkConfigReg(tagged Invalid);
    // Issuing may cross several short chunks before their last beats retire.
    // Keep the newest issue context separate from the retirement cursor, and
    // count every crossed boundary (a Boolean loses crossings under backpressure).
    Reg#(Maybe#(PMUReadReq)) rg_chained_issue_context <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(8)) rg_chained_chunks <- mkConfigReg(0);
    PulseWire pw_chunk_chained <- mkPulseWire;
    PulseWire pw_chained_chunk_retired <- mkPulseWire;
    // Page whose read phase8 last issued. On-chip local reads self-chain across
    // pages (phase8 follows mem_np itself), so by the time do_ack sees the last
    // frame the successor is already on its way; re-arming it there would request
    // the same page twice. Plain Reg on purpose: a CReg/wire here would order
    // do_ack against phase8 in both directions and BSC would drop a rule.
    Reg#(Maybe#(VPStorageLoc)) rg_last_issued_page     <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_neighbor_load   <- mkConfigReg(tagged Invalid);
    Reg#(Bit#(TLog#(NUM_DIRS))) rg_neighbor_load_dir    <- mkConfigReg(0);
    Reg#(Maybe#(VPStorageLoc)) rg_oc_nbr_loc           <- mkConfigReg(tagged Invalid);
    Reg#(PMUCoord)              rg_oc_nbr_ox            <- mkConfigReg(0);
    Reg#(PMUCoord)              rg_oc_nbr_oy            <- mkConfigReg(0);
    Reg#(Bool) rg_oc_nbr_discard_successor <- mkReg(False);
    // Backpressure parks retain paid admission. An unresolved metadata read
    // consumes a physical attempt and must acquire fresh credit before retry.
    Reg#(Bool) rg_oc_nbr_retry_credit <- mkReg(False);
    Reg#(Maybe#(TokenOut))      rg_pending_token_out[2] <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(TokenOut))      rg_par_pending_token    <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_next_free            <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPStorageLoc)) rg_prefetch_free        <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPReference))  rg_prefetch_vp_ref      <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(VPReference))  rg_head                 <- mkConfigReg(tagged Invalid);
    Reg#(Bool)                  rg_space_req_in_flight  <- mkConfigReg(False);

    Reg#(Maybe#(VPReference))  rg_current_vp_ref       <- mkConfigReg(tagged Invalid);

    // Internal repeat: eliminates token round-trip for repeat_count
    Reg#(UInt#(16)) rg_internal_repeat_max <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_internal_repeat_ctr <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_loads_initiated <- mkConfigReg(0);
    Reg#(VPStorageLoc) rg_repeat_base <- mkRegU;
    Reg#(StopToken) rg_repeat_st <- mkConfigReg(0);
    Reg#(Bool) rg_repeat_dealloc <- mkConfigReg(False);
    Reg#(StopToken) rg_repeat_rank <- mkConfigReg(0);
    Reg#(Bool) rg_repeat_promotes <- mkConfigReg(False);

    // t_st (logical tile stop) behavior flags, mirroring dfsim BufferNode
    Reg#(Bool) rg_accum_reduces_t_st <- mkConfigReg(False);
    Reg#(Bool) rg_token_promotes_t_st <- mkConfigReg(False);

    // Passthrough (cut-through streaming) mode. When set, the PMU self-drains stored
    // streams to data_out without an external read token, ignoring stop-token/rank/
    // repeat/parallel/accum transforms; only end-token semantics are preserved.
    // The store side appends every tile to one continuous linked list (no per-chunk
    // emit); the read side self-triggers from rg_head and follows the list. It
    // emits the not-yet-linked tail's payload (a preview) but does not follow or
    // retire the tail until it is linked or rg_pt_end_stored is set. The stream
    // ends once the end token has been stored (rg_pt_end_stored).
    Reg#(Bool) rg_passthrough <- mkConfigReg(False);
    // True once a self-triggered passthrough read is in flight (prevents re-trigger).
    Reg#(Bool) rg_pt_reading <- mkReg(False);
    // True once the end-token tile of the current passthrough stream has been stored,
    // so a NEXT_NONE link marks the real end rather than a still-growing tail.
    Reg#(Bool) rg_pt_end_stored <- mkReg(False);
    // The frame at rg_next_pending_load was the write tail and has been previewed:
    // its payload has been read and emitted, and the reader waits on that frame for
    // its link. The next read of the frame resolves and retires it (pt_resolve).
    // Without the preview, a passthrough on a Scan feedback path deadlocks: its
    // data_in End can only arrive after the tail has gone around the loop (GH #80).
    Reg#(Bool) rg_pt_tail_sent <- mkReg(False);

    // Blocking bufferize (GH issue #8): buffer the whole input stream as ONE
    // chunk and release it only when the data-input end token arrives
    // (bufferize(r=inf)). Selected by the sentinel rank (rank == maxBound,
    // see isReleaseOnEndTokenRank in Configs.bsv); derived in reconfigure.
    // Tiles keep their natural stop levels through the buffer; the rank plays
    // no role in chunking or terminator reconstruction.
    Reg#(Bool) rg_release_on_et <- mkConfigReg(False);

    // ================================================================
    // End-token transport (new ChannelMessageBody)
    // ================================================================
    // The end token is no longer a field on the last data/token beat: it arrives
    // as its own Tag_EndToken message AFTER the last element. So the PMU latches
    // "this input stream has closed" when that beat lands, and re-emits its own
    // standalone Tag_EndToken on each output after that output's final real beat.
    Reg#(Bool) rg_data_stream_closed  <- mkConfigReg(False);
    Reg#(Bool) rg_token_stream_closed <- mkConfigReg(False);
    // Snapshot of rg_last_written taken on the data-side end-token beat, i.e. the
    // location of the final stored tile. The read side needs this to tell the last
    // read of the LAST chunk from the last read of every other chunk: `dealloc`
    // marks both, and the per-tile et bit used to do that narrowing.
    Reg#(Maybe#(VPStorageLoc)) rg_et_last_loc <- mkConfigReg(tagged Invalid);
    // Location of the most recent store, tracked separately from rg_last_written
    // because the emit path clears that one. When a chunk closes in band (max-rank
    // stop token) the trailing end-token beat arrives AFTER rg_last_written has
    // already been invalidated, so snapshotting it there would lose the location
    // and the outgoing end token would never be emitted.
    Reg#(Maybe#(VPStorageLoc)) rg_last_stored_loc <- mkConfigReg(tagged Invalid);
    // A source may close after its final read has already retired. Parallel
    // streams retire only at the full matrix's last repeat, regardless of
    // physical storage order. Clear on every store to avoid stale retirement.
    Reg#(Bool) rg_last_store_retired[2] <- mkCReg(2, False);
    // One-shot pending outgoing end tokens, presented as an extra beat by
    // data_out / token_out once that port's final real message has been acked.
    Reg#(Bool) rg_data_et_pending[2]  <- mkCReg(2, False);
    Reg#(Bool) rg_token_et_pending[2] <- mkCReg(2, False);
    // Release-on-end-token closes its single chunk on EITHER a max-rank stop token
    // (in band, straight out of processStopToken -- with rank == maxBound the
    // natural st >= rank test IS st == maxBound) OR the trailing end token.
    // Latched so a stream carrying both signals releases exactly once.
    Reg#(Bool) rg_release_closed <- mkConfigReg(False);
    // Enough of the last store to close the chunk from the end-token beat, which
    // carries no tile of its own. Release-on-end-token is plain-bufferize only
    // (no accum/parallel/repeat/passthrough -- see Configs.bsv), so only the
    // non-parallel non-accum emit path ever needs this.
    Reg#(StopToken) rg_last_store_st   <- mkConfigReg(0);
    Reg#(TileSt)    rg_last_store_t_st <- mkConfigReg(0);

    // Parallel read/write state
    Reg#(Bool) rg_parallel_active <- mkConfigReg(False);
    Reg#(UInt#(16)) rg_parallel_n <- mkConfigReg(1);
    Reg#(UInt#(16)) rg_parallel_m <- mkConfigReg(1);
    Reg#(UInt#(16)) rg_par_rows_per_mgroup <- mkConfigReg(1);
    Reg#(UInt#(16)) rg_par_cols_per_chunk <- mkConfigReg(1);
    Reg#(Bool) rg_parallel_linear_to_blocked <- mkConfigReg(True);
    Vector#(MAX_PARALLEL_HEADS, Reg#(VPStorageLoc)) vr_all_row_heads <- replicateM(mkConfigReg(unpack(0)));
    Reg#(Bool) rg_shuffle <- mkConfigReg(False);
    Reg#(StopToken) rg_shuffle_logical_rank <- mkConfigReg(0);
    Reg#(ShuffleOffset) rg_shuffle_index_offset <- mkConfigReg(0);
    Reg#(Bit#(128)) rg_shuffle_mask <- mkReg(0);
    Reg#(Bool) rg_shuffle_mask_present <- mkReg(False);
    Reg#(Bool) rg_shuffle_group_open <- mkReg(False);
    Reg#(StopToken) rg_shuffle_index_st <- mkReg(0);
    Reg#(UInt#(8)) rg_shuffle_num_buckets <- mkConfigReg(128);
    Reg#(Maybe#(ChannelMessageBits)) rg_shuffle_index_out <- mkReg(tagged Invalid);
    Reg#(Bool) rg_shuffle_announced <- mkReg(False);
    PulseWire pw_shuffle_index_ack <- mkPulseWire;
    Reg#(Bit#(128)) rg_shuffle_remaining <- mkReg(0);
    Reg#(Bit#(128)) rg_shuffle_valid <- mkReg(0);
    Reg#(UInt#(7)) rg_shuffle_bucket <- mkReg(0);
    Reg#(Bool) rg_shuffle_context <- mkReg(False);
    Reg#(Bool) rg_shuffle_draining <- mkReg(False);
    Reg#(Bool) rg_shuffle_reading <- mkReg(False);
    Reg#(Bool) rg_shuffle_logical_start <- mkReg(True);
    Reg#(Bool) rg_shuffle_segment_start <- mkReg(True);
    Reg#(Bool) rg_shuffle_in_final_tile <- mkReg(False);
    PulseWire pw_shuffle_enter_final <- mkPulseWire;
    PulseWire pw_shuffle_reset_final <- mkPulseWire;
    rule update_shuffle_final_tile;
        if (pw_shuffle_reset_final) rg_shuffle_in_final_tile <= False;
        else if (pw_shuffle_enter_final) rg_shuffle_in_final_tile <= True;
    endrule
    Reg#(VPStorageLoc) rg_shuffle_read_tail <- mkRegU;
    Reg#(VPStorageLoc) rg_shuffle_read_final_tile <- mkRegU;
    Reg#(StopToken) rg_shuffle_out_st <- mkReg(0);
    Reg#(TileSt) rg_shuffle_out_t_st <- mkReg(0);
    Reg#(StopToken) rg_shuffle_region_st <- mkReg(0);
    Reg#(TileSt) rg_shuffle_region_t_st <- mkReg(0);
    Vector#(128, Reg#(VPStorageLoc)) vr_shuffle_tails <- replicateM(mkRegU);
    Vector#(128, Reg#(VPStorageLoc)) vr_shuffle_final_tile <- replicateM(mkRegU);

    // A self-loop token may arrive in the cycle that its final head is stored.
    Wire#(Maybe#(Tuple2#(UInt#(TLog#(MAX_PARALLEL_HEADS)), VPStorageLoc))) w_new_row_head <- mkDWire(tagged Invalid);
    function VPStorageLoc snapshotRowHead(UInt#(TLog#(MAX_PARALLEL_HEADS)) index);
        VPStorageLoc head = vr_all_row_heads[index];
        if (w_new_row_head matches tagged Valid {.written_index, .written_head}
            &&& written_index == index)
            head = written_head;
        return head;
    endfunction
    Reg#(UInt#(16)) rg_all_row_head_count <- mkConfigReg(0);
    Reg#(UInt#(TLog#(TAdd#(MAX_PARALLEL_HEADS, 1)))) rg_par_head_in_mgroup <- mkConfigReg(0);
    Reg#(Vector#(MAX_PARALLEL_HEADS, VPStorageLoc)) rg_parallel_heads <- mkConfigReg(replicate(unpack(0)));
    Reg#(UInt#(16)) rg_parallel_mgroup_idx <- mkConfigReg(0);
    // One matrix (m m-groups) fully stored, awaiting read drain. While set,
    // phase7_store is gated off so input backpressures: this keeps the read's
    // head-table footprint (vr_all_row_heads, 128 entries) and the monotonic read
    // index bounded to a single matrix regardless of total stream length.
    Reg#(Bool) rg_par_matrix_buffered <- mkConfigReg(False);
    // Read state captured at the start of the current repeat SECTION (the unit
    // delimited by st >= rg_repeat_rank). On a section boundary with repeats
    // remaining, the read replays from this snapshot. Snapshotted whenever a new
    // section begins.
    Reg#(Vector#(MAX_PARALLEL_HEADS, VPStorageLoc)) rg_sect_start_heads <- mkConfigReg(replicate(unpack(0)));
    Reg#(UInt#(16)) rg_sect_start_chunk_col <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_sect_start_mgroup <- mkConfigReg(0);
    // True when the next sub-block read begins a fresh repeat section; consumed
    // (and the section-start snapshot taken) when that sub-block is launched.
    Reg#(Bool) rg_par_new_section <- mkConfigReg(True);
    // Latched matrix-boundary metadata for the matrix in flight, captured ONCE at
    // store time from the final m-group's emitted token (phase7_store, when
    // rg_parallel_mgroup_idx+1 >= rg_parallel_m). The store sees the input stream
    // in order, so this token's stop level (se.new_st) carries the matrix's
    // outer-dimension boundary and its et carries the stream end. Sourcing both
    // from the store (rather than the read trigger) makes them immune to every
    // read-side synthetic path that would otherwise drive st/et = 0: matrix-level
    // (rank>=4) replays, m-group self-issue (rank-3 multi-m-group transitions),
    // and chunk self-loops. Re-summed onto / stamped on the matrix terminator of
    // the last repeat. Both reset per matrix when the read drains it.
    Reg#(EndToken) rg_par_matrix_et <- mkConfigReg(0);
    // Reduced outer-dimension stop level for the matrix terminator (se.new_st of
    // the final m-group's store token). outer_boost = max(0, this - eff_rank).
    Reg#(StopToken) rg_par_matrix_head_st <- mkConfigReg(0);

    // Parallel read FSM state
    Reg#(UInt#(16)) rg_pr_chunk_col <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_pr_row_in_mgroup <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_pr_tile_in_chunk <- mkConfigReg(0);
    Reg#(Bool) rg_pr_reading <- mkConfigReg(False);
    Reg#(UInt#(16)) rg_pr_read_mgroup_idx <- mkConfigReg(0);
    Reg#(Vector#(MAX_PARALLEL_HEADS, VPStorageLoc)) rg_pr_saved_heads <- mkConfigReg(replicate(unpack(0)));
    Reg#(Bool) rg_pr_need_row_switch <- mkConfigReg(False);
    Reg#(VPStorageLoc) rg_pr_saved_cursor <- mkConfigReg(unpack(0));
    Reg#(UInt#(16)) rg_pr_saved_tile_in_chunk <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_pr_saved_row_in_mgroup <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_pr_saved_chunk_col <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_pr_saved_mgroup_idx <- mkConfigReg(0);
    Reg#(Bool) rg_pr_saved_reading <- mkConfigReg(False);
    // (The matrix outer-dimension stop level and stream end token are now latched
    // once at store time into rg_par_matrix_head_st / rg_par_matrix_et, so the old
    // read-side per-m-group capture registers are gone.)

    // Token lookahead: accept next token while current stream is being read
    Reg#(Maybe#(VPStorageLoc)) rg_token_lookahead_loc <- mkConfigReg(tagged Invalid);
    Reg#(StopToken) rg_token_lookahead_st <- mkConfigReg(0);
    Reg#(Bool) rg_token_lookahead_dealloc <- mkConfigReg(False);
    // Producers/consumers signal events; only commit_lookahead changes the
    // registered slot. This preserves concurrent acceptance and read issuance.
    Wire#(Maybe#(PMUReadReq)) w_accepted_lookahead <- mkDWire(tagged Invalid);
    PulseWire pw_lookahead_consumed <- mkPulseWireOR;

    Reg#(StopToken) rg_rank  <- mkConfigReg(1);
    Reg#(Maybe#(UInt#(8))) rg_priority <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(StopToken)) rg_accum_rank  <- mkConfigReg(tagged Invalid);
    Reg#(Bool)              rg_accum_filled <- mkConfigReg(False);
    Reg#(Bool) rg_accum_singleton_ready <- mkConfigReg(False);
    // Accumulation follows stored virtual chains. Physical
    // addresses are resolved at issue, never retained across page movement.
    Reg#(VPStorageLoc) rg_accum_cursor <- mkConfigReg(unpack(0));
    Reg#(VPStorageLoc) rg_accum_tail <- mkConfigReg(unpack(0));
    Reg#(AccumReclaimWait) rg_accum_reclaim_grace <- mkReg(0);
    PulseWire pw_accum_result_published <- mkPulseWire;
    Reg#(VPReference) rg_accum_head <- mkConfigReg(unpack(0));
    // Layout heads are already required by the parallel read engine. Traverse
    // virtual links within a head, then select the next layout head; no table
    // proportional to the number of physical SRAM pages is needed.
    Reg#(UInt#(TLog#(MAX_PARALLEL_HEADS))) rg_accum_head_index <- mkConfigReg(0);
    Reg#(UInt#(TLog#(MAX_PARALLEL_HEADS))) rg_accum_first_head_index <- mkConfigReg(0);
    Reg#(Bool)              rg_accum_reducing <- mkConfigReg(False);
    // True while RMW'd partial results sit below the drain threshold with no drain
    // yet. The trailing end token flushes them (force_drain_accum_on_close); the
    // old code detected this from an et bit on the triggering tile.
    Reg#(Bool)              rg_accum_dirty <- mkConfigReg(False);
    // After a parallel-accum drain the reduced matrix lives across all m m-groups
    // in vr_all_row_heads. The fill suppresses per-m-group store tokens (it would
    // need m token slots, but only ~2 exist), so the read cannot lean on the
    // store to advance m-groups. Instead the drain emits ONE trigger token and
    // this flag tells do_ack to self-issue the next m-group head (same path as a
    // rank-4 replay) until the matrix is fully drained. Generalizes accum+B2L to
    // arbitrary m.
    Reg#(Bool)              rg_par_accum_read <- mkConfigReg(False);

    // On-chip tile data: BRAM (1-cycle read latency)
    BRAM_Configure bram_cfg = defaultValue;
    bram_cfg.memorySize = valueOf(ON_TOTAL_ENTRIES);
    bram_cfg.latency    = 1;
    BRAM2Port#(Bit#(ON_ADDR_W), Bit#(SizeOf#(PMUTaggedTile))) mem_bram <- mkBRAM2Server(bram_cfg);

    staticAssert(valueOf(FIFO_PAGE_SLOTS) == 2 ** valueOf(SharedPageBits),
        "PMU_FIFO_PAGE_SLOTS must be a power of two");
    staticAssert(valueOf(FIFO_PAGE_SLOTS) >= valueOf(SETS),
        "PMU_FIFO_PAGE_SLOTS must cover local SRAM");

    // IO double buffering uses this SAME mem_bram, never a second payload RAM.
    // A and B occupy consecutive intervals of a circular frame space. The
    // extra wrap bit distinguishes full from empty. Only get_tile returns a
    // frame: a stalled response cannot be overwritten by the new producer.
    Reg#(Bool) shared_closed <- mkReg(True);
    Reg#(SharedSeq) shared_write <- mkReg(0);
    Reg#(SharedSeq) shared_reserved <- mkReg(0);
    PulseWire fifo_reserve_frame <- mkPulseWire;
    rule advance_fifo_reservation (fifo_reserve_frame);
        shared_reserved<=shared_reserved+1;
    endrule
    Reg#(Bool) fifo_reservations <- mkReg(False);
    Wire#(Bool) fifo_reservation_demand <- mkDWire(False);
    Reg#(Maybe#(GlobalPortID)) fifo_input_owner <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) fifo_output_owner <- mkReg(tagged Invalid);
    Reg#(Bool) fifo_replay <- mkReg(False);
    PulseWire fifo_output_ack <- mkPulseWire;
    Reg#(SharedSeq) shared_issue <- mkReg(0);
    Reg#(SharedSeq) shared_release[2] <- mkCReg(2, 0);
    FIFOF#(SharedSeq) shared_ends <- mkUGSizedFIFOF(valueOf(MAX_STREAM_IDS_PER_TYPE));
    // Reserve a response slot BEFORE issuing a ring read. A full BRAM
    // response adapter also blocks legacy writes on port A; allowing more
    // requests than response slots deadlocks ring -> linked replay when its
    // consumer is waiting to write the next tile through that same port.
    // Four shallow pipeline registers cover the read/capture/get latency.
    // They do not increase admitted SRAM capacity: get_tile alone releases
    // a frame, and the physical shared_write/shared_release bound is unchanged.
    Integer sharedReadSlots = 4;
    FIFOF#(PMUTaggedTile) shared_response <- mkSizedFIFOF(sharedReadSlots);
    Reg#(SharedSeq) shared_captured <- mkReg(0);
    Reg#(UInt#(32)) shared_live <- mkReg(0);
    PulseWire shared_allocated <- mkPulseWire;
    PulseWire shared_freed <- mkPulseWire;
    rule shared_account;
        shared_live <= shared_live + (shared_allocated ? 1 : 0) - (shared_freed ? 1 : 0);
    endrule

    PMUFreeList#(SETS) freelist <- mkPMUOnChipFreeList;
    // Logical ring pages lease physical sets from the same allocator as linked
    // data and remote spill. Never assume an address is free across modes.
    RegFile#(Bit#(SharedPageBits), PMUSetId) shared_pages <- mkRegFileFull;
    Reg#(Bit#(FIFO_PAGE_SLOTS)) shared_mapped <- mkReg(0);
    Reg#(Bit#(SharedPageBits)) shared_sweep <- mkReg(0);
    function Bit#(SharedPageBits) pageOf(SharedSeq cursor);
        return truncate(pack(cursor / fromInteger(valueOf(FRAMES_PER_SET))));
    endfunction
    RegFile#(Bit#(SharedPageBits), VPReference) shared_remote_pages <- mkRegFileFull;
    Reg#(Bit#(FIFO_PAGE_SLOTS)) shared_remote <- mkReg(0);
    Reg#(Bool) shared_alloc_remote <- mkReg(False);
    Reg#(Bit#(SharedPageBits)) shared_alloc_page <- mkReg(0);
    Reg#(Bit#(2)) shared_alloc_dir <- mkReg(0);
    FIFOF#(VPStorageLoc) shared_expected <- mkSizedFIFOF(sharedReadSlots);
    function VPStorageLoc sharedRemoteAddress(SharedSeq cursor);
        return vpRefToLoc(shared_remote_pages.sub(pageOf(cursor)),
            truncate(cursor % fromInteger(valueOf(FRAMES_PER_SET))));
    endfunction
    function Bit#(ON_ADDR_W) sharedAddress(SharedSeq cursor);
        PMUFrameId offset = truncate(cursor % fromInteger(valueOf(FRAMES_PER_SET)));
        return onAddr(shared_pages.sub(pageOf(cursor)), offset);
    endfunction
    Bit#(SharedPageBits) write_page = pageOf(shared_write);
    SharedSeq allocation_cursor = shared_reserved;
    Bit#(SharedPageBits) reservation_page = pageOf(allocation_cursor);
    Bit#(SharedPageBits) ahead_page = reservation_page + 1;
    // Cover the registered six-cycle credit round trip plus the reservation
    // bridge across an eight-frame page boundary. These are leases on the
    // existing SRAM, not additional payload storage.
    Bit#(SharedPageBits) ahead_page2 = reservation_page + 2;
    Bit#(SharedPageBits) reserve_page = shared_mapped[reservation_page] == 0 ? reservation_page
        : (shared_mapped[ahead_page] == 0 ? ahead_page : ahead_page2);
    // A linked small-pool setup has checked capacity for its whole reservation.
    // Wait until that bounded transaction has finished before leasing FIFO sets.
    rule reserve_shared_page ((!shared_closed || fifo_reservation_demand) && !rg_small_setup
                              && !shared_alloc_remote && shared_mapped[reserve_page] == 0 && !freelist.is_empty);
        let phys <- freelist.alloc;
        if (phys matches tagged Valid .set_id) begin
            shared_pages.upd(reserve_page,set_id);
            Bit#(FIFO_PAGE_SLOTS) mapping = shared_mapped;
            mapping[reserve_page] = 1;
            shared_mapped <= mapping;
        end
    endrule
    rule advance_shared_sweep (shared_mapped != 0);
        shared_sweep <= shared_sweep + 1;
    endrule
    // Complete pages at the read frontier can be returned immediately. The
    // background sweep remains responsible for partial tails and unused leases;
    // its size must not determine the refill latency of a long running FIFO.
    function Bool sharedPageReclaimable(Bit#(SharedPageBits) page);
        Bit#(SharedAddrBits) start=zeroExtend(page)*fromInteger(valueOf(FRAMES_PER_SET));
        Bit#(SharedAddrBits) distance=start-truncate(pack(shared_release[0]));
        Bool live=allocation_cursor!=shared_release[0] &&
            (page==pageOf(shared_release[0]) ||
             zeroExtend(unpack(distance))<allocation_cursor-shared_release[0]);
        return shared_mapped[page]==1 && !live &&
            ((shared_closed && !fifo_reservation_demand) ||
             (page!=reservation_page &&
              ((page!=ahead_page && page!=ahead_page2) ||
               (shared_mapped[reservation_page]==0 && freelist.is_empty))));
    endfunction
    Bit#(SharedPageBits) completed_page=pageOf(shared_release[0])-1;
    Bit#(SharedPageBits) reclaim_page=sharedPageReclaimable(completed_page)
        ? completed_page : shared_sweep;
    // Use the beginning-of-cycle release frontier. Reading the bypassed
    // frontier would order read after output ack, but write before that ack
    // and read before write: a scheduling cycle that halves dual-port throughput.
    rule shared_read (shared_remote[pageOf(shared_issue)]==0 && !shared_expected.notEmpty
        && shared_issue != shared_write
        && shared_issue - shared_release[0] < fromInteger(sharedReadSlots)
        && (!shared_ends.notEmpty || shared_issue != shared_ends.first));
        // Legacy reads return on B. Use A for ring reads and B for ring writes
        // so neither client can consume the other's synchronous response.
        mem_bram.portA.request.put(BRAMRequest {write: False,
            responseOnWrite: False, address: sharedAddress(shared_issue), datain: ?});
        shared_issue <= shared_issue + 1;
    endrule
    rule shared_capture (!shared_expected.notEmpty && shared_captured != shared_issue);
        let raw <- mem_bram.portA.response.get;
        shared_response.enq(unpack(raw));
        shared_captured <= shared_captured + 1;
    endrule

`ifdef IO_ASYNC_DIAGNOSTICS
    Reg#(Maybe#(Bit#(TAdd#(FIFO_PAGE_SLOTS, 256)))) diag_previous_sram <- mkReg(tagged Invalid);
    rule diagnostic_sram_state (freelist.initialized);
        Bit#(TAdd#(FIFO_PAGE_SLOTS, 256)) state=zeroExtend(pack(tuple8(shared_write,shared_issue,shared_release[0],shared_mapped,
            freelist.num_free,freelist.capacity,rg_small_setup,shared_closed)));
        if(diag_previous_sram != tagged Valid state) begin
            let t <- $time;
            $display("ASYNC_SRAM cc=%0d x=%0d y=%0d write=%0d issue=%0d released=%0d mapped=%h free_sets=%0d sets=%0d setup=%0d closed=%0d",
                t/10,px,py,shared_write,shared_issue,shared_release[0],shared_mapped,
                freelist.num_free,freelist.capacity,pack(rg_small_setup),pack(shared_closed));
            diag_previous_sram <= tagged Valid state;
        end
    endrule
`endif
`ifdef IO_ASYNC_DIAGNOSTICS
    // Report page ownership separately from FIFO payload occupancy. In
    // particular, an active linked/accumulation context may reserve pages
    // while a later FIFO descriptor uses the remaining SRAM. No reserved
    // page is asserted to contain live payload merely because it is leased.
    Reg#(Maybe#(Bit#(256))) diag_previous_alloc <- mkReg(tagged Invalid);
    rule diagnostic_allocator_state (freelist.initialized);
        UInt#(16) nextIndex=0;
        if(rg_next_free matches tagged Valid .nf) nextIndex=zeroExtend(nf.idx);
        Bit#(256) state=zeroExtend(pack(tuple2(
            tuple8(configured,rg_small_requested,rg_small_ready,rg_small_releasing,
                rg_small_count,rg_small_slots,rg_small_length,rg_small_store_idx),
            tuple3(isValid(rg_next_free),nextIndex,isValid(rg_prefetch_free)))));
        if(diag_previous_alloc != tagged Valid state) begin
            let t <- $time;
            $display("ASYNC_ALLOC cc=%0d x=%0d y=%0d configured=%0d small_requested=%0d small_ready=%0d small_releasing=%0d small_reserved_sets=%0d small_target_sets=%0d small_length=%0d small_store_index=%0d next_reserved=%0d next_index=%0d prefetch_reserved=%0d",
                t/10,px,py,pack(configured),pack(rg_small_requested),pack(rg_small_ready),pack(rg_small_releasing),
                rg_small_count,rg_small_slots,rg_small_length,rg_small_store_idx,
                pack(isValid(rg_next_free)),nextIndex,pack(isValid(rg_prefetch_free)));
            diag_previous_alloc <= tagged Valid state;
        end
    endrule
`endif
    // On-chip metadata: RegFile (combinational reads)
    // Freeing a page clears its first link. Keep first-frame links in a
    // separate bank so that clear can overlap stores to other frame links.
    // The body bank retains the address width; its first-frame slots are unused.
    RegFile#(Bit#(SETS_LOG), NextKind) mem_nk_head <- mkRegFileFull;
    RegFile#(Bit#(ON_ADDR_W), NextKind) mem_nk_body <- mkRegFileFull;

    // A newly leased page must not expose a previous occupant's tail link.
    // Keep invalidation separate from the link-memory write port: granting a
    // page can then overlap publication of another page's predecessor link.
    Reg#(Bit#(SETS)) rg_hosted_tail_pending <- mkReg(0);
    Wire#(Bit#(SETS)) w_invalidate_hosted_tail <- mkDWire(0);
    Wire#(Bit#(SETS)) w_publish_hosted_tail <- mkDWire(0);

    rule update_hosted_tail_pending;
        rg_hosted_tail_pending <= (rg_hosted_tail_pending & ~w_publish_hosted_tail)
                                 | w_invalidate_hosted_tail;
    endrule

    function Bool isHeadLink(Bit#(ON_ADDR_W) addr);
        return addr % fromInteger(valueOf(FRAMES_PER_SET)) == 0;
    endfunction
    function Bit#(SETS_LOG) headLinkIndex(Bit#(ON_ADDR_W) addr);
        return truncate(addr >> valueOf(TLog#(FRAMES_PER_SET)));
    endfunction
    function NextKind readNextKind(Bit#(ON_ADDR_W) addr);
        Bool pending_tail = addr % fromInteger(valueOf(FRAMES_PER_SET))
                                == fromInteger(valueOf(FRAMES_PER_SET) - 1)
                            && rg_hosted_tail_pending[headLinkIndex(addr)] == 1;
        return pending_tail ? NEXT_PENDING
            : isHeadLink(addr) ? mem_nk_head.sub(headLinkIndex(addr))
                              : mem_nk_body.sub(addr);
    endfunction
    function Action writeNextKind(Bit#(ON_ADDR_W) addr, NextKind kind);
        action
            if (addr % fromInteger(valueOf(FRAMES_PER_SET))
                    == fromInteger(valueOf(FRAMES_PER_SET) - 1))
                w_publish_hosted_tail <= 1 << headLinkIndex(addr);
            (* split *)
            if (isHeadLink(addr))
                mem_nk_head.upd(headLinkIndex(addr), kind);
            else
                mem_nk_body.upd(addr, kind);
        endaction
    endfunction
    RegFile#(Bit#(TLog#(SETS)), VPReference)  mem_np   <- mkRegFileFull;
    // Payloads and NEXT_SET updates travel on independent networks. A link
    // may arrive before its predecessor's terminal store, which publishes
    // NEXT_NONE. Hold the update until that store has committed (issue #72).
    // Reset on each local page grant, including reuse of a physical set.
    RegFile#(Bit#(SETS_LOG), HostedPageProgress) hosted_page_progress <- mkRegFileFull;
    // OC physical pages have their own commit frontier. The SRAM page may be
    // recycled after migration, so its progress cannot validate an OC read.
    // Clear every OC allocation; publish a hosted frontier with the OC mapping.
    RegFile#(Bit#(TLog#(OFFCHIP_SETS)), Maybe#(PMUFrameId))
        offchip_hosted_last_committed <- mkRegFileFull;


    // Off-chip storage: all BRAM
    BRAM_Configure oc_bram_cfg = defaultValue;
    oc_bram_cfg.memorySize = valueOf(OC_TOTAL_ENTRIES);
    BRAM2Port#(Bit#(OC_ADDR_W), PMUTaggedTile) oc_bram <- mkBRAM2Server(oc_bram_cfg);
    // Ground-truth off-chip traffic: every data access to the modeled off-chip
    // memory, one pulse per request site (reads use port B, writes port A).
    PulseWire pw_oc_rd_accum <- mkPulseWire;
    PulseWire pw_oc_rd_load <- mkPulseWire;
    PulseWire pw_oc_wr_store <- mkPulseWire;
    PulseWire pw_oc_wr_accum <- mkPulseWire;
    PulseWire pw_oc_wr_evict <- mkPulseWire;
    Reg#(UInt#(64)) cnt_oc_bram_reads <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_bram_writes <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_rd_grants <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_wr_grants <- mkReg(0);

    BRAM_Configure oc_nk_cfg = defaultValue;
    oc_nk_cfg.memorySize = valueOf(OC_TOTAL_ENTRIES);
    oc_nk_cfg.latency = 1;
    BRAM2Port#(Bit#(OC_ADDR_W), NextKind) oc_nk_bram <- mkBRAM2Server(oc_nk_cfg);

    BRAM_Configure oc_np_cfg = defaultValue;
    oc_np_cfg.memorySize = valueOf(OFFCHIP_SETS);
    oc_np_cfg.latency = 1;
    BRAM2Port#(Bit#(TLog#(OFFCHIP_SETS)), VPReference) oc_np_bram <- mkBRAM2Server(oc_np_cfg);
    PMUFreeList#(OFFCHIP_SETS) oc_freelist <- mkPMUOffChipFreeList;

    // VP layer: 3 shadow RegFiles (store+eviction, load+neighbor, link+dealloc)
    RegFile#(Bit#(VP_SZ), Maybe#(VPMapping)) v2p_A <- mkRegFileFull;
    RegFile#(Bit#(VP_SZ), Maybe#(VPMapping)) v2p_B <- mkRegFileFull;
    RegFile#(Bit#(VP_SZ), Maybe#(VPMapping)) v2p_C <- mkRegFileFull;

    // Cached v2p results to reduce read ports
    Reg#(VPMapping) rg_oc_nbr_cached_map     <- mkRegU;
    Reg#(UInt#(8)) rg_nbr_frames_left <- mkReg(0);
    Reg#(UInt#(8)) rg_oc_nbr_frames_left <- mkReg(0);
    Reg#(VPMapping) rg_nbr_saved_map          <- mkRegU;
    Reg#(VPMapping) rg_prefetch_free_map      <- mkReg(unpack(0));

    Reg#(Bool) rg_v2p_inited <- mkReg(False);
    Reg#(Bit#(VP_SZ)) rg_v2p_init_idx <- mkReg(0);

    Reg#(Bool) rg_ec_inited <- mkReg(False);
    Reg#(Bit#(SETS_LOG)) rg_ec_init_idx <- mkReg(0);

    VPFreeListIfc#(TOTAL_VP_SPACE) vp_freelist <- mkPMUVPFreeList;

    Wire#(Maybe#(Tuple2#(Bit#(VP_SZ), Maybe#(VPMapping)))) w_v2p_write_req <- mkDWire(tagged Invalid);

    function Action v2p_write(Bit#(VP_SZ) addr, Maybe#(VPMapping) val);
        action
            w_v2p_write_req <= tagged Valid tuple2(addr, val);
        endaction
    endfunction

    // Eviction tracking: single RegFile (merged ec_A/ec_B)
    RegFile#(Bit#(SETS_LOG), EvictListEntry) ec_A <- mkRegFileFull;
    // EC contents outlive a physical lease. Accumulator fill pages, unused
    // offers and passthrough pages never join a list: their retirement must
    // not unlink metadata left by an earlier owner of the same SRAM set.
    RegFile#(Bit#(SETS_LOG), Maybe#(VirtualPointer)) ec_member <- mkRegFileFull;

    Wire#(Maybe#(Tuple2#(Bit#(SETS_LOG), EvictListEntry))) w_ec_write_req <- mkDWire(tagged Invalid);

    function Bit#(SETS_LOG) ec_idx(PMUSetId s) = truncate(pack(s));

    function Action ec_write(PMUSetId idx, EvictListEntry val);
        action
            w_ec_write_req <= tagged Valid tuple2(ec_idx(idx), val);
        endaction
    endfunction

    function EvictListEntry ec_read_A(PMUSetId idx) = ec_A.sub(ec_idx(idx));
    Vector#(NUM_EVICT_RANKS, Reg#(Maybe#(PMUSetId))) evict_head <- replicateM(mkReg(tagged Invalid));
    FIFOF#(EcPatchBits) fifo_ec_patch <- mkSizedFIFOF(4);
    Reg#(Maybe#(EcPatchBits)) rg_ec_patch_overflow <- mkReg(tagged Invalid);
    FIFOF#(PMUSetId)                            fifo_evict_remove   <- mkSizedFIFOF(2);
    FIFOF#(Tuple3#(PMUSetId, EvictRank, VirtualPointer)) fifo_nbr_evict_insert <- mkSizedFIFOF(2);

    // Eviction state machine
    Reg#(Bool)           rg_evicting       <- mkReg(False);
    Reg#(PMUSetId)       rg_evict_src_set  <- mkReg(0);
    Reg#(PMUSetId)       rg_evict_dst_set  <- mkReg(0);
    Reg#(VirtualPointer) rg_evict_vp       <- mkReg(0);
    Reg#(VirtualPointer) rg_evict_nf_vp    <- mkReg(0);
    Reg#(PMUFrameId)     rg_evict_idx      <- mkReg(0);
    Reg#(UInt#(4))       rg_evict_phase    <- mkReg(0);

    UInt#(4) evict_max_phase = fromInteger(valueOf(FRAMES_PER_SET) - 1);

    // BRAM read pipeline registers -- load path
    Reg#(Bool)                  rg_load_bram_pending[2] <- mkCReg(2, False);
    Reg#(NextKind)              rg_load_saved_nk     <- mkRegU;
    Reg#(Maybe#(VPStorageLoc))  rg_load_saved_nxt    <- mkRegU;
    Reg#(VPStorageLoc)          rg_load_saved_loc    <- mkRegU;
    Reg#(Bool)                  rg_load_saved_dealloc <- mkRegU;
    Reg#(Bool)                  rg_load_saved_next_issued <- mkReg(False);
    Reg#(StopToken)             rg_load_saved_st     <- mkRegU;
    Reg#(Bool)                  rg_load_saved_pt_preview <- mkReg(False);
    Reg#(Bool)                  rg_load_saved_pt_resolve <- mkReg(False);

    // BRAM read pipeline registers -- eviction path
    Reg#(Bool)     rg_evict_bram_pending <- mkReg(False);
    Reg#(NextKind) rg_evict_saved_nk     <- mkRegU;

    // BRAM read pipeline registers -- neighbor load path
    // Retire the old response before admitting its replacement. Saved request
    // registers retain the old metadata for the response rule's reads while
    // the request rule writes the next context at the end of the cycle.
    Reg#(Bool)                  rg_nbr_bram_pending[2] <- mkCReg(2, False);
    Reg#(NextKind)              rg_nbr_saved_nk      <- mkRegU;
    Reg#(VPStorageLoc)          rg_nbr_saved_loc     <- mkRegU;
    Reg#(PMUReqDataMsg)         rg_nbr_saved_msg     <- mkRegU;
    Reg#(Bit#(2))               rg_nbr_saved_dir     <- mkRegU;

    // BRAM read pipeline registers -- accumulation RMW path
    Reg#(Bool)              rg_accum_bram_pending[2] <- mkCReg(2, False);
    Reg#(Bit#(ON_ADDR_W))  rg_accum_bram_addr[2]    <- mkCRegU(2);
    Reg#(Tile)              rg_accum_incoming_tile[2] <- mkCRegU(2);
    Reg#(Maybe#(PMUTaggedTile)) rg_accum_forwarded[2] <- mkCReg(2, tagged Invalid);
    Reg#(StopToken)         rg_accum_saved_st     <- mkRegU;
    Reg#(TileSt)            rg_accum_saved_t_st   <- mkRegU;
    Reg#(EndToken)          rg_accum_saved_et     <- mkRegU;
    Reg#(Bool)              rg_accum_is_drain[2]     <- mkCReg(2, False);

    // Issuer waits and owner execution are independent: reciprocal requests
    // cannot prevent either PMU from serving its peer.
    Reg#(Bit#(2)) rg_accum_issue_slot <- mkReg(0);
    Reg#(Bit#(2)) rg_accum_retire_slot <- mkReg(0);
    Vector#(AccumWindow, Reg#(Maybe#(AccumPending))) vr_accum_pending <- replicateM(mkReg(tagged Invalid));
    // The entries are the occupancy state. A separate late-port count would
    // make End admission depend combinationally on completion retirement.
    Bool rg_accum_waiting = False;
    for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
        rg_accum_waiting = rg_accum_waiting || isValid(vr_accum_pending[i]);
    Vector#(AccumWindow, Reg#(Maybe#(PMUAccumCompletion))) vr_accum_completed <- replicateM(mkReg(tagged Invalid));
    Reg#(Bool) rg_accum_cursor_blocked <- mkReg(False);
    Reg#(UInt#(32)) cnt_accum_overlap <- mkReg(0);
    Reg#(AccumOwnerState) rg_accum_owner_state <- mkReg(ACCUM_OWNER_IDLE);
    Reg#(PMUNocMsg) rg_owner_request <- mkRegU;
    Reg#(VPMapping) rg_owner_mapping <- mkRegU;
    Reg#(PMUTaggedTile) rg_owner_result <- mkRegU;
    Reg#(Maybe#(VPStorageLoc)) rg_owner_next <- mkRegU;
    Reg#(UInt#(8)) rg_owner_latency <- mkReg(0);
    Reg#(Bool) rg_owner_local <- mkReg(False);
    Reg#(Bool) rg_owner_prefer_remote <- mkReg(True);
    Reg#(Bool) rg_owner_yield <- mkReg(False);
    // At most four SRAM operations per burst, then admit ordinary memory work.
    // The next request is explicit and already queued; never predict a link.
    Reg#(UInt#(3)) rg_owner_burst <- mkReg(0);
    Reg#(Maybe#(PMUTaggedTile)) rg_owner_forwarded <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) cnt_owner_pipelined <- mkReg(0);
    Reg#(UInt#(32)) cnt_owner_forwarded <- mkReg(0);
    FIFOF#(PMUNocBits) accum_local_work <- mkFIFOF;
    FIFOF#(PMUNocBits) accum_remote_work <- mkPipelineFIFOF;
    FIFOF#(PMUAccumCompletionBits) accum_local_done <- mkSizedFIFOF(valueOf(AccumWindow));
    FIFOF#(PMUAccumCompletionBits) accum_remote_done <- mkSizedFIFOF(valueOf(AccumOwnerCapacity));

    // Emit cooldown and pending nk_none
    Reg#(Maybe#(Bit#(ON_ADDR_W))) rg_pending_nk_none_on[2] <- mkCReg(2, tagged Invalid);
    Reg#(Maybe#(Bit#(OC_ADDR_W))) rg_pending_nk_none_oc[2] <- mkCReg(2, tagged Invalid);

    // GH #2 (second wedge): a deferred nk-NONE is only safe while its frame
    // is the chain tail. The pending register is normally refreshed by the
    // next store of the SAME kind (on-/off-chip) before it drains, but a
    // cross-kind successor (e.g. next page allocated off-chip because the
    // on-chip quota is full) refreshes only the other register, leaving a
    // stale pending that later drains ON TOP of the successor's NEXT_SET
    // patch and severs the VP chain mid-chunk (reader falls off the end;
    // the chunk's remaining tiles are stored but unreachable). Whenever a
    // NEXT_SET/NEXT_FRAME patch is applied to a frame, cancel any pending
    // NONE aimed at that same frame.
    // (Read and write the same CReg port: the drain rules that use port 0
    // statically conflict with every caller, so port 1's start-of-rule view
    // equals port 0's here, and mixed-port access within one rule is not
    // composable in parallel.)
    function Action cancelPendingNkNoneOn(Bit#(ON_ADDR_W) a) = action
        if (rg_pending_nk_none_on[1] matches tagged Valid .pa &&& pa == a) begin
            rg_pending_nk_none_on[1] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_CANCEL_ON addr=%0d", $time, px, py, a));
        end
    endaction;
    function Action cancelPendingNkNoneOc(Bit#(OC_ADDR_W) a) = action
        if (rg_pending_nk_none_oc[1] matches tagged Valid .pa &&& pa == a) begin
            rg_pending_nk_none_oc[1] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_CANCEL_OC addr=%0d", $time, px, py, a));
        end
    endaction;
    Reg#(Bool) rg_emit_cooldown <- mkConfigReg(False);

    // Asserted the cycle an accumulator writeback (RMW read-modify-write) commits
    // to portA, so a same-cycle accum read is deferred and never sees stale data.
    PulseWire w_accum_wb     <- mkPulseWire;
    Wire#(Maybe#(Tuple2#(Bit#(ON_ADDR_W), PMUTaggedTile))) w_accum_forward
        <- mkDWire(tagged Invalid);

    function Maybe#(PMUTaggedTile) accumForwardedValue(Bit#(ON_ADDR_W) addr);
        if (w_accum_forward matches tagged Valid {.written_addr, .value}
            &&& written_addr == addr)
            return tagged Valid value;
        else
            return tagged Invalid;
    endfunction

    PulseWire w_restoring    <- mkPulseWire;
    Wire#(Bool) w_reconfiguring <- mkDWire(False);

    Reg#(Bool)          oc_read_active   <- mkConfigReg(False);
    Reg#(UInt#(8))      oc_read_lat_rem  <- mkReg(0);

    Reg#(Bool) rg_oc_rd_want_snap <- mkConfigReg(False);
    Reg#(Bool) rg_oc_wr_want_snap <- mkConfigReg(False);

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    // At most one off-chip read (port B) and one write (port A) per cycle.
    // Grants are counted separately: a granted credit need not become an access.
    rule count_offchip_accesses;
        if (pw_oc_rd_accum || pw_oc_rd_load) cnt_oc_bram_reads <= cnt_oc_bram_reads + 1;
        if (pw_oc_wr_store || pw_oc_wr_accum || pw_oc_wr_evict) cnt_oc_bram_writes <= cnt_oc_bram_writes + 1;
        if (oc_rd_grant_w) cnt_oc_rd_grants <= cnt_oc_rd_grants + 1;
        if (oc_wr_grant_w) cnt_oc_wr_grants <= cnt_oc_wr_grants + 1;
`ifdef IO_ASYNC_DIAGNOSTICS
        if (oc_rd_grant_w || pw_oc_rd_load || pw_oc_rd_accum) begin
            let t <- $time;
            $display("ASYNC_PMU_READ cc=%0d x=%0d y=%0d grant=%0d load=%0d accum=%0d",
                t/10,px,py,pack(oc_rd_grant_w),pack(pw_oc_rd_load),pack(pw_oc_rd_accum));
        end
`endif
    endrule

    // =========================================================================
    // 32-slot diagonal-banked fast transpose/retile register file (II=1 streaming)
    // Backed by elastic paged storage: allocates 8-tile pages on-demand from
    // `freelist` (on-chip mem_bram, zero neighbor aliasing) and spills seamlessly
    // to `oc_freelist` (off-chip oc_bram, up to 16,384 tiles) under backpressure.
    // =========================================================================
    Vector#(TILE_SIZE, RegFile#(RetileSlotIdx, RetileVec)) rt_banks <- replicateM(mkRegFileFull);
    Reg#(Maybe#(RetileTransposeConfig)) rg_rt_cfg <- mkConfigReg(tagged Invalid);
    Reg#(RetileSlotIdx) rt_write_slot <- mkReg(0);
    Reg#(RetileSlotIdx) rt_read_slot <- mkReg(0);
    Reg#(UInt#(6)) rt_slots_used[3] <- mkCReg(3, 0);
    Reg#(UInt#(5)) rt_write_row <- mkReg(0);
    Reg#(UInt#(5)) rt_read_row <- mkReg(0);
    Vector#(RETILE_BUF_SLOTS, Reg#(StopToken)) rt_slot_st <- replicateM(mkReg(0));
    Vector#(RETILE_BUF_SLOTS, Reg#(TileSt)) rt_slot_lt <- replicateM(mkReg(0));
    Vector#(RETILE_BUF_SLOTS, Reg#(UInt#(5))) rt_slot_rows <- replicateM(mkReg(0));
    Reg#(Bool) rt_end_seen <- mkConfigReg(False);
    Reg#(Bool) rt_end_sent <- mkReg(False);
    Reg#(GlobalPortID) rt_last_id <- mkConfigReg(unpack(0));
    FIFOF#(ChannelMessage) rt_out_q <- mkPipelineFIFOF;
    Wire#(Maybe#(ChannelMessage)) w_rt_data_in <- mkDWire(tagged Invalid);
    Wire#(Bool) w_rt_data_accept <- mkDWire(False);
    PulseWire rt_output_ack <- mkPulseWire;
    PulseWire rt_reconfiguring <- mkPulseWire;
    Wire#(Bool) w_non_rt_portb_busy <- mkDWire(False);
    Wire#(Bool) w_rt_portb_in_flight <- mkDWire(False);
    Reg#(Bool) rt_oc_rd_want <- mkConfigReg(False);
    Reg#(Bool) rt_oc_wr_want <- mkConfigReg(False);
    Reg#(Bool) rt_input_seen <- mkConfigReg(False);

    // Elastic virtual page table: 2048 pages x 8 tiles/page = 16,384 virtual tiles.
    // Entry: (is_offchip, physical_set_id).
    RegFile#(Bit#(11), Tuple2#(Bool, PMUSetId)) rt_pg_table <- mkRegFileFull;
    Reg#(UInt#(11)) rt_pg_alloc_ptr <- mkReg(0);
    Reg#(UInt#(11)) rt_pg_free_ptr <- mkConfigReg(0);
    Reg#(UInt#(12)) rt_pg_alloc_count[2] <- mkCReg(2, 0);
    Reg#(UInt#(14)) rt_rd_tail_addr[2] <- mkCReg(2, 0);
    FIFOF#(Bool) rt_rd_is_oc <- mkSizedFIFOF(8);

    // Elastic FIFO staging in front of the 32-slot rt_banks for !rt_use_mem_stage
    // (Slot-Mode and 1D-Block-Mode).
    Reg#(UInt#(14)) rt_fifo_wr_ptr <- mkConfigReg(0);
    Reg#(UInt#(14)) rt_fifo_rd_ptr <- mkReg(0);
    Reg#(UInt#(15)) rt_fifo_count[3] <- mkCReg(3, 0);
    Reg#(UInt#(4)) rt_fifo_in_flight[3] <- mkCReg(3, 0);

    // Elastic multi-batch ring staging for 2D modes (rt_use_mem_stage).
    Reg#(UInt#(14)) rt_mem_wr_base <- mkConfigReg(0);
    Reg#(UInt#(15)) rt_mem_used[2] <- mkCReg(2, 0);
    FIFOF#(Tuple4#(UInt#(14), UInt#(12), UInt#(12), UInt#(15))) rt_mem_batch_q <- mkSizedFIFOF(16);
    Reg#(UInt#(12)) rt_mem_cur_tokens <- mkReg(0);
    Reg#(UInt#(12)) rt_mem_cur_hidden <- mkReg(1);
    Reg#(UInt#(12)) rt_mem_wr_t <- mkConfigReg(0);
    Reg#(UInt#(12)) rt_mem_wr_b <- mkReg(0);
    Reg#(UInt#(15)) rt_mem_wr_idx <- mkConfigReg(0);
    Reg#(UInt#(12)) rt_mem_rd_t <- mkReg(0);
    Reg#(UInt#(12)) rt_mem_rd_b <- mkReg(0);
    Reg#(UInt#(6)) rt_mem_in_flight[3] <- mkCReg(3, 0);
    Reg#(UInt#(16)) rt_mem_rep_idx <- mkReg(0);
    Reg#(UInt#(16)) rt_blk_rep_idx <- mkReg(0);
    FIFOF#(Tuple5#(Bool, Bool, Bool, UInt#(12), Bool)) rt_mem_resp_meta <- mkSizedFIFOF(4);
    FIFOF#(UInt#(5)) rt_blk_len_q <- mkSizedFIFOF(4);
    Reg#(Bool) rt_accum_rmw_pend <- mkConfigReg(False);
    Reg#(Bool) rt_accum_rmw_is_oc <- mkReg(False);
    Reg#(Tile) rt_accum_rmw_tile <- mkReg(0);
    Reg#(StopToken) rt_accum_rmw_st <- mkReg(0);
    Reg#(TileSt) rt_accum_rmw_lt <- mkReg(0);

    function RetileVec rtExtractVec(Tile t, UInt#(5) row_idx);
        UInt#(32) shift = zeroExtend(row_idx) * fromInteger(valueOf(TILE_SIZE) * valueOf(SizeOf#(Scalar)));
        return truncate(t >> shift);
    endfunction

    function Tile rtInsertVec(Tile t, UInt#(5) row_idx, RetileVec v);
        UInt#(32) shift = zeroExtend(row_idx) * fromInteger(valueOf(TILE_SIZE) * valueOf(SizeOf#(Scalar)));
        return t | (zeroExtend(v) << shift);
    endfunction

    function Tile rtTransposeTile(Tile t);
        Tile out = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < ts; r = r + 1) begin
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) s = truncate(t >> ((r * ts + c) * sw));
                out = out | (zeroExtend(s) << ((c * ts + r) * sw));
            end
        end
        return out;
    endfunction

    function Bool rtPageReady(UInt#(14) vaddr, UInt#(11) free_p, UInt#(12) alloc_cnt);
        UInt#(11) vpg = unpack(pack(vaddr)[13:3]);
        UInt#(11) pg_dist = vpg - free_p;
        return zeroExtend(pg_dist) < alloc_cnt;
    endfunction

    Bool rt_is_block_mode = False;
    Bool rt_is_accum2d = False;
    Bool rt_is_split2d = False;
    Bool rt_use_mem_stage = False;
    if (rg_rt_cfg matches tagged Valid .rt) begin
        rt_is_block_mode = (rt.mode == Retile_Reblock || rt.mode == Retile_Unblock);
        rt_is_accum2d = (rt.mode == Retile_AccumRows && rt.rank >= 3);
        rt_is_split2d = (rt.mode == Retile_SplitRows && rt.rank == 0 && rt.out_granularity <= 1);
        rt_use_mem_stage = (rt_is_block_mode && rt.rank >= 2) || rt_is_accum2d || rt_is_split2d;
    end

    UInt#(14) rt_cur_wr_vaddr = !rt_use_mem_stage
        ? rt_fifo_wr_ptr
        : (rt_is_accum2d
            ? (rt_mem_wr_base + zeroExtend(rt_mem_wr_t))
            : (rt_mem_wr_base + truncate(rt_mem_wr_idx)));
    UInt#(11) rt_cur_wr_page = unpack(pack(rt_cur_wr_vaddr)[13:3]);
    UInt#(11) rt_wr_page_dist = rt_cur_wr_page - rt_pg_free_ptr;
    Tuple2#(Bool, PMUSetId) rt_wr_pg_entry = rt_pg_table.sub(pack(rt_cur_wr_vaddr)[13:3]);
    Tuple2#(Bool, PMUSetId) rt_fifo_rd_pg_entry = rt_pg_table.sub(pack(rt_fifo_rd_ptr)[13:3]);
    Tuple2#(Bool, PMUSetId) rt_free_pg_entry = rt_pg_table.sub(pack(rt_pg_free_ptr));
    Bool rt_all_drained = rt_end_seen
        && rt_slots_used[2] == 0 && rt_write_row == 0
        && rt_fifo_count[2] == 0 && rt_fifo_in_flight[2] == 0
        && !rt_mem_batch_q.notEmpty && !rt_accum_rmw_pend
        && rt_mem_in_flight[2] == 0 && !rt_mem_resp_meta.notEmpty && !rt_blk_len_q.notEmpty;

    function Tuple2#(Bool, UInt#(14)) rtMemRdInfo(Tuple4#(UInt#(14), UInt#(12), UInt#(12), UInt#(15)) batch_entry, Bool is_unblock);
        match {.base, .n_tok, .b_cnt, .batch_entries} = batch_entry;
        UInt#(16) t16 = zeroExtend(rt_mem_rd_t);
        UInt#(16) b16 = zeroExtend(b_cnt);
        UInt#(16) n16 = zeroExtend(n_tok);
        UInt#(16) o16 = (is_unblock || rt_is_accum2d)
            ? (zeroExtend(rt_mem_rd_b) * n16 + t16)
            : (rt_is_split2d ? t16 : (t16 * b16 + zeroExtend(rt_mem_rd_b)));
        Bool oob = (o16 >= zeroExtend(batch_entries));
        return tuple2(oob, base + truncate(o16));
    endfunction

    Bool rt_data_offered = False;
    if (w_rt_data_in matches tagged Valid .cm_off &&& cm_off.body matches tagged Tag_Data .*)
        rt_data_offered = True;
    Bool rt_end_offered = False;
    if (w_rt_data_in matches tagged Valid .cm_end &&& cm_end.body matches tagged Tag_EndToken)
        rt_end_offered = True;
    Bool rt_page_freeable = rt_pg_alloc_count[0] > 0
        && (rt_pg_free_ptr != unpack(pack(rt_rd_tail_addr[1])[13:3]));

    rule drive_rt_portb_in_flight;
        w_rt_portb_in_flight <= (rt_fifo_in_flight[0] != 0) || (rt_mem_in_flight[0] != 0) || rt_accum_rmw_pend;
    endrule

    // On-demand elastic page allocation: on-chip freelist first, then off-chip oc_freelist.
    // Keeps up to 2 pages pre-allocated ahead of the write frontier for bubble-free II=1.
    // Waits for first data input to avoid leaking pre-allocated pages on unused configs,
    // and yields off-chip spill when an on-chip page is ready to be freed.
    rule rt_alloc_page (!rt_reconfiguring && isValid(rg_rt_cfg) && !rt_end_seen && !rt_end_offered
        && (rt_input_seen || rt_data_offered)
        && rt_pg_alloc_count[0] < 2048
        && (zeroExtend(rt_wr_page_dist) + 2 > rt_pg_alloc_count[0])
        && (!freelist.is_empty() || (!oc_freelist.is_empty() && !(rt_page_freeable && !tpl_1(rt_free_pg_entry)))));
        if (!freelist.is_empty()) begin
            Maybe#(PMUSetId) s <- freelist.alloc();
            if (s matches tagged Valid .sid) begin
                rt_pg_table.upd(pack(rt_pg_alloc_ptr), tuple2(False, sid));
                rt_pg_alloc_ptr <= rt_pg_alloc_ptr + 1;
                rt_pg_alloc_count[0] <= rt_pg_alloc_count[0] + 1;
            end
        end else begin
            Maybe#(PMUSetId) s <- oc_freelist.alloc();
            if (s matches tagged Valid .sid) begin
                rt_pg_table.upd(pack(rt_pg_alloc_ptr), tuple2(True, sid));
                rt_pg_alloc_ptr <= rt_pg_alloc_ptr + 1;
                rt_pg_alloc_count[0] <= rt_pg_alloc_count[0] + 1;
            end
        end
    endrule

    // Free consumed pages immediately back to freelist / oc_freelist during streaming
    // without depending on rt_all_drained (avoids conflicts with streaming writers).
    rule rt_free_page_stream (!rt_reconfiguring && isValid(rg_rt_cfg)
        && rt_pg_alloc_count[1] > 0
        && (rt_pg_free_ptr != unpack(pack(rt_rd_tail_addr[1])[13:3])));
        match {.is_oc, .sid} = rt_free_pg_entry;
        if (!is_oc) freelist.free_safe(sid);
        else oc_freelist.free_safe(sid);
        rt_pg_free_ptr <= rt_pg_free_ptr + 1;
        rt_pg_alloc_count[1] <= rt_pg_alloc_count[1] - 1;
    endrule

    // Free remaining pages once the entire RetileTranspose pipeline has drained at EndToken.
    rule rt_free_page_drain (!rt_reconfiguring && isValid(rg_rt_cfg)
        && rt_pg_alloc_count[1] > 0
        && rt_all_drained
        && (rt_pg_free_ptr == unpack(pack(rt_rd_tail_addr[1])[13:3])));
        match {.is_oc, .sid} = rt_free_pg_entry;
        if (!is_oc) freelist.free_safe(sid);
        else oc_freelist.free_safe(sid);
        rt_pg_free_ptr <= rt_pg_free_ptr + 1;
        rt_pg_alloc_count[1] <= rt_pg_alloc_count[1] - 1;
    endrule

    // Advertise off-chip credit demand when current RetileTranspose write/read targets oc_bram.
    rule rt_drive_oc_wants (!rt_reconfiguring && isValid(rg_rt_cfg));
        Bool wr_oc = False;
        if (w_rt_data_in matches tagged Valid .cm &&& cm.body matches tagged Tag_Data .*) begin
            if (!rt_use_mem_stage) begin
                if (rt_fifo_count[0] < 16384 && rtPageReady(rt_fifo_wr_ptr, rt_pg_free_ptr, rt_pg_alloc_count[0])) begin
                    wr_oc = tpl_1(rt_wr_pg_entry);
                end
            end else if ((!rt_is_accum2d || rt_mem_wr_b == 0) && !rt_accum_rmw_pend && rt_mem_batch_q.notFull && rt_mem_used[0] < 16384) begin
                if (rtPageReady(rt_cur_wr_vaddr, rt_pg_free_ptr, rt_pg_alloc_count[0])) begin
                    wr_oc = tpl_1(rt_wr_pg_entry);
                end
            end
        end
        if (rt_is_accum2d && rt_accum_rmw_pend && rt_accum_rmw_is_oc) wr_oc = True;
        rt_oc_wr_want <= wr_oc;

        Bool rd_oc = False;
        if (!rt_use_mem_stage && !w_non_rt_portb_busy && rt_fifo_count[0] > zeroExtend(rt_fifo_in_flight[0])
            && (rt_slots_used[0] + zeroExtend(rt_fifo_in_flight[0]) + 1 < fromInteger(valueOf(RETILE_BUF_SLOTS)))) begin
            rd_oc = tpl_1(rt_fifo_rd_pg_entry);
        end else if (rt_use_mem_stage && !rt_accum_rmw_pend && !w_non_rt_portb_busy && rt_mem_batch_q.notEmpty
            && (rt_slots_used[0] + rt_mem_in_flight[0] < fromInteger(valueOf(RETILE_BUF_SLOTS)))) begin
            match {.oob, .raddr} = rtMemRdInfo(rt_mem_batch_q.first, rt_is_block_mode && fromMaybe(?, rg_rt_cfg).mode == Retile_Unblock);
            if (!oob) begin
                match {.is_oc, .*} = rt_pg_table.sub(pack(raddr)[13:3]);
                rd_oc = is_oc;
            end
        end
        if (rt_is_accum2d && rt_mem_wr_b > 0 && !rt_accum_rmw_pend && !w_non_rt_portb_busy
            && rt_mem_in_flight[0] == 0 && rt_mem_batch_q.notFull
            &&& w_rt_data_in matches tagged Valid .cm2 &&& cm2.body matches tagged Tag_Data .*) begin
            rd_oc = rd_oc || tpl_1(rt_wr_pg_entry);
        end
        rt_oc_rd_want <= rd_oc;
    endrule

    rule rt_fifo_write (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& !rt_use_mem_stage
        &&& w_rt_data_in matches tagged Valid .cm
        &&& (cm.body matches tagged Tag_EndToken ? True
             : (rt_fifo_count[1] < 16384
                && rtPageReady(rt_fifo_wr_ptr, rt_pg_free_ptr, rt_pg_alloc_count[0])
                && (!tpl_1(rt_wr_pg_entry) || oc_wr_grant_w))));
        if (cm.body matches tagged Tag_Data {.data, .st, .lt} &&& data matches tagged Tag_Tile .in_tile) begin
            match {.is_oc, .sid} = rt_wr_pg_entry;
            PMUFrameId fr = unpack(pack(rt_fifo_wr_ptr)[2:0]);
            PMUTaggedTile ptt = PMUTaggedTile { t: in_tile, st: st, t_st: lt, et: 0 };
            if (!is_oc) begin
                mem_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: onAddr(sid, fr), datain: pack(ptt)
                });
            end else begin
                oc_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: ocAddr(sid, fr), datain: ptt
                });
                pw_oc_wr_store.send();
            end
            rt_fifo_wr_ptr <= rt_fifo_wr_ptr + 1;
            rt_fifo_count[1] <= rt_fifo_count[1] + 1;
            rt_input_seen <= True;
            rt_last_id <= cm.id;
            w_rt_data_accept <= True;
        end else if (cm.body matches tagged Tag_EndToken) begin
            rt_last_id <= cm.id;
            rt_end_seen <= True;
            w_rt_data_accept <= True;
        end
    endrule

    rule rt_write_slot_mode (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& !rt_is_block_mode &&& !rt_is_accum2d &&& !rt_is_split2d
        &&& rt_fifo_in_flight[0] > 0
        &&& rt_slots_used[0] < fromInteger(valueOf(RETILE_BUF_SLOTS)));
        Bool is_oc = rt_rd_is_oc.first;
        rt_rd_is_oc.deq;
        PMUTaggedTile ptt;
        if (!is_oc) begin
            let raw <- mem_bram.portB.response.get();
            ptt = unpack(raw);
        end else begin
            ptt <- oc_bram.portB.response.get();
        end
        rt_fifo_in_flight[0] <= rt_fifo_in_flight[0] - 1;
        rt_fifo_count[0] <= rt_fifo_count[0] - 1;
        rt_rd_tail_addr[0] <= rt_rd_tail_addr[0] + 1;
        UInt#(5) g_in = rt.in_granularity == 0 ? 1 : rt.in_granularity;
        UInt#(5) g_out = rt.out_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
        UInt#(5) slot_cap = (rt.mode == Retile_SplitRows || rt.mode == Retile_SplitCols) ? g_in : g_out;
        Tile src_tile = (rt.mode == Retile_SplitCols) ? rtTransposeTile(ptt.t) : ptt.t;
        for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
            RetileVecIdx k = fromInteger(b) - truncate(rt_write_row) - truncate(rt_write_slot);
            if (zeroExtend(k) < g_in && rt_write_row + zeroExtend(k) < slot_cap)
                rt_banks[b].upd(rt_write_slot, rtExtractVec(src_tile, zeroExtend(k)));
        end
        UInt#(5) next_row = rt_write_row + g_in;
        Bool flush = (next_row >= slot_cap) || (ptt.st >= rt.rank);
        if (flush) begin
            StopToken out_st = (rt.mode == Retile_SplitRows || rt.mode == Retile_SplitCols) ? ptt.st : ((ptt.st >= rt.rank) ? (ptt.st - rt.rank) : 0);
            rt_slot_st[rt_write_slot] <= out_st;
            rt_slot_lt[rt_write_slot] <= ptt.t_st;
            rt_slot_rows[rt_write_slot] <= min(next_row, slot_cap);
            rt_write_slot <= rt_write_slot + 1;
            rt_write_row <= 0;
            rt_slots_used[0] <= rt_slots_used[0] + 1;
        end else begin
            rt_write_row <= next_row;
        end
    endrule

    rule rt_fifo_read_req (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& !rt_use_mem_stage
        &&& !w_non_rt_portb_busy
        &&& rt_fifo_count[1] > zeroExtend(rt_fifo_in_flight[1])
        &&& (rt_slots_used[2] + zeroExtend(rt_fifo_in_flight[1]) + 1 < fromInteger(valueOf(RETILE_BUF_SLOTS)))
        &&& (!tpl_1(rt_fifo_rd_pg_entry) || oc_rd_grant_w));
        match {.is_oc, .sid} = rt_fifo_rd_pg_entry;
        PMUFrameId fr = unpack(pack(rt_fifo_rd_ptr)[2:0]);
        if (!is_oc) begin
            mem_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False,
                address: onAddr(sid, fr), datain: 0
            });
            rt_rd_is_oc.enq(False);
        end else begin
            oc_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False,
                address: ocAddr(sid, fr), datain: ?
            });
            pw_oc_rd_load.send();
            rt_rd_is_oc.enq(True);
        end
        rt_fifo_rd_ptr <= rt_fifo_rd_ptr + 1;
        rt_fifo_in_flight[1] <= rt_fifo_in_flight[1] + 1;
    endrule

    rule rt_fifo_flush_partial (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& !rt_is_block_mode &&& !rt_is_accum2d &&& !rt_is_split2d
        &&& rt_end_seen && rt_fifo_count[1] == 0 && rt_fifo_in_flight[1] == 0
        &&& rt_write_row != 0
        &&& rt_slots_used[0] < fromInteger(valueOf(RETILE_BUF_SLOTS)));
        rt_slot_st[rt_write_slot] <= 0;
        rt_slot_lt[rt_write_slot] <= 0;
        rt_slot_rows[rt_write_slot] <= rt_write_row;
        rt_write_slot <= rt_write_slot + 1;
        rt_write_row <= 0;
        rt_slots_used[0] <= rt_slots_used[0] + 1;
    endrule

    rule rt_read_slot_mode (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& !rt_is_block_mode
        &&& rt_slots_used[1] > 0 && rt_out_q.notFull);
        if (rt.mode == Retile_SplitRows || rt.mode == Retile_SplitCols) begin
            UInt#(5) g_out = rt.out_granularity == 0 ? 1 : rt.out_granularity;
            UInt#(5) total_rows = rt_slot_rows[rt_read_slot];
            Tile out_tile = 0;
            for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
                RetileVec val = rt_banks[b].sub(rt_read_slot);
                RetileVecIdx r = fromInteger(b) - truncate(rt_read_slot);
                if (zeroExtend(r) >= rt_read_row && zeroExtend(r) < total_rows && zeroExtend(r) - rt_read_row < g_out) begin
                    UInt#(5) out_k = zeroExtend(r) - rt_read_row;
                    out_tile = rtInsertVec(out_tile, out_k, val);
                end
            end
            UInt#(5) next_row = rt_read_row + g_out;
            Bool last_slice = (next_row >= total_rows);
            StopToken raw_st = rt_slot_st[rt_read_slot];
            StopToken out_st = (rt.mode == Retile_SplitCols)
                ? (last_slice ? ((raw_st < 2) ? 2 : raw_st) : 2)
                : (last_slice ? raw_st : 0);
            TileSt out_lt = last_slice ? rt_slot_lt[rt_read_slot] : 0;
            rt_out_q.enq(ChannelMessage {
                id: rt_last_id,
                body: tagged Tag_Data tuple3(tagged Tag_Tile out_tile, out_st, out_lt)
            });
            if (last_slice) begin
                rt_read_slot <= rt_read_slot + 1;
                rt_read_row <= 0;
                rt_slots_used[1] <= rt_slots_used[1] - 1;
            end else begin
                rt_read_row <= next_row;
            end
        end else begin
            UInt#(5) rows = rt_slot_rows[rt_read_slot];
            Tile out_tile = 0;
            for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
                RetileVec val = rt_banks[b].sub(rt_read_slot);
                RetileVecIdx r = fromInteger(b) - truncate(rt_read_slot);
                if (zeroExtend(r) < rows)
                    out_tile = rtInsertVec(out_tile, zeroExtend(r), val);
            end
            if (rt.mode == Retile_AccumCols) out_tile = rtTransposeTile(out_tile);
            rt_out_q.enq(ChannelMessage {
                id: rt_last_id,
                body: tagged Tag_Data tuple3(tagged Tag_Tile out_tile, rt_slot_st[rt_read_slot], rt_slot_lt[rt_read_slot])
            });
            rt_read_slot <= rt_read_slot + 1;
            rt_slots_used[1] <= rt_slots_used[1] - 1;
        end
    endrule

    rule rt_write_block_mode (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_is_block_mode &&& !rt_use_mem_stage
        &&& rt_fifo_in_flight[0] > 0
        &&& rt_slots_used[0] < fromInteger(valueOf(RETILE_BUF_SLOTS)));
        Bool is_oc = rt_rd_is_oc.first;
        rt_rd_is_oc.deq;
        PMUTaggedTile ptt;
        if (!is_oc) begin
            let raw <- mem_bram.portB.response.get();
            ptt = unpack(raw);
        end else begin
            ptt <- oc_bram.portB.response.get();
        end
        rt_fifo_in_flight[0] <= rt_fifo_in_flight[0] - 1;
        rt_fifo_count[0] <= rt_fifo_count[0] - 1;
        rt_rd_tail_addr[0] <= rt_rd_tail_addr[0] + 1;
        for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
            RetileVecIdx r = fromInteger(b) - truncate(rt_write_slot);
            rt_banks[b].upd(rt_write_slot, rtExtractVec(ptt.t, zeroExtend(r)));
        end
        rt_slot_st[rt_write_slot] <= ptt.st;
        rt_slot_lt[rt_write_slot] <= ptt.t_st;
        rt_slot_rows[rt_write_slot] <= fromInteger(valueOf(TILE_SIZE));
        rt_write_slot <= rt_write_slot + 1;
        rt_slots_used[0] <= rt_slots_used[0] + 1;
    endrule

    rule rt_mem_write (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_use_mem_stage
        &&& (!rt_is_accum2d || rt_mem_wr_b == 0)
        &&& !rt_accum_rmw_pend
        &&& rt_mem_batch_q.notFull
        &&& rt_mem_used[0] < 16384
        &&& rtPageReady(rt_cur_wr_vaddr, rt_pg_free_ptr, rt_pg_alloc_count[0])
        &&& (!tpl_1(rt_wr_pg_entry) || oc_wr_grant_w)
        &&& w_rt_data_in matches tagged Valid .cm
        &&& cm.body matches tagged Tag_Data {.data, .st, .lt}
        &&& data matches tagged Tag_Tile .in_tile);
        UInt#(5) blk = (rt.block_tiles == 0 || rt.block_tiles > fromInteger(valueOf(TILE_SIZE)))
            ? fromInteger(valueOf(TILE_SIZE)) : rt.block_tiles;
        match {.is_oc, .sid} = rt_wr_pg_entry;
        PMUFrameId fr = unpack(pack(rt_cur_wr_vaddr)[2:0]);
        if (rt_is_accum2d) begin
            UInt#(5) g_in = rt.in_granularity == 0 ? 1 : rt.in_granularity;
            UInt#(5) g_out = rt.out_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
            Tile packed_t = 0;
            for (Integer k = 0; k < valueOf(TILE_SIZE); k = k + 1) begin
                if (fromInteger(k) < g_in && fromInteger(k) < g_out)
                    packed_t = rtInsertVec(packed_t, fromInteger(k), rtExtractVec(in_tile, fromInteger(k)));
            end
            Bool inner_last = (st >= 2);
            Bool batch_last = inner_last && ((g_in >= g_out) || (st >= rt.rank));
            StopToken out_2d_st = (rt.rank == 3)
                ? ((st >= 3) ? (st - 1) : 0)
                : ((st >= rt.rank) ? (st - 1) : ((st >= rt.rank - 1) ? st : 0));
            PMUTaggedTile ptt = PMUTaggedTile { t: packed_t, st: batch_last ? out_2d_st : 0, t_st: batch_last ? lt : 0, et: 0 };
            if (!is_oc) begin
                mem_bram.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: onAddr(sid, fr), datain: pack(ptt) });
            end else begin
                oc_bram.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: ocAddr(sid, fr), datain: ptt });
                pw_oc_wr_store.send();
            end
            rt_mem_used[0] <= rt_mem_used[0] + 1;
            if (inner_last) rt_mem_cur_tokens <= rt_mem_wr_t + 1;
            if (batch_last) begin
                UInt#(15) entries = zeroExtend(rt_mem_wr_t + 1);
                rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, rt_mem_wr_t + 1, 1, entries));
                rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
                rt_mem_wr_t <= 0; rt_mem_wr_b <= 0; rt_mem_wr_idx <= 0;
            end else if (inner_last) begin
                rt_mem_wr_t <= 0; rt_mem_wr_b <= 1;
            end else begin
                rt_mem_wr_t <= rt_mem_wr_t + 1;
            end
        end else begin
            PMUTaggedTile ptt = PMUTaggedTile { t: in_tile, st: st, t_st: lt, et: 0 };
            if (!is_oc) begin
                mem_bram.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: onAddr(sid, fr), datain: pack(ptt) });
            end else begin
                oc_bram.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: ocAddr(sid, fr), datain: ptt });
                pw_oc_wr_store.send();
            end
            rt_mem_used[0] <= rt_mem_used[0] + 1;
            UInt#(5) g_in = rt.in_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.in_granularity;
            Bool inner_last = (st >= 1);
            Bool is_unblock = (rt.mode == Retile_Unblock);
            Bool batch_last = (is_unblock || rt_is_split2d)
                ? (inner_last && (rt_is_split2d || (st >= rt.rank)))
                : (inner_last && ((rt_mem_wr_t + 1 == zeroExtend(blk)) || (st >= rt.rank)));
            if (is_unblock) begin
                if (rt_mem_wr_b == 0 && inner_last) rt_mem_cur_tokens <= rt_mem_wr_t + 1;
                if (batch_last) begin
                    UInt#(15) entries = rt_mem_wr_idx + 1;
                    UInt#(12) n_tok_b = (rt_mem_wr_b == 0) ? (rt_mem_wr_t + 1) : rt_mem_cur_tokens;
                    rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, n_tok_b, rt_mem_wr_b + 1, entries));
                    rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
                    rt_mem_wr_t <= 0; rt_mem_wr_b <= 0; rt_mem_wr_idx <= 0;
                end else if (inner_last) begin
                    rt_mem_wr_t <= 0; rt_mem_wr_b <= rt_mem_wr_b + 1; rt_mem_wr_idx <= rt_mem_wr_idx + 1;
                end else begin
                    rt_mem_wr_t <= rt_mem_wr_t + 1; rt_mem_wr_idx <= rt_mem_wr_idx + 1;
                end
            end else begin
                if (!rt_is_split2d && rt_mem_wr_t == 0 && inner_last) rt_mem_cur_hidden <= rt_mem_wr_b + 1;
                if (batch_last) begin
                    UInt#(15) entries = rt_mem_wr_idx + 1;
                    UInt#(12) b_cnt_b = rt_is_split2d
                        ? zeroExtend(g_in)
                        : ((rt_mem_wr_t == 0) ? (rt_mem_wr_b + 1) : rt_mem_cur_hidden);
                    rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, rt_mem_wr_t + 1, b_cnt_b, entries));
                    rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
                    rt_mem_wr_t <= 0; rt_mem_wr_b <= 0; rt_mem_wr_idx <= 0;
                end else if (inner_last) begin
                    rt_mem_wr_b <= 0; rt_mem_wr_t <= rt_mem_wr_t + 1; rt_mem_wr_idx <= rt_mem_wr_idx + 1;
                end else begin
                    if (rt_is_split2d) rt_mem_wr_t <= rt_mem_wr_t + 1;
                    else rt_mem_wr_b <= rt_mem_wr_b + 1;
                    rt_mem_wr_idx <= rt_mem_wr_idx + 1;
                end
            end
        end
        rt_input_seen <= True;
        rt_last_id <= cm.id;
        w_rt_data_accept <= True;
    endrule

    rule rt_mem_write_end (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_use_mem_stage
        &&& (!rt_is_accum2d || rt_mem_wr_b == 0)
        &&& !rt_accum_rmw_pend
        &&& rt_mem_batch_q.notFull
        &&& w_rt_data_in matches tagged Valid .cm
        &&& cm.body matches tagged Tag_EndToken);
        if (rt_mem_wr_t > 0 || rt_mem_wr_b > 0) begin
            UInt#(5) g_in_end = rt.in_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.in_granularity;
            if (rt_is_accum2d) begin
                UInt#(15) entries = zeroExtend(rt_mem_wr_t);
                rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, rt_mem_wr_t, 1, entries));
                rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
            end else if (rt.mode == Retile_Unblock) begin
                UInt#(15) entries = rt_mem_wr_idx;
                UInt#(12) n_tok_end = (rt_mem_wr_b == 0) ? rt_mem_wr_t : rt_mem_cur_tokens;
                UInt#(12) b_cnt_end = rt_mem_wr_b + (rt_mem_wr_t > 0 ? 1 : 0);
                rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, n_tok_end, b_cnt_end, entries));
                rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
            end else begin
                UInt#(15) entries = rt_mem_wr_idx;
                UInt#(12) b_cnt_end = rt_is_split2d
                    ? zeroExtend(g_in_end)
                    : ((rt_mem_wr_t == 0 && rt_mem_wr_b > 0) ? rt_mem_wr_b : rt_mem_cur_hidden);
                UInt#(12) n_tok_end = rt_mem_wr_t + (rt_mem_wr_b > 0 ? 1 : 0);
                rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, n_tok_end, b_cnt_end, entries));
                rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
            end
            rt_mem_wr_t <= 0; rt_mem_wr_b <= 0; rt_mem_wr_idx <= 0;
        end
        rt_last_id <= cm.id;
        rt_end_seen <= True;
        w_rt_data_accept <= True;
    endrule

    rule rt_accum_rmw_req (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_is_accum2d
        &&& rt_mem_wr_b > 0
        &&& !rt_accum_rmw_pend
        &&& !w_non_rt_portb_busy
        &&& rt_mem_in_flight[0] == 0
        &&& rt_mem_batch_q.notFull
        &&& w_rt_data_in matches tagged Valid .cm
        &&& (cm.body matches tagged Tag_EndToken ? True
             : (!tpl_1(rt_wr_pg_entry) || oc_rd_grant_w)));
        if (cm.body matches tagged Tag_Data {.data, .st, .lt} &&& data matches tagged Tag_Tile .in_tile) begin
            UInt#(14) raddr = rt_mem_wr_base + zeroExtend(rt_mem_wr_t);
            match {.is_oc, .sid} = rt_wr_pg_entry;
            PMUFrameId fr = unpack(pack(raddr)[2:0]);
            if (!is_oc) begin
                mem_bram.portB.request.put(BRAMRequest { write: False, responseOnWrite: False, address: onAddr(sid, fr), datain: 0 });
                rt_accum_rmw_is_oc <= False;
            end else begin
                oc_bram.portB.request.put(BRAMRequest { write: False, responseOnWrite: False, address: ocAddr(sid, fr), datain: ? });
                pw_oc_rd_load.send();
                rt_accum_rmw_is_oc <= True;
            end
            rt_accum_rmw_tile <= in_tile; rt_accum_rmw_st <= st; rt_accum_rmw_lt <= lt;
            rt_accum_rmw_pend <= True;
            rt_last_id <= cm.id; w_rt_data_accept <= True;
        end else if (cm.body matches tagged Tag_EndToken) begin
            UInt#(15) entries = zeroExtend(rt_mem_cur_tokens);
            rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, rt_mem_cur_tokens, 1, entries));
            rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
            rt_mem_wr_t <= 0; rt_mem_wr_b <= 0; rt_mem_wr_idx <= 0;
            rt_last_id <= cm.id; rt_end_seen <= True; w_rt_data_accept <= True;
        end
    endrule

    rule rt_accum_rmw_rsp (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_is_accum2d
        &&& rt_accum_rmw_pend
        &&& (!rt_accum_rmw_is_oc || oc_wr_grant_w));
        PMUTaggedTile old_ptt;
        if (!rt_accum_rmw_is_oc) begin
            let raw <- mem_bram.portB.response.get();
            old_ptt = unpack(raw);
        end else begin
            old_ptt <- oc_bram.portB.response.get();
        end
        UInt#(5) g_in = rt.in_granularity == 0 ? 1 : rt.in_granularity;
        UInt#(5) g_out = rt.out_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
        UInt#(5) row_off = truncate(rt_mem_wr_b) * g_in;
        Tile merged = old_ptt.t;
        for (Integer k = 0; k < valueOf(TILE_SIZE); k = k + 1) begin
            UInt#(5) dst_r = row_off + fromInteger(k);
            if (fromInteger(k) < g_in && dst_r < g_out)
                merged = rtInsertVec(merged, dst_r, rtExtractVec(rt_accum_rmw_tile, fromInteger(k)));
        end
        Bool inner_last = (rt_accum_rmw_st >= 2);
        UInt#(6) next_rows = zeroExtend(row_off) + zeroExtend(g_in);
        Bool batch_last = inner_last && ((next_rows >= zeroExtend(g_out)) || (rt_accum_rmw_st >= rt.rank));
        StopToken out_2d_st = (rt.rank == 3)
            ? ((rt_accum_rmw_st >= 3) ? (rt_accum_rmw_st - 1) : 0)
            : ((rt_accum_rmw_st >= rt.rank) ? (rt_accum_rmw_st - 1) : ((rt_accum_rmw_st >= rt.rank - 1) ? rt_accum_rmw_st : 0));
        UInt#(14) waddr = rt_mem_wr_base + zeroExtend(rt_mem_wr_t);
        match {.is_oc, .sid} = rt_wr_pg_entry;
        PMUFrameId fr = unpack(pack(waddr)[2:0]);
        PMUTaggedTile new_ptt = PMUTaggedTile { t: merged, st: batch_last ? out_2d_st : 0, t_st: batch_last ? rt_accum_rmw_lt : 0, et: 0 };
        if (!is_oc) begin
            mem_bram.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: onAddr(sid, fr), datain: pack(new_ptt) });
        end else begin
            oc_bram.portA.request.put(BRAMRequest { write: True, responseOnWrite: False, address: ocAddr(sid, fr), datain: new_ptt });
            pw_oc_wr_store.send();
        end
        rt_accum_rmw_pend <= False;
        if (batch_last) begin
            UInt#(15) entries = zeroExtend(rt_mem_cur_tokens);
            rt_mem_batch_q.enq(tuple4(rt_mem_wr_base, rt_mem_cur_tokens, 1, entries));
            rt_mem_wr_base <= rt_mem_wr_base + truncate(entries);
            rt_mem_wr_t <= 0; rt_mem_wr_b <= 0; rt_mem_wr_idx <= 0;
        end else if (inner_last) begin
            rt_mem_wr_t <= 0; rt_mem_wr_b <= rt_mem_wr_b + 1;
        end else begin
            rt_mem_wr_t <= rt_mem_wr_t + 1;
        end
    endrule

    (* descending_urgency = "rt_mem_read_req, rt_mem_write, rt_mem_write_end" *)
    rule rt_mem_read_req (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_use_mem_stage
        &&& !rt_accum_rmw_pend
        &&& !w_non_rt_portb_busy
        &&& rt_mem_batch_q.notEmpty
        &&& (rt_slots_used[1] + rt_mem_in_flight[1] < fromInteger(valueOf(RETILE_BUF_SLOTS)))
        &&& (tpl_1(rtMemRdInfo(rt_mem_batch_q.first, rt.mode == Retile_Unblock))
             || !tpl_1(rt_pg_table.sub(pack(tpl_2(rtMemRdInfo(rt_mem_batch_q.first, rt.mode == Retile_Unblock)))[13:3]))
             || oc_rd_grant_w));
        match {.base, .n_tok, .b_cnt, .batch_entries} = rt_mem_batch_q.first;
        UInt#(16) r_cnt = (rt.repeat_count == 0) ? 1 : rt.repeat_count;
        match {.oob, .raddr} = rtMemRdInfo(rt_mem_batch_q.first, rt.mode == Retile_Unblock);
        if (!oob) begin
            match {.is_oc, .sid} = rt_pg_table.sub(pack(raddr)[13:3]);
            PMUFrameId fr = unpack(pack(raddr)[2:0]);
            if (!is_oc) begin
                mem_bram.portB.request.put(BRAMRequest { write: False, responseOnWrite: False, address: onAddr(sid, fr), datain: 0 });
                rt_rd_is_oc.enq(False);
            end else begin
                oc_bram.portB.request.put(BRAMRequest { write: False, responseOnWrite: False, address: ocAddr(sid, fr), datain: ? });
                pw_oc_rd_load.send();
                rt_rd_is_oc.enq(True);
            end
        end
        Bool t_last = (rt_mem_rd_t + 1 == n_tok);
        Bool b_last = (rt_mem_rd_b + 1 == b_cnt);
        Bool rep_last = (rt_mem_rep_idx + 1 == r_cnt);
        UInt#(5) chunk_pos = zeroExtend(unpack(pack(rt_mem_rd_t)[3:0]));
        Bool chunk_end = t_last || (chunk_pos == fromInteger(valueOf(TILE_SIZE) - 1));
        UInt#(5) chunk_len = chunk_pos + 1;
        Bool meta_t_last = (rt_is_accum2d || rt_is_split2d) ? t_last : chunk_end;
        UInt#(12) meta_val = rt_is_split2d ? rt_mem_rd_b : (rt_is_accum2d ? n_tok : zeroExtend(chunk_len));
        rt_mem_resp_meta.enq(tuple5(meta_t_last, (rt_is_accum2d || rt_is_split2d) ? b_last : (t_last && b_last), rep_last, meta_val, oob));
        rt_mem_in_flight[1] <= rt_mem_in_flight[1] + 1;
        if (t_last && b_last) begin
            if (rep_last) begin
                rt_mem_batch_q.deq;
                rt_mem_used[1] <= rt_mem_used[1] - batch_entries;
                rt_rd_tail_addr[0] <= rt_rd_tail_addr[0] + truncate(batch_entries);
                rt_mem_rep_idx <= 0;
            end else begin
                rt_mem_rep_idx <= rt_mem_rep_idx + 1;
            end
            rt_mem_rd_t <= 0;
            rt_mem_rd_b <= 0;
        end else if (t_last) begin
            rt_mem_rd_t <= 0;
            rt_mem_rd_b <= rt_mem_rd_b + 1;
        end else begin
            rt_mem_rd_t <= rt_mem_rd_t + 1;
        end
    endrule

    rule rt_mem_read_resp (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_use_mem_stage
        &&& !rt_accum_rmw_pend
        &&& rt_slots_used[0] < fromInteger(valueOf(RETILE_BUF_SLOTS)));
        match {.t_last, .batch_last, .rep_last, .n_tok, .oob} = rt_mem_resp_meta.first;
        rt_mem_resp_meta.deq;
        PMUTaggedTile ptt = PMUTaggedTile { t: 0, st: 0, t_st: 0, et: 0 };
        if (!oob) begin
            Bool is_oc = rt_rd_is_oc.first;
            rt_rd_is_oc.deq;
            if (!is_oc) begin
                let raw <- mem_bram.portB.response.get();
                ptt = unpack(raw);
            end else begin
                ptt <- oc_bram.portB.response.get();
            end
        end
        rt_mem_in_flight[0] <= rt_mem_in_flight[0] - 1;
        if (rt_is_accum2d) begin
            UInt#(5) g_out = rt.out_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
            for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
                RetileVecIdx r = fromInteger(b) - truncate(rt_write_slot);
                rt_banks[b].upd(rt_write_slot, rtExtractVec(ptt.t, zeroExtend(r)));
            end
            rt_slot_st[rt_write_slot] <= t_last ? ptt.st : 0;
            rt_slot_lt[rt_write_slot] <= t_last ? ptt.t_st : 0;
            rt_slot_rows[rt_write_slot] <= g_out;
            rt_write_slot <= rt_write_slot + 1;
            rt_slots_used[0] <= rt_slots_used[0] + 1;
        end else if (rt_is_split2d) begin
            for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
                RetileVecIdx r = fromInteger(b) - truncate(rt_write_slot);
                RetileVec v = (r == 0) ? rtExtractVec(ptt.t, truncate(n_tok)) : 0;
                rt_banks[b].upd(rt_write_slot, v);
            end
            StopToken row_st = (ptt.st >= 2) ? 2 : ptt.st;
            rt_slot_st[rt_write_slot] <= t_last ? (batch_last ? ptt.st : row_st) : 0;
            rt_slot_lt[rt_write_slot] <= (t_last && batch_last) ? ptt.t_st : 0;
            rt_slot_rows[rt_write_slot] <= 1;
            rt_write_slot <= rt_write_slot + 1;
            rt_slots_used[0] <= rt_slots_used[0] + 1;
        end else begin
            for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
                RetileVecIdx r = fromInteger(b) - truncate(rt_write_slot);
                rt_banks[b].upd(rt_write_slot, rtExtractVec(ptt.t, zeroExtend(r)));
            end
            StopToken blk_st = batch_last ? (rep_last ? ptt.st : ((ptt.st > 0) ? ptt.st : 1)) : (t_last ? 1 : 0);
            rt_slot_st[rt_write_slot] <= blk_st;
            rt_slot_lt[rt_write_slot] <= ptt.t_st;
            rt_slot_rows[rt_write_slot] <= fromInteger(valueOf(TILE_SIZE));
            rt_write_slot <= rt_write_slot + 1;
            rt_slots_used[0] <= rt_slots_used[0] + 1;
            if (t_last) rt_blk_len_q.enq(truncate(n_tok));
        end
    endrule

    UInt#(5) rt_default_blk = fromInteger(valueOf(TILE_SIZE));
    if (rg_rt_cfg matches tagged Valid .rt2 &&& rt2.block_tiles != 0)
        rt_default_blk = rt2.block_tiles;

    Bool rt_blk_ready = rt_use_mem_stage
        ? (rt_blk_len_q.notEmpty && rt_slots_used[1] >= zeroExtend(rt_blk_len_q.first))
        : ((rt_slots_used[1] >= zeroExtend(rt_default_blk))
           || (rt_end_seen && rt_fifo_count[1] == 0 && rt_fifo_in_flight[1] == 0 && rt_slots_used[1] > 0));

    rule rt_read_block_mode (!rt_reconfiguring &&& rg_rt_cfg matches tagged Valid .rt
        &&& rt_is_block_mode
        &&& rt_out_q.notFull
        &&& rt_blk_ready);
        UInt#(5) blk = rt_use_mem_stage
            ? rt_blk_len_q.first
            : (rt.block_tiles == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.block_tiles);
        UInt#(6) cur_blk = min(zeroExtend(blk), rt_slots_used[1]);
        UInt#(5) g_in = rt.in_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.in_granularity;
        UInt#(5) g_out = rt.out_granularity == 0 ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
        Tile out_tile = 0;
        for (Integer b = 0; b < valueOf(TILE_SIZE); b = b + 1) begin
            RetileVecIdx t = fromInteger(b) - truncate(rt_read_row) - truncate(rt_read_slot);
            RetileVec val = rt_banks[b].sub(rt_read_slot + zeroExtend(t));
            if (zeroExtend(t) < cur_blk && zeroExtend(t) < g_out)
                out_tile = rtInsertVec(out_tile, zeroExtend(t), val);
        end
        UInt#(5) next_row = rt_read_row + 1;
        Bool block_done = (next_row >= g_in);
        UInt#(16) r_cnt = (rt_use_mem_stage || rt.repeat_count == 0) ? 1 : rt.repeat_count;
        Bool rep_last = (rt_blk_rep_idx + 1 == r_cnt);
        RetileSlotIdx last_slot_in_blk = rt_read_slot + truncate(cur_blk - 1);
        StopToken raw_st = rt_slot_st[last_slot_in_blk];
        StopToken out_st = block_done ? (rep_last ? raw_st : ((raw_st > 0) ? raw_st : 1)) : 0;
        TileSt out_lt = block_done ? rt_slot_lt[last_slot_in_blk] : 0;
        rt_out_q.enq(ChannelMessage {
            id: rt_last_id,
            body: tagged Tag_Data tuple3(tagged Tag_Tile out_tile, out_st, out_lt)
        });
        if (block_done) begin
            rt_read_row <= 0;
            if (rep_last) begin
                rt_read_slot <= rt_read_slot + truncate(cur_blk);
                rt_slots_used[1] <= rt_slots_used[1] - cur_blk;
                rt_blk_rep_idx <= 0;
                if (rt_use_mem_stage) rt_blk_len_q.deq;
            end else begin
                rt_blk_rep_idx <= rt_blk_rep_idx + 1;
            end
        end else begin
            rt_read_row <= next_row;
        end
    endrule

    rule rt_emit_end (!rt_reconfiguring && isValid(rg_rt_cfg) && !rt_end_sent
        && rt_all_drained && rt_out_q.notFull);
        rt_out_q.enq(ChannelMessage { id: rt_last_id, body: tagged Tag_EndToken });
        rt_end_sent <= True;
    endrule

    rule rt_pop_out (!rt_reconfiguring && isValid(rg_rt_cfg) && rt_output_ack && rt_out_q.notEmpty);
        rt_out_q.deq;
    endrule

    PMULoadBuffer#(LoadBufEntryBits) load_queue <- mkCRegSizedFIFOF;
    FIFOF#(LoadBufEntryBits) load_buf = load_queue.fifo;

    // Ordinary capacity returns at a stream's final deallocating storage read:
    // the local BRAM issue, or arrival in load_buf for off-chip and neighbour
    // pages. The remaining beats are bounded by load_buf and need no further
    // input, only ordinary output progress.
    PulseWire pw_capacity_final_read <- mkPulseWire;
    PulseWire pw_capacity_pool_final_read <- mkPulseWire;
    PulseWire pw_capacity_final_loaded <- mkPulseWire;
    // Retile reads interleave rows and blocks, so parallel capacity is
    // returned per tile as each final-pass read leaves storage: locally at
    // issue, and for off-chip or neighbour pages on arrival in load_buf.
    PulseWire pw_capacity_parallel_issue <- mkPulseWire;
    PulseWire pw_capacity_parallel_arrival <- mkPulseWire;
    function Action enqLoadBuf(LoadBufEntry e);
        action
            load_buf.enq(pack(e));
            if (!rg_shuffle && !rg_passthrough && !e.par_read
                && e.dealloc && !isValid(e.next))
                pw_capacity_final_loaded.send();
        endaction
    endfunction
`ifdef STORAGE_CAPACITY_TRACE
    rule trace_capacity_final_loaded (pw_capacity_final_loaded);
        $display("[%0t] STORAGE_FINAL_LOADED[%0d,%0d]", $time, px, py);
    endrule
`endif

    FIFOF#(LinkUpdBits) link_upd_fifo <- mkSizedFIFOF(4);

    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) fifo_in_req_space  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) fifo_in_rsp_space  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  fifo_in_dealloc    <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      fifo_in_upd        <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUAccumCompletionBits))      fifo_in_accum_ack        <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  fifo_in_req_data   <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));

    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits)) fifo_out_req_space <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits)) fifo_out_rsp_space <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))  fifo_out_dealloc   <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))      fifo_out_upd       <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUAccumCompletionBits))      fifo_out_accum_ack       <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))  fifo_out_req_data  <- replicateM(mkSizedFIFOF(valueOf(FIFO_CAP)));

    FIFOF#(PMUNocBits) noc_in_fifo  <- mkSizedFIFOF(valueOf(FIFO_CAP));
    FIFOF#(PMUNocBits) noc_out_fifo <- mkSizedFIFOF(valueOf(FIFO_CAP));
    // At most one neighbor burst is outstanding. A subsequent page/row is
    // requested only after consuming this burst's final response. Reserve a
    // full burst so held application output cannot block atomic ack ingress.
    FIFOF#(PMUNocBits) noc_load_responses <- mkSizedBypassFIFOF(
        max(valueOf(FRAMES_PER_SET), valueOf(OFFCHIP_FRPS)));
    // Reserve before a neighbor BRAM read. Its response releases memory even
    // when the shared outgoing NoC is blocked; bypass preserves normal timing.
    // Admission reserves space for the old response and its replacement
    // without a combinational dependency on the outgoing NoC handshake.
    PMULoadBuffer#(PMUNocBits) neighbor_reply_queue <- mkNeighborReplyBuffer;
    FIFOF#(PMUNocBits) neighbor_replies = neighbor_reply_queue.fifo;

    FIFOF#(VPReference) fifo_pending_remote_dealloc <- mkFIFOF;
    FIFOF#(VPReference) fifo_ack_remote_dealloc    <- mkFIFOF;

    FIFOF#(VirtualPointer)                   fifo_pending_ack_dealloc  <- mkSizedFIFOF(2);
    FIFOF#(VirtualPointer)                   fifo_pending_vp_free      <- mkSizedFIFOF(2);
    FIFOF#(VirtualPointer)                   fifo_staged_dealloc       <- mkPipelineFIFOF;

    // ================================================================
    // Performance counters (read by print_stats / $display only)
    // ================================================================
    Reg#(UInt#(64)) cnt_tiles_stored_onchip    <- mkReg(0);
    Reg#(UInt#(64)) cnt_tiles_sent_neighbor     <- mkReg(0);
    Reg#(UInt#(64)) cnt_tiles_recv_neighbor     <- mkReg(0);
    Reg#(UInt#(64)) cnt_tiles_loaded      <- mkReg(0);

    Reg#(UInt#(64)) cnt_lines_written     <- mkReg(0);
    Reg#(UInt#(64)) cnt_lines_read        <- mkReg(0);
    Reg#(UInt#(64)) cnt_local_lines_written   <- mkReg(0);
    Reg#(UInt#(64)) cnt_local_lines_read      <- mkReg(0);
    Reg#(UInt#(64)) cnt_offchip_lines_written <- mkReg(0);
    Reg#(UInt#(64)) cnt_offchip_lines_read    <- mkReg(0);
    Reg#(UInt#(64)) cnt_offchip_tiles_written <- mkReg(0);
    Reg#(UInt#(64)) cnt_offchip_tiles_read    <- mkReg(0);
    Reg#(UInt#(64)) cnt_neighbor_lines_written <- mkReg(0);
    Reg#(UInt#(64)) cnt_neighbor_lines_read    <- mkReg(0);

    Reg#(UInt#(64)) cnt_sets_allocated    <- mkReg(0);
    Reg#(UInt#(64)) cnt_sets_freed        <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_sets_allocated <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_sets_freed     <- mkReg(0);
    Reg#(UInt#(64)) cnt_oc_sets_freed_repoll <- mkReg(0);
    Reg#(UInt#(64)) cnt_evictions              <- mkReg(0);
    Reg#(UInt#(64)) cnt_evicted_tiles_written  <- mkReg(0);

    Reg#(UInt#(64)) cnt_tokens_in         <- mkReg(0);
    Reg#(UInt#(64)) cnt_tokens_out        <- mkReg(0);
    Reg#(UInt#(64)) cnt_data_out          <- mkReg(0);
    Reg#(UInt#(64)) cnt_total_cycles      <- mkReg(0);
    Reg#(UInt#(64)) cnt_peak_onchip_sets  <- mkReg(0);
    Reg#(UInt#(64)) cnt_peak_offchip_sets <- mkReg(0);
    Reg#(UInt#(64)) cnt_vp_stall_cycles   <- mkReg(0);

`ifdef STORAGE_CAPACITY_TRACE
    Reg#(UInt#(16)) capacity_last_on <- mkReg(maxBound);
    Reg#(UInt#(16)) capacity_last_oc <- mkReg(maxBound);
    rule trace_capacity_physical (configured == CONFIGURED && rg_v2p_inited && rg_ec_inited);
        UInt#(16) on_used = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(16) oc_used = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        if (on_used != capacity_last_on || oc_used != capacity_last_oc)
            $display("[%0t] STORAGE_PHYSICAL[%0d,%0d] onchip=%0d offchip=%0d",
                     $time, px, py, on_used, oc_used);
        capacity_last_on <= on_used;
        capacity_last_oc <= oc_used;
    endrule
`endif

    // Peak on-chip sets in use (own and hosted pages), reported with the
    // traffic record so a run measures its working set per endpoint.
    Reg#(UInt#(64)) rg_peak_sets_used <- mkReg(0);
    // The free list starts empty and fills during initialization; sample
    // only afterwards, against the run-time capacity.
    rule track_peak_sets (freelist.initialized);
        UInt#(64) used = extend(freelist.capacity) - extend(freelist.num_free());
        if (used > rg_peak_sets_used) rg_peak_sets_used <= used;
    endrule

    rule count_cycles if (`PMU_PERF_COUNTERS_DISPLAY != 0);
        cnt_total_cycles <= cnt_total_cycles + 1;
        UInt#(64) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
        UInt#(64) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
        if (onchip_in_use > cnt_peak_onchip_sets)
            cnt_peak_onchip_sets <= onchip_in_use;
        if (offchip_in_use > cnt_peak_offchip_sets)
            cnt_peak_offchip_sets <= offchip_in_use;
        // Post-mortem snapshot. The watchdog kills the sim after 5000 idle
        // cycles, so a 4096-cycle period guarantees at least one full state dump
        // lands inside the dead window -- the last one printed IS the wedge
        // state. Every field here is something that can block the read or write
        // path; dumping them all beats guessing which one to probe next (GH #2).
        if (`DEBUG_PMU_STATS != 0 && pack(cnt_total_cycles)[11:0] == 0) begin
            $display("PMU_SNAP[%0d,%0d] cc=%0d onchip=%0d/%0d oc_tiles_w=%0d oc_tiles_r=%0d evicted=%0d",
                     px, py, cnt_total_cycles, onchip_in_use, valueOf(SETS),
                     cnt_offchip_tiles_written, cnt_offchip_tiles_read, cnt_evicted_tiles_written);
            $display("  load_state: next_pending=%0d next_deq=%0d tiles_loaded=%0d data_out=%0d",
                     isValid(rg_next_pending_load), isValid(rg_next_to_dequeue),
                     cnt_tiles_loaded, cnt_data_out);
            // Occupancy alone cannot say whose data fills a unit: sets and VPs
            // are shared between its own stream and pages it hosts for
            // neighbours, and serving a hosted page back to its owner never
            // touches tiles_loaded. Sample the ownership split too, or a unit
            // busy serving neighbours is indistinguishable from one that has
            // swallowed its own stream and stalled (GH #2).
            $display("  traffic: own_on=%0d own_oc=%0d spilled_to_nbr=%0d hosted_for_nbr=%0d nbr_lines_served=%0d",
                     cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                     cnt_tiles_sent_neighbor, cnt_tiles_recv_neighbor,
                     cnt_neighbor_lines_read);
            // Only scheduling-neutral reads here: plain Regs and ConfigRegs.
            // Reading a CReg port or a FIFO's notEmpty/notFull from this rule
            // orders it against the pipeline in both directions and BSC drops
            // phase8_issue_load_rsp (G0021), which silently kills every load.
            $display("  rd_block: oc_active=%0d lat=%0d nbram=%0d ebram=%0d evicting=%0d nbr_load=%0d dir=%0d oc_nbr=%0d",
                     pack(oc_read_active), oc_read_lat_rem,
                     pack(rg_nbr_bram_pending[0]), pack(rg_evict_bram_pending),
                     pack(rg_evicting), pack(isValid(rg_next_neighbor_load)),
                     rg_neighbor_load_dir, pack(isValid(rg_oc_nbr_loc)));
            if (rg_next_to_dequeue matches tagged Valid .q)
                $display("  deq_want: vp=%0d idx=%0d owner=(%0d,%0d) dealloc=%0d st=%0d",
                         q.vp, q.idx, q.x, q.y, pack(q.dealloc), q.st);
            if (rg_next_pending_load matches tagged Valid .p)
                $display("  pend_load: vp=%0d idx=%0d owner=(%0d,%0d)", p.vp, p.idx, p.x, p.y);
            if (rg_last_issued_page matches tagged Valid .li)
                $display("  last_issued: vp=%0d idx=%0d owner=(%0d,%0d)", li.vp, li.idx, li.x, li.y);
            $display("  alloc: setfree=%0d vpfree=%0d next_free=%0d space_inflight=%0d",
                     freelist.num_free(), vp_freelist.num_free(),
                     pack(isValid(rg_next_free)), pack(rg_space_req_in_flight));
        end
    endrule

    rule detect_vp_exhaustion if (`PMU_PERF_COUNTERS_DISPLAY != 0
                                  && !isValid(rg_next_free)
                                  && vp_freelist.is_empty());
        cnt_vp_stall_cycles <= cnt_vp_stall_cycles + 1;
        if (`DEBUG_PMU_WATCH != 0 && pack(cnt_vp_stall_cycles)[7:0] == 0)
            $display("[%0t] WARNING PMU[%0d,%0d] VP EXHAUSTION: stalled %0d cycles, oc_free=%0d",
                     $time, px, py, cnt_vp_stall_cycles, oc_freelist.num_free());
    endrule

    // ================================================================
    // Fatal: the unit has nowhere left to put incoming data.
    //
    // Running at 100% is normal -- a rank-N buffer holds an entire stream until
    // its rank-N close arrives and the reader drains it in one go. What is not
    // recoverable is holding every local page (on-chip AND off-chip), having no
    // neighbor willing to host a spill, and reading nothing back: from there the
    // unit can neither store nor free, and the fabric wedges. Left undetected
    // this surfaces only when the interconnect watchdog trips millions of cycles
    // later, naming no culprit -- GH #2 burned a 24h run to identify by hand the
    // one PMU that had run dry. Report it where it happens instead.
    // ================================================================
    Integer oom_stall_cycles = 20000;
    Reg#(UInt#(32)) rg_oom_ctr         <- mkReg(0);
    Reg#(UInt#(64)) rg_oom_last_loaded <- mkReg(0);

    rule detect_storage_exhausted (configured == CONFIGURED);
        Bool no_space = !isValid(rg_next_free)
                     && vp_freelist.is_empty()
                     && freelist.is_empty()
                     && oc_freelist.is_empty();
        // A slow consumer can legitimately pin a buffer at full for a long
        // stretch, so only a window in which nothing at all is read back counts
        // as terminal.
        Bool draining = (cnt_tiles_loaded != rg_oom_last_loaded);
        if (draining) rg_oom_last_loaded <= cnt_tiles_loaded;

        if (no_space && !draining) begin
            rg_oom_ctr <= rg_oom_ctr + 1;
            if (rg_oom_ctr == fromInteger(oom_stall_cycles)) begin
                UInt#(16) oom_onchip_used  = fromInteger(valueOf(SETS))
                                           - extend(freelist.num_free());
                UInt#(16) oom_offchip_used = fromInteger(valueOf(OFFCHIP_SETS))
                                           - extend(oc_freelist.num_free());
                $display("");
                $display("[%0t] PMU[%0d,%0d] FATAL: OUT OF STORAGE", $time, px, py);
                $display("  Held every on-chip set, every off-chip page and every virtual page");
                $display("  for %0d cycles, with no neighbor granting a spill and no tile read back.",
                         oom_stall_cycles);
                $display("  buffer rank           : %0d", rg_rank);
                $display("  on-chip sets used     : %0d / %0d",
                         oom_onchip_used, valueOf(SETS));
                $display("  off-chip pages used   : %0d / %0d",
                         oom_offchip_used, valueOf(OFFCHIP_SETS));
                $display("  virtual pages free    : %0d", vp_freelist.num_free());
                $display("  tiles served to reader: %0d", cnt_tiles_loaded);
                // Split by ownership: a unit can be full of its own stream or of
                // pages it is hosting for neighbours that spilled onto it, and
                // the two mean very different things. Occupancy alone cannot
                // tell them apart (GH #2: the wedged unit looked like it had
                // swallowed 5x its stream, which this breakdown would settle).
                $display("  tiles stored, own      : %0d on-chip + %0d off-chip (off-chip read back: %0d)",
                         cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                         cnt_offchip_tiles_read);
                $display("  tiles spilled to nbrs  : %0d", cnt_tiles_sent_neighbor);
                $display("  tiles hosted for nbrs  : %0d", cnt_tiles_recv_neighbor);
                $display("  This unit is holding more than the fabric can store. If it has served");
                $display("  no tiles at all, suspect its rank: a rank-N buffer releases nothing");
                $display("  until a stop token of level N closes, so if its producer closes groups");
                $display("  below N it will hoard every group instead of draining one at a time");
                $display("  (GH #2: rank 4 fed by a producer closing at st=3).");
                $finish(1);
            end
        end else
            rg_oom_ctr <= 0;
    endrule


    Reg#(UInt#(8)) rg_space_resps_pending     <- mkReg(0);
    Reg#(Bool)     rg_got_space_yes           <- mkConfigReg(False);
    Reg#(Maybe#(Bit#(2))) rg_space_found_dir  <- mkConfigReg(tagged Invalid);
    Reg#(UInt#(8)) rg_repoll_timer            <- mkConfigReg(0);

    Wire#(Maybe#(ChannelMessage)) w_data_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_data_in_accept <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) w_fifo_data_in <- mkDWire(tagged Invalid);
    Wire#(Bool) w_fifo_data_accept <- mkDWire(False);
    PulseWire external_data_offered <- mkPulseWire;
    Wire#(Bool) replay_allowed <- mkDWire(False);

    // FIFO is an ingress discipline of the normal data port. It shares the
    // existing SRAM with linked/replay/scan operations and keeps its own
    // input owner while the independent output owner drains an older stream.
    rule store_fifo_data (!shared_closed &&& w_fifo_data_in matches tagged Valid .cm
                         &&& cm.body matches tagged Tag_Data {.data,.st,.lt}
                         &&& data matches tagged Tag_Tile .tile
                         &&& shared_mapped[write_page]==1
                         &&& shared_write-shared_release[0]<fromInteger(valueOf(FIFO_MAX_ENTRIES))
                         &&& (!fifo_reservations || shared_write!=shared_reserved));
        PMUTaggedTile payload=PMUTaggedTile{t:tile,st:st,t_st:lt,et:0};
        if(shared_remote[write_page]==1) begin
            let loc=sharedRemoteAddress(shared_write);
            noc_out_fifo.enq(pack(msgStore(px,py,loc,payload,tagged Invalid,loc.x,loc.y,
                loc.idx==fromInteger(valueOf(FRAMES_PER_SET)-1),0)));
            cnt_tiles_sent_neighbor<=cnt_tiles_sent_neighbor+1;
        end else mem_bram.portB.request.put(BRAMRequest{write:True,responseOnWrite:False,
            address:sharedAddress(shared_write),datain:pack(payload)});
        shared_write<=shared_write+1;shared_allocated.send();w_fifo_data_accept<=True;
    endrule
    rule close_fifo_input (!shared_closed &&& w_fifo_data_in matches tagged Valid .cm
                           &&& cm.body==tagged Tag_EndToken &&& shared_ends.notFull);
        shared_ends.enq(shared_write);shared_closed<=True;w_fifo_data_accept<=True;
    endrule

    Wire#(Maybe#(ChannelMessage)) w_token_in_msg   <- mkDWire(tagged Invalid);
    Wire#(Bool)                   w_token_in_accept <- mkDWire(False);

    // A replaying output context feeds the normal linked PMU store pipeline
    // internally. Future IO writes still use the same external data_in port.
    rule present_fifo_replay (replay_allowed && fifo_replay &&& fifo_output_owner matches tagged Valid .owner);
        if(shared_ends.notEmpty && shared_release[0]==shared_ends.first)
            w_data_in_msg<=tagged Valid ChannelMessage{id:owner,body:tagged Tag_EndToken};
        else if(shared_response.notEmpty) begin
            let t=shared_response.first;
            w_data_in_msg<=tagged Valid ChannelMessage{id:owner,body:tagged Tag_Data tuple3(tagged Tag_Tile t.t,t.st,t.t_st)};
        end
    endrule
    Bool fifo_at_end=shared_ends.notEmpty && shared_release[0]==shared_ends.first;
    // Separate data retirement from boundary retirement. Popping the boundary
    // queue must not serialize every SRAM read with the previous data ack.
    rule accept_fifo_replay_end (fifo_replay && isValid(fifo_output_owner) && w_data_in_accept && fifo_at_end);
        shared_ends.deq;fifo_output_owner<=tagged Invalid;
    endrule
    rule accept_fifo_replay_data (fifo_replay && isValid(fifo_output_owner) && w_data_in_accept && !fifo_at_end);
        shared_response.deq;shared_release[0]<=shared_release[0]+1;shared_freed.send();
    endrule
    rule accept_fifo_output_end (!fifo_replay && isValid(fifo_output_owner) && fifo_output_ack && fifo_at_end);
        shared_ends.deq;fifo_output_owner<=tagged Invalid;
    endrule
    rule accept_fifo_output_data (!fifo_replay && isValid(fifo_output_owner) && fifo_output_ack && !fifo_at_end);
        shared_response.deq;shared_release[0]<=shared_release[0]+1;shared_freed.send();
    endrule

    function Bool isBusyStoring();
        Bool data_pending = isValid(w_data_in_msg);
        Bool partial = False;
        if (rg_next_free matches tagged Valid .nf &&& nf.idx != 0)
            partial = True;
        return (!rg_small_ready && data_pending) || partial;
    endfunction

    // ================================================================
    // VP shadow RegFile initialization
    // ================================================================
    rule init_v2p (!rg_v2p_inited);
        let idx = rg_v2p_init_idx;
        v2p_A.upd(idx, tagged Invalid);
        v2p_B.upd(idx, tagged Invalid);
        v2p_C.upd(idx, tagged Invalid);
        if (idx == fromInteger(valueOf(TOTAL_VP_SPACE) - 1))
            rg_v2p_inited <= True;
        rg_v2p_init_idx <= idx + 1;
    endrule

    rule apply_v2p_write (rg_v2p_inited &&& w_v2p_write_req matches tagged Valid .wr);
        v2p_A.upd(tpl_1(wr), tpl_2(wr));
        v2p_B.upd(tpl_1(wr), tpl_2(wr));
        v2p_C.upd(tpl_1(wr), tpl_2(wr));
    endrule

    EvictListEntry ec_default = EvictListEntry {
        vp: 0, rank: 0, next_set: tagged Invalid, prev_set: tagged Invalid
    };

    rule init_ec (!rg_ec_inited);
        let idx = rg_ec_init_idx;
        ec_A.upd(idx, ec_default);
        ec_member.upd(idx, tagged Invalid);
        if (idx == fromInteger(valueOf(SETS) - 1))
            rg_ec_inited <= True;
        rg_ec_init_idx <= idx + 1;
    endrule

    rule apply_ec_write (rg_ec_inited &&& w_ec_write_req matches tagged Valid .wr);
        ec_A.upd(tpl_1(wr), tpl_2(wr));
    endrule

    // ================================================================
    // VP resolution helpers (per-copy)
    // ================================================================
    function Maybe#(VPMapping) v2p_read_A(VirtualPointer vp) = v2p_A.sub(pack(vp));
    function Maybe#(VPMapping) v2p_read_B(VirtualPointer vp) = v2p_B.sub(pack(vp));
    function Maybe#(VPMapping) v2p_read_C(VirtualPointer vp) = v2p_C.sub(pack(vp));

    function VPMapping resolveA(VirtualPointer vp) = fromMaybe(unpack(0), v2p_read_A(vp));
    function VPMapping resolveB(VirtualPointer vp) = fromMaybe(unpack(0), v2p_read_B(vp));

    // Shared VP resolution wires
    VPMapping w_nf_vp_map = resolveA(fromMaybe(unpack(0), rg_next_free).vp);
    VPMapping w_lw_vp_map = resolveA(fromMaybe(unpack(0), rg_last_written).vp);
    VPMapping w_pending_load_vp_map = resolveB(fromMaybe(unpack(0), rg_next_pending_load).vp);

    Bool owner_next_remote = accum_remote_work.notEmpty
        && (!accum_local_work.notEmpty || rg_owner_prefer_remote);
    PMUNocMsg owner_next_request = unpack(0);
    if (owner_next_remote) owner_next_request = unpack(accum_remote_work.first);
    else if (accum_local_work.notEmpty) owner_next_request = unpack(accum_local_work.first);
    Bool owner_pipeline_slot = rg_accum_owner_state == ACCUM_OWNER_RESPONSE
        && rg_owner_mapping.kind == LOC_ONCHIP && rg_owner_burst < 3;
    Bool owner_lookup_reserved = (rg_accum_owner_state == ACCUM_OWNER_IDLE || owner_pipeline_slot)
        && !rg_owner_yield && (accum_local_work.notEmpty || accum_remote_work.notEmpty);
    // Multiplex the existing cursor lookup; the mapping bank has five ports.
    let w_accum_vp_entry = v2p_read_C(owner_lookup_reserved
        ? owner_next_request.body.loc.vp : rg_accum_cursor.vp);
    VPMapping w_accum_vp_map = fromMaybe(unpack(0), w_accum_vp_entry);
    VPMapping w_accum_tail_map = fromMaybe(unpack(0), v2p_read_C(rg_accum_tail.vp));

    // Owner reads, owner pipeline admission, and resident RMW admission are
    // mutually exclusive. Share their metadata port just as they share BRAM B.
    Bool owner_metadata_read = rg_accum_owner_state == ACCUM_OWNER_READ;
    VPStorageLoc accum_metadata_loc = owner_metadata_read ? rg_owner_request.body.loc
        : owner_lookup_reserved ? owner_next_request.body.loc : rg_accum_cursor;
    VPMapping accum_metadata_map = owner_metadata_read ? rg_owner_mapping : w_accum_vp_map;
    NextKind accum_metadata_kind = readNextKind(onAddr(accum_metadata_map.set, accum_metadata_loc.idx));
    VPReference accum_metadata_next = mem_np.sub(truncate(pack(accum_metadata_map.set)));

    function Action installShuffleCursor(Maybe#(VPStorageLoc) cursor);
        action
            if (cursor matches tagged Valid .loc)
                rg_next_free <= tagged Valid loc;
            else if (rg_prefetch_free matches tagged Valid .pf) begin
                rg_next_free <= tagged Valid pf;
                rg_current_vp_ref <= rg_prefetch_vp_ref;
                rg_prefetch_free <= tagged Invalid;
                rg_prefetch_vp_ref <= tagged Invalid;
            end else
                rg_next_free <= tagged Invalid;
        endaction
    endfunction

    // Restore a bucket's append cursor. Virtual pointers remain stable when a
    // completed page is evicted; never cache its physical set number here.
    function Action selectShuffleBucket(UInt#(7) bucket, Bool keep_unused_page, Bool new_segment);
        action
            rg_shuffle_bucket <= bucket;
            rg_shuffle_context <= True;
            if (rg_shuffle_valid[bucket] == 1) begin
                VPStorageLoc tail_loc = vr_shuffle_tails[bucket];
                LocKind kind = vpLocIsLocal(tail_loc, px, py) ? resolveA(tail_loc.vp).kind : LOC_ONCHIP;
                rg_head <= tagged Valid vpLocToRef(vr_all_row_heads[bucket]);
                rg_last_written <= tagged Valid tail_loc;
                installShuffleCursor(!new_segment && tail_loc.idx < frpsMaxIdx(kind)
                    ? tagged Valid makeVPLoc(tail_loc.x, tail_loc.y, tail_loc.vp, tail_loc.idx + 1)
                    : tagged Invalid);
            end else begin
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                if (!keep_unused_page || !isValid(rg_next_free) || fromMaybe(?, rg_next_free).idx != 0)
                    installShuffleCursor(tagged Invalid);
            end
        endaction
    endfunction

    rule shuffle_accept_mask (rg_shuffle && !rg_shuffle_draining && !rg_shuffle_mask_present
            && !rg_space_req_in_flight && !rg_evicting && !w_reconfiguring
            &&& w_token_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.payload, .st, .t_st}
            &&& payload matches tagged Tag_Tile .bits);
        // Select the 128-bit global index window before validating local width.
        // An empty local window drops this item, including global masks whose
        // selected indices all belong to another shuffle's offset window.
        Bit#(128) mask = truncate(bits >> rg_shuffle_index_offset);
        if ((mask >> rg_shuffle_num_buckets) != 0)
            $fatal(1, "shuffle mask exceeds configured bucket count");
        rg_shuffle_mask_present <= True;
        rg_shuffle_group_open <= True;
        rg_shuffle_index_st <= st;
        rg_shuffle_mask <= mask;
        rg_shuffle_remaining <= mask;
        UInt#(7) bucket = firstShuffleBucket(mask);
        if (mask != 0) selectShuffleBucket(bucket, True, True);
        rg_shuffle_segment_start <= True;
        w_token_in_accept <= True;
    endrule

    // Keep mask publication and acknowledgement outside ordinary PMU rules.
    // Start the read only after the consumer has accepted its bucket selector.
    rule shuffle_announce_bucket (rg_shuffle && rg_shuffle_draining && !rg_shuffle_reading
            && !rg_shuffle_announced && !isValid(rg_shuffle_index_out));
        UInt#(7) bucket = firstShuffleBucket(rg_shuffle_valid);
        Bool final_bucket = (rg_shuffle_valid & ~(1 << bucket)) == 0;
        StopToken stop = final_bucket ? rg_shuffle_region_st - (rg_rank - 1) : 0;
        TileSt tile_stop = final_bucket ? rg_shuffle_region_t_st - (rg_shuffle_logical_rank - 1) : 0;
        Bit#(128) mask = 1 << bucket;
        rg_shuffle_index_out <= tagged Valid pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(mask), stop, tile_stop),
            id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
        });
    endrule

    rule shuffle_ack_index (pw_shuffle_index_ack);
        if (isValid(rg_shuffle_index_out)) begin
            rg_shuffle_index_out <= tagged Invalid;
            rg_shuffle_announced <= True;
        end else
            rg_token_et_pending[1] <= False;
    endrule

    rule shuffle_drop_item (rg_shuffle && rg_shuffle_mask_present && rg_shuffle_mask == 0
            && !rg_shuffle_draining && !w_reconfiguring
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.payload, .st, .t_st}
            &&& payload matches tagged Tag_Tile .bits);
        w_data_in_accept <= True;
        rg_shuffle_logical_start <= st >= rg_rank - rg_shuffle_logical_rank;
        if (st >= rg_rank - 1) begin
            if (st - (rg_rank - 1) != rg_shuffle_index_st)
                $fatal(1, "shuffle input and index stop levels do not match");
            rg_shuffle_mask_present <= False;
        end
        if (st >= rg_rank) begin
            if (st == maxBound || t_st == maxBound)
                $fatal(1, "shuffle stop level overflow");
            if (rg_shuffle_valid == 0)
                $fatal(1, "entirely empty shuffle groups are unsupported");
            rg_shuffle_draining <= True;
            rg_shuffle_region_st <= st;
            rg_shuffle_region_t_st <= t_st;
            rg_shuffle_context <= False;
        end
    endrule

    rule shuffle_begin_bucket (rg_shuffle && rg_shuffle_draining && !rg_shuffle_reading && rg_shuffle_announced
            && !isValid(rg_next_to_dequeue) && !isValid(rg_next_pending_load)
            && !rg_emit_cooldown && !isValid(rg_pending_nk_none_on[0])
            && !isValid(rg_pending_nk_none_oc[0]));
        UInt#(7) bucket = firstShuffleBucket(rg_shuffle_valid);
        VPStorageLoc head_loc = vr_all_row_heads[bucket];
        rg_shuffle_bucket <= bucket;
        rg_shuffle_reading <= True;
        pw_shuffle_reset_final.send();
        rg_shuffle_read_tail <= vr_shuffle_tails[bucket];
        rg_shuffle_read_final_tile <= vr_shuffle_final_tile[bucket];
        Bool final_bucket = (rg_shuffle_valid & ~(1 << bucket)) == 0;
        rg_shuffle_out_st <= final_bucket ? rg_shuffle_region_st + 1 : rg_rank;
        rg_shuffle_out_t_st <= final_bucket ? rg_shuffle_region_t_st + 1 : rg_shuffle_logical_rank;
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: head_loc.x, y: head_loc.y, vp: head_loc.vp, idx: head_loc.idx,
            dealloc: True, st: 0 };
        rg_next_pending_load <= tagged Valid head_loc;
    endrule

    // ================================================================
    // Apply buffered reconfiguration
    // ================================================================
    // ================================================================
    // Apply link updates
    // ================================================================
    // A matching patch must resolve after the eviction publishes its new
    // mapping. Reg reads still see the old mapping in do_eviction_complete's
    // cycle, so retain this FIFO entry while the matching eviction is active.
    rule apply_link_update (link_upd_fifo.notEmpty
            && (!rg_evicting || linkUpdatePrevVP(link_upd_fifo.first) != rg_evict_vp));
        LinkUpdLocal u = unpack(link_upd_fifo.first);
        link_upd_fifo.deq;
        let prev_entry = v2p_read_C(u.prev_vp);
        if (!isValid(prev_entry))
            $fatal(1, "PMU[%0d,%0d] apply_link_update: unmapped VP %0d", px, py, u.prev_vp);
        VPMapping prev_map = fromMaybe(unpack(0), prev_entry);
        if (prev_map.kind == LOC_OFFCHIP) begin
            // A pending NONE for this frame must not outlive the patch
            // (same clobber hazard as the local store path, GH #2).
            cancelPendingNkNoneOc(ocAddr(prev_map.set, u.prev_idx));
            oc_nk_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: ocAddr(prev_map.set, u.prev_idx), datain: u.kind
            });
            if (u.kind == NEXT_SET)
                oc_np_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: truncate(pack(prev_map.set)), datain: u.next_ref
                });
        end else begin
            cancelPendingNkNoneOn(onAddr(prev_map.set, u.prev_idx));
            writeNextKind(onAddr(prev_map.set, u.prev_idx), u.kind);

            if (u.kind == NEXT_SET) begin
                mem_np.upd(truncate(pack(prev_map.set)), u.next_ref);
            end
        end
    endrule

    rule drain_emit_nk_none (rg_emit_cooldown);
        if (rg_pending_nk_none_on[0] matches tagged Valid .addr) begin
            writeNextKind(addr, NEXT_NONE);
            rg_pending_nk_none_on[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_EMIT_ON addr=%0d", $time, px, py, addr));
        end
        if (rg_pending_nk_none_oc[0] matches tagged Valid .addr) begin
            oc_nk_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: addr, datain: NEXT_NONE
            });
            rg_pending_nk_none_oc[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_EMIT_OC addr=%0d", $time, px, py, addr));
        end
        rg_emit_cooldown <= False;
    endrule

    (* preempts = "drain_emit_nk_none, apply_link_update" *)
    (* preempts = "apply_link_update, apply_pending_nk_none" *)
    rule apply_pending_nk_none (!rg_emit_cooldown
                                && (isValid(rg_pending_nk_none_on[0]) || isValid(rg_pending_nk_none_oc[0])));
        if (rg_pending_nk_none_on[0] matches tagged Valid .addr) begin
            writeNextKind(addr, NEXT_NONE);
            rg_pending_nk_none_on[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_APPLY_ON addr=%0d", $time, px, py, addr));
        end
        if (rg_pending_nk_none_oc[0] matches tagged Valid .addr) begin
            oc_nk_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: addr, datain: NEXT_NONE
            });
            rg_pending_nk_none_oc[0] <= tagged Invalid;
            `PMU_L1(("[%0t] PMU[%0d,%0d] NK_NONE_APPLY_OC addr=%0d", $time, px, py, addr));
        end
    endrule

    // ================================================================
    // Drain overflow register into patch FIFO (from start_eviction's 2nd patch)
    // ================================================================
    rule drain_ec_patch_overflow (rg_ec_patch_overflow matches tagged Valid .bits);
        fifo_ec_patch.enq(bits);
        rg_ec_patch_overflow <= tagged Invalid;
    endrule

    // ================================================================
    // Apply deferred evict_chain field patches (prev_set and/or next_set)
    // ================================================================
    rule apply_ec_patch (fifo_ec_patch.notEmpty);
        EcPatch patch = unpack(fifo_ec_patch.first);
        fifo_ec_patch.deq;
        EvictListEntry entry = ec_read_A(patch.target);
        ec_write(patch.target, EvictListEntry {
            vp: entry.vp, rank: entry.rank,
            next_set: isValid(patch.new_next_set) ? fromMaybe(?, patch.new_next_set) : entry.next_set,
            prev_set: isValid(patch.new_prev_set) ? fromMaybe(?, patch.new_prev_set) : entry.prev_set
        });
    endrule

    // rule full_fifo_evict_print;
    //     $display("PMU[%0d,%0d] fifo_evict_remove: %0d", px, py, !fifo_evict_remove.notFull);
    // endrule

    // ================================================================
    // Eagerly unlink a freed on-chip set from the eviction chain
    // ================================================================
    (* preempts = "apply_evict_remove, apply_ec_patch" *)
    (* preempts = "apply_evict_remove, drain_ec_patch_overflow" *)
    rule apply_evict_remove (fifo_evict_remove.notEmpty
            && !fifo_ec_patch.notEmpty && !isValid(rg_ec_patch_overflow));
        PMUSetId s = fifo_evict_remove.first;
        fifo_evict_remove.deq;
        EvictListEntry entry = ec_read_A(s);
        if (ec_member.sub(ec_idx(s)) != tagged Valid entry.vp)
            $fatal(1, "eviction removal lost membership");

        if (!isValid(entry.prev_set))
            evict_head[entry.rank] <= entry.next_set;
        else begin
            PMUSetId prev = fromMaybe(?, entry.prev_set);
            EvictListEntry prev_entry = ec_read_A(prev);
            ec_write(prev, EvictListEntry {
                vp: prev_entry.vp, rank: prev_entry.rank,
                next_set: entry.next_set, prev_set: prev_entry.prev_set
            });
        end

        if (entry.next_set matches tagged Valid .nxt)
            fifo_ec_patch.enq(pack(EcPatch {
                target: nxt,
                new_prev_set: tagged Valid entry.prev_set,
                new_next_set: tagged Invalid
            }));
        ec_member.upd(ec_idx(s), tagged Invalid);
        // Retain the physical lease until its old links have been unlinked.
        freelist.free_safe(s);
    endrule

    // ================================================================
    // Insert neighbor-stored sets into eviction chain (deferred)
    // ================================================================
    (* preempts = "apply_evict_remove, apply_nbr_evict_insert" *)
    (* preempts = "apply_nbr_evict_insert, apply_ec_patch" *)
    (* preempts = "apply_nbr_evict_insert, drain_ec_patch_overflow" *)
    rule apply_nbr_evict_insert (fifo_nbr_evict_insert.notEmpty);
        let tup = fifo_nbr_evict_insert.first;
        fifo_nbr_evict_insert.deq;
        PMUSetId phys_set = tpl_1(tup);
        StopToken evict_rank = unpack(extend(pack(tpl_2(tup))));
        VirtualPointer vp = tpl_3(tup);
        if (evict_rank < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
            if (isValid(ec_member.sub(ec_idx(phys_set)))
                || evict_head[evict_rank] == tagged Valid phys_set)
                $fatal(1, "duplicate neighbor eviction membership");
            ec_member.upd(ec_idx(phys_set), tagged Valid vp);
            ec_write(phys_set, EvictListEntry {
                vp: vp,
                rank: evict_rank,
                next_set: evict_head[evict_rank],
                prev_set: tagged Invalid
            });
            if (evict_head[evict_rank] matches tagged Valid .old_head)
                fifo_ec_patch.enq(pack(EcPatch {
                    target: old_head,
                    new_prev_set: tagged Valid (tagged Valid phys_set),
                    new_next_set: tagged Invalid
                }));
            evict_head[evict_rank] <= tagged Valid phys_set;
        end
    endrule

    // ================================================================
    // Free pending VPs
    // ================================================================
    rule drain_pending_vp_free (fifo_pending_vp_free.notEmpty);
                            //    &&& (!isValid(rg_next_free) ||
                            //         fromMaybe(?, rg_next_free).vp != fifo_pending_vp_free.first));
        VirtualPointer vp = fifo_pending_vp_free.first;
        // $display("[%0t] DBG PMU[%0d,%0d] VP_FREE: vp=%0d", $time, px, py, vp);
        vp_freelist.free_safe(vp);
        v2p_write(pack(vp), tagged Invalid);
        fifo_pending_vp_free.deq;
    endrule

    // rule display_vp_free (fifo_pending_vp_free.notEmpty);
    //     $display("[%0t] DBG PMU[%0d,%0d] VP_FREE IS NOT EMPTY: vp=%0d", $time, px, py, fifo_pending_vp_free.first);
    // endrule

    // Yield an unused local append page while there is no linked input.
    // Existing local/neighbor/backing allocation handles later linked demand.
    // Hosted pages and pages with stored frames remain leased.
    rule yield_unused_local_spare (!shared_closed && !isValid(w_data_in_msg)
            && !rg_small_requested && !w_restoring && !rg_space_req_in_flight
            && !w_reconfiguring && !rg_evicting && freelist.is_empty
            && shared_mapped[write_page] == 0
            &&& rg_next_free matches tagged Valid .spare
            &&& spare.idx == 0 && vpLocIsLocal(spare,px,py) && w_nf_vp_map.kind == LOC_ONCHIP);
        freelist.free_safe(w_nf_vp_map.set);
        fifo_pending_vp_free.enq(spare.vp);
        rg_next_free <= tagged Invalid;
        rg_current_vp_ref <= tagged Invalid;
    endrule

    // An unused borrowed append/prefetch page is already ours. Transfer its
    // lease to the FIFO instead of leaving one neighbor page inaccessible.
    Maybe#(VPStorageLoc) unused_remote_spare=tagged Invalid;
    Bool spare_from_append=False;
    if(rg_next_free matches tagged Valid .spare
        &&& spare.idx==0 && !vpLocIsLocal(spare,px,py)) begin
        unused_remote_spare=tagged Valid spare;spare_from_append=True;
    end else if(rg_prefetch_free matches tagged Valid .spare
        &&& spare.idx==0 && !vpLocIsLocal(spare,px,py))
        unused_remote_spare=tagged Valid spare;
    (* preempts="yield_unused_remote_spare, accum_promote_prefetch" *)
    rule yield_unused_remote_spare (!shared_closed && !isValid(w_data_in_msg)
        && !rg_small_requested && !w_restoring && !rg_space_req_in_flight
        && !w_reconfiguring && !rg_evicting && freelist.is_empty
        && shared_mapped[write_page]==0
        &&& unused_remote_spare matches tagged Valid .spare);
        shared_remote_pages.upd(write_page,vpLocToRef(spare));
        Bit#(FIFO_PAGE_SLOTS) mapping=shared_mapped;
        Bit#(FIFO_PAGE_SLOTS) remote_map=shared_remote;
        mapping[write_page]=1;remote_map[write_page]=1;
        shared_mapped<=mapping;shared_remote<=remote_map;
        if(spare_from_append) begin
            rg_next_free<=tagged Invalid;rg_current_vp_ref<=tagged Invalid;
        end else begin
            rg_prefetch_free<=tagged Invalid;rg_prefetch_vp_ref<=tagged Invalid;
        end
    endrule

    // An empty speculative page has no live payload owner. Return it under
    // FIFO pressure; normal demand allocation remains available for old work.
    // Never reclaim a hosted, partially written, or in-flight page.
    rule yield_unused_prefetch_to_fifo (!shared_closed && !w_reconfiguring
            && !w_restoring && !rg_evicting && !rg_space_req_in_flight
            && freelist.is_empty && shared_mapped[write_page] == 0
            &&& rg_prefetch_free matches tagged Valid .spare
            &&& spare.idx == 0 && vpLocIsLocal(spare,px,py)
            &&& rg_prefetch_free_map.kind == LOC_ONCHIP);
        freelist.free_safe(rg_prefetch_free_map.set);
        fifo_pending_vp_free.enq(spare.vp);
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
    endrule

    // The first reclaimed SRAM page may already be reserved by prefetch.
    // Promote it rather than filling an unused slow-tier spare first.
    rule accum_promote_prefetch (isValid(rg_accum_rank) && !rg_evicting
            && !w_reconfiguring && !w_restoring
            &&& rg_next_free matches tagged Valid .spare
            &&& spare.idx == 0
            &&& (!vpLocIsLocal(spare, px, py) || w_nf_vp_map.kind == LOC_OFFCHIP)
            &&& rg_prefetch_free matches tagged Valid .resident
            &&& rg_prefetch_free_map.kind == LOC_ONCHIP);
        if (vpLocIsLocal(spare, px, py)) begin
            oc_freelist.free_safe(w_nf_vp_map.set);
            fifo_pending_vp_free.enq(spare.vp);
        end else
            fifo_pending_remote_dealloc.enq(vpLocToRef(spare));
        rg_next_free <= tagged Valid resident;
        rg_current_vp_ref <= rg_prefetch_vp_ref;
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
    endrule

    // Return an unused off-chip spare when ordinary local allocation can resume.
    (* preempts = "accum_promote_prefetch, phase6b_prefer_onchip" *)
    rule phase6b_prefer_onchip ((!rg_small_requested || rg_small_ready) &&& !w_reconfiguring &&& rg_next_free matches tagged Valid .nf
                                &&& nf.idx == 0
                                &&& vpLocIsLocal(nf, px, py)
                                &&& w_nf_vp_map.kind == LOC_OFFCHIP
                                &&& !freelist.is_empty()
                                &&& !isValid(rg_next_to_dequeue));
        VPMapping nf_map = w_nf_vp_map;
        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP->ONCHIP: returning unused offchip set=%0d",
                 $time, px, py, nf_map.set));
        oc_freelist.free_safe(nf_map.set);
        rg_next_free <= tagged Invalid;
        rg_current_vp_ref <= tagged Invalid;
        // $display("[%0t] DBG PMU[%0d,%0d] VP_ENQ(prefer_onchip): vp=%0d", $time, px, py, nf.vp);
        fifo_pending_vp_free.enq(nf.vp);
    endrule

    // Elasticy-Distributed has no priority eviction: every page ranks zero, so
    // the strict higher-rank victim test never fires; borrowing stays on.
    function StopToken effectiveEvictRank() = rg_no_priority ? 0
        : (isValid(rg_priority) ? unpack(truncate(pack(fromMaybe(0, rg_priority)))) : rg_rank);

    // NON-PARALLEL accumulator boundaries, mirroring dfsim accum_ingest
    // (buffer.rs): the CONFIGURED accum_rank is one above the stop-token
    // levels being compared. drain_at = max(ar-1, 1) (finalize + emit
    // st-1), subpiece_at = drain_at-1 (rewind the RMW cursor). The same
    // config value feeds both dfsim and this PMU (downtiler emits it
    // once), so the thresholds MUST match dfsim's or the two simulators
    // fold different levels: with the old drain-at-ar convention an
    // op_accum PMU (rank=2, accum_rank=4) never saw its st=3 group
    // closes and RMW-collapsed the whole stream into one group (GH
    // batch regression: elasticy wrote 4 tiles where dfsim wrote 16).
    // Scoped to the non-parallel path; parallel (PmuThenScatter) accum
    // uses `ar` directly for its drain threshold.
    function StopToken npDrain(StopToken ar) = (ar >= 2) ? (ar - 1) : 1; // dfsim drain_at
    function StopToken npSub(StopToken ar)   = (ar >= 3) ? (ar - 2) : 0; // dfsim subpiece_at

    // Does the pooled accumulator collapse a whole chunk onto ONE result tile?
    //
    // accum_rank 2 -> npDrain == 1: the chunk close is itself the drain, so the
    //   chunk reduces to a single tile. The pool sums it in rg_small_sum and
    //   writes that one tile at frame 0; nothing else in the PMU is involved.
    // accum_rank 3 -> npDrain == 2: the chunk close only ends the FILL pass and
    //   the drain sits one level up, so a whole chunk of partial sums stays
    //   live. For framing, link chaining and read chaining the pool must then
    //   treat the set exactly like an ordinary buffered chunk; the existing
    //   phase7_accum_rmw_* / phase7_accum_drain_* rules reduce it in place.
    //
    // Guarding the pool's one-tile assumptions on this (rather than on
    // isValid(rg_accum_rank)) is what lets grouped accumulation reuse the
    // reservation without changing the accumulate machinery itself.
    Bool small_accum_collapses = isValid(rg_accum_rank)
                                 && npDrain(fromMaybe(0, rg_accum_rank)) <= 1;

    // ================================================================
    // Store tile
    // ================================================================
    // During the previous chunk's link-finalization cycle, a fresh local
    // nonterminal first tile needs only the data port. Keep this rule separate
    // so it has no potential metadata-bank or cooldown-register writes.
    rule phase7_store_during_cooldown (!rg_small_requested &&&
            rg_emit_cooldown && !rg_evicting && !w_reconfiguring && !w_restoring
            && !rg_shuffle
            && !isValid(rg_accum_rank) && !rg_parallel_active && !rg_passthrough
            && !rg_release_on_et && !rg_data_stream_closed
            && !isValid(rg_last_written) && !isValid(rg_head)
            &&& rg_next_free matches tagged Valid .loc
            &&& loc.idx == 0 &&& vpLocIsLocal(loc, px, py)
            &&& w_nf_vp_map.kind == LOC_ONCHIP
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
            &&& inner_data matches tagged Tag_Tile .tile_data
            &&& st_val < rg_rank);
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: onAddr(w_nf_vp_map.set, 0),
            datain: pack(PMUTaggedTile { t: tile_data, st: st_val, t_st: t_st_val, et: 0 })
        });
        rg_pending_nk_none_on[1] <= tagged Valid onAddr(w_nf_vp_map.set, 0);
        rg_last_stored_loc <= tagged Valid loc;
        rg_last_store_retired[1] <= False;
        rg_last_written <= tagged Valid loc;
        rg_head <= tagged Valid vpLocToRef(loc);
        rg_next_free <= tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, 1);
        rg_last_store_st <= st_val;
        rg_last_store_t_st <= t_st_val;
        cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
        w_data_in_accept <= True;
        `PMU_L1(("[%0t] PMU[%0d,%0d] STORE_COOLDOWN_OVERLAP vp=%0d", $time, px, py, loc.vp));
    endrule

    rule small_check_capacity (rg_small_setup && !rg_small_checked && !w_reconfiguring);
        if (freelist.num_free() >= rg_small_slots
            && vp_freelist.num_free() >= zeroExtend(rg_small_slots))
        begin
            rg_small_checked <= True;
            // The pool issues repeats as chained reads, retaining per-read metadata.
            rg_internal_repeat_max <= 0;
        end
        else begin
            rg_small_requested <= False;
            rg_small_setup <= False;
        end
    endrule

    rule small_reserve (rg_small_setup && rg_small_checked && !w_reconfiguring);
        let phys <- freelist.alloc();
        let virt <- vp_freelist.alloc();
        if (phys matches tagged Valid .ps &&& virt matches tagged Valid .vp) begin
            v2p_write(pack(vp), tagged Valid VPMapping {kind: LOC_ONCHIP, set: ps});
            mem_nk_head.upd(truncate(pack(ps)), small_accum_collapses ? NEXT_NONE : NEXT_FRAME);
            mem_nk_body.upd(onAddr(ps, truncate(rg_small_length - 1)), NEXT_NONE);
            // The small pool initializes its links directly and may reuse a
            // formerly leased page. It no longer has a pending hosted tail.
            w_publish_hosted_tail <= 1 << pack(ps);
            small_free.enq(makeVPLoc(px, py, vp, 0));
            small_reservations.upd(truncate(pack(rg_small_count)), tuple2(vp, ps));
            rg_small_count <= rg_small_count + 1;
            cnt_sets_allocated <= cnt_sets_allocated + 1;
            if (rg_small_count + 1 == rg_small_slots) begin
                rg_small_setup <= False;
                rg_small_ready <= True;
            end
        end else $fatal(1, "small-chunk reservation lost capacity during setup");
    endrule

    rule small_store (rg_small_ready && !rg_small_releasing && !w_reconfiguring && !w_restoring
                  &&& !(isValid(rg_accum_rank) && rg_accum_filled)
                  &&& w_data_in_msg matches tagged Valid .cm
                  &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                  &&& inner_data matches tagged Tag_Tile .tile_data
                  &&& (rg_small_store_idx != truncate(rg_small_length - 1) || !isValid(rg_pending_token_out[0])));
        VPStorageLoc head = small_free.first;
        VPMapping mapping = resolveA(head.vp);
        PMUFrameId idx = rg_small_store_idx;
        Bool last = idx == truncate(rg_small_length - 1);
        StopEval se = processStopToken(st_val, rg_rank);
        if (se.emit != last)
            $fatal(1, "small-chunk size_hint mismatch: boundary=%0d idx=%0d length=%0d", se.emit, idx, rg_small_length);
        // collapse: accum_rank 2, the chunk reduces to one tile here.
        // fill:     accum_rank 3, store the chunk verbatim and let the ordinary
        //           accumulate rules reduce it in place across the group. The
        //           fill must store exactly what phase7_store would have
        //           (store_st = st_val), because phase7_accum_rmw_rsp carries
        //           old_tt.st through every subsequent chunk.
        Bool collapse = small_accum_collapses;
        Bool fill     = isValid(rg_accum_rank) && !collapse;
        Tile value = collapse && idx != 0 ? add_tile(rg_small_sum, tile_data) : tile_data;
        StopToken stored_st = collapse ? (last ? st_val - 1 : se.new_st)
                                       : (fill ? st_val : se.new_st);
        TileSt stored_t_st = collapse && rg_accum_reduces_t_st ? satSubTileSt(t_st_val, 1) : t_st_val;
        PMUFrameId stored_idx = collapse ? 0 : idx;
        PMUTaggedTile tt = PMUTaggedTile {t: value, st: stored_st, t_st: stored_t_st, et: 0};
        if (!collapse || last) begin
            mem_bram.portA.request.put(BRAMRequest {write: True, responseOnWrite: False,
                address: onAddr(mapping.set, stored_idx), datain: pack(tt)});
            rg_last_stored_loc <= tagged Valid makeVPLoc(px, py, head.vp, stored_idx);
            rg_last_store_retired[1] <= False;
            rg_last_store_st <= stored_st;
            rg_last_store_t_st <= stored_t_st;
            cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
        end
        rg_small_sum <= value;
        w_data_in_accept <= True;
        rg_small_store_idx <= last ? 0 : idx + 1;
        if (rg_data_stream_closed) begin
            rg_data_stream_closed <= False;
            rg_et_last_loc <= tagged Invalid;
            rg_release_closed <= False;
        end
        if (last) begin
            small_free.deq;
            if (fill) begin
                rg_accum_cursor <= head;
                rg_accum_tail <= vpRefToLoc(vpLocToRef(head), stored_idx);
                rg_accum_dirty <= True;
                rg_accum_head   <= vpLocToRef(head);
                rg_accum_filled <= True;
            end else begin
                rg_pending_token_out[0] <= tagged Valid TokenOut {
                    head: vpLocToRef(head), st: stored_st, t_st: stored_t_st, et: 0};
                cnt_tokens_out <= cnt_tokens_out + 1;
            end
            cnt_lines_written <= cnt_lines_written + 1;
            cnt_local_lines_written <= cnt_local_lines_written + 1;
        end
    endrule

    // Keep readiness and execution on the same stop/emit calculation. In
    // particular, parallel fill, singleton accumulation, passthrough, shuffle,
    // and release-on-End do not all consume the ordinary token slot alike.
    function PMUStoreControl storeControl(StopToken st);
        Bool accum_active = isValid(rg_accum_rank);
        StopToken ar = fromMaybe(0, rg_accum_rank);
        Bool fill = accum_active && !rg_accum_filled && !rg_parallel_active
                    && st < npDrain(ar);
        Bool singleton = accum_active && !rg_accum_filled
                         && st >= (rg_parallel_active ? ar : npDrain(ar));
        StopToken store_st = singleton ? st - 1 : st;
        StopToken eff_rank = rg_parallel_active
            ? (rg_parallel_linear_to_blocked ? 1 : 2)
            : (accum_active ? npSub(ar) : rg_rank);
        StopEval se = processStopToken(store_st, eff_rank);
        if (rg_release_on_et)
            se = StopEval { new_st: store_st, emit: se.emit && !rg_release_closed };
        return PMUStoreControl {
            is_accum_fill: fill, singleton_accum_term: singleton,
            store_st: store_st, stop: se,
            emit_now: se.emit && !rg_passthrough && !rg_shuffle
        };
    endfunction

    function Bool storeRemoteUpdateReady(VPStorageLoc loc);
        Bool ready = True;
        if (rg_last_written matches tagged Valid .prev) begin
            if (loc.idx == 0 && !vpLocIsLocal(prev, px, py)) begin
                let dir = routingDirection(px, py, prev.x, prev.y);
                ready = False;
                if (dir matches tagged Valid .d)
                    ready = fifo_out_upd[pack(d)].notFull;
            end
        end
        return ready;
    endfunction

    // GH #77: a rule that fires without committing still wins arbitration.
    // Do not let a blocked store starve eviction patches or deferred NEXT_NONE
    // writes, which can backpressure deallocation and output retirement.
    // Method readiness remains implicit; off-chip demand is registered
    // independently in snapshot_oc_wr_credit_wanted, not derived from this grant.
    function Bool storeCanCommit(StopToken st, VPStorageLoc loc);
        PMUStoreControl ctl = storeControl(st);
        Bool token_ready = !(ctl.emit_now && !ctl.is_accum_fill
                             && isValid(rg_pending_token_out[0]));
        Bool destination_ready = vpLocIsLocal(loc, px, py)
            ? (w_nf_vp_map.kind == LOC_ONCHIP || oc_wr_grant_w)
            : noc_out_fifo.notFull;
        return token_ready && storeRemoteUpdateReady(loc) && destination_ready;
    endfunction

    (* preempts = "phase7_store, phase6b_prefer_onchip" *)
    // Retired pages must leave the eviction chain even under continuous stores.
    // Otherwise the removal queue fills and backpressures read retirement.
    (* descending_urgency = "apply_evict_remove, phase7_store" *)
    (* preempts = "phase7_store, apply_nbr_evict_insert" *)
    (* descending_urgency = "phase7_store, apply_ec_patch" *)
    (* preempts = "phase7_store, drain_ec_patch_overflow" *)
    (* preempts = "phase7_store, apply_pending_nk_none" *)
    (* preempts = "accum_promote_prefetch, phase7_store" *)
    rule phase7_store (rg_accum_owner_state == ACCUM_OWNER_IDLE &&& !rg_small_requested &&& w_data_in_msg matches tagged Valid .cm
                       &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                       &&& inner_data matches tagged Tag_Tile .tile_data
                       &&& rg_next_free matches tagged Valid .nf_guard
                       &&& storeCanCommit(st_val, nf_guard)
                       &&& !(isValid(rg_accum_rank) && !rg_parallel_active
                            && nf_guard.idx == 0
                            && (!vpLocIsLocal(nf_guard, px, py) || w_nf_vp_map.kind == LOC_OFFCHIP)
                            && rg_accum_reclaim_grace != 0)
                       &&& !rg_evicting
                       &&& !rg_emit_cooldown
                       &&& !(isValid(rg_accum_rank) && rg_accum_filled)
                       &&& !(rg_parallel_active && rg_par_matrix_buffered)
                       &&& (!rg_shuffle || (rg_shuffle_mask != 0 && !rg_shuffle_draining))
                       &&& !w_reconfiguring &&& !w_restoring);
        Tile store_tile = tile_data;
        PMUStoreControl control = storeControl(st_val);

        Bool accum_active    = isValid(rg_accum_rank);
        StopToken accum_ar   = fromMaybe(0, rg_accum_rank);
        Bool accum_fill_pass = accum_active && !rg_accum_filled;
        Bool par_accum       = accum_active && rg_parallel_active;
        // Parallel (PmuThenScatter) accum: the fill pass must run through the
        // normal head-capture/store path so vr_all_row_heads is populated for the
        // B2L read, and fill "completes" only at the matrix terminator (not at
        // every sub-block). So is_accum_fill -- which selects the dedicated
        // fill-complete branch and the virtual RMW traversal -- is restricted
        // to the non-parallel path. Parallel fill-pass set recording and the
        // matrix-terminator -> rg_accum_filled transition are handled explicitly.
        Bool is_accum_fill = control.is_accum_fill;
        // Matrix terminator of the fill copy: the level just below the reduce
        // axis (accum_rank). For parallel accum this is where the fill completes.
        Bool par_accum_matrix_term = par_accum && accum_fill_pass
                                     && st_val + 1 >= fromMaybe(0, rg_accum_rank);

        // Singleton accumulation group: a reduced dimension with a single
        // sub-piece whose terminator closes the accum dim directly
        // (st_val >= accum_rank). The fill never "completes" (rg_accum_filled
        // stays False, since that requires a sub-piece boundary with
        // st < accum_rank), so the reducing drain rule
        // (phase7_accum_drain_req, guarded on rg_accum_filled) never fires and
        // the terminator falls through to this plain store/emit path. dfsim's
        // accum_ingest collapses such groups unconditionally; mirror its
        // reduction here so the singleton level is actually removed: apply the
        // same stop-token transform as phase7_accum_drain_{req,rsp}
        // (st -> st - accum_rank + 2; and, when the accumulator collapses a
        // logical dim, t_st -> t_st - 1). Without this the singleton level
        // survives downstream (observed [1,2,16,1,2,2] not reduced to
        // [1,2,16,2,2], which then mismatches a BinaryMap operand and $fatals).
        // Singleton accumulation group: a reduced axis with a single sub-piece
        // whose terminator closes the accum dim directly (st_val >= accum_rank).
        // The fill never "completes" (rg_accum_filled stays False), so the
        // reducing drain (phase7_accum_drain_req) never fires and the terminator
        // falls through this plain store/emit path. Collapse the reduced level
        // here so a size-1 axis reduces just like a size>1 one: reduce the rank
        // by one (st -> st_val - 1) and, when this accumulator collapses a
        // logical dim, t_st -> t_st - 1.
        // Non-parallel singleton uses the oracle drain boundary (max(ar-1,1));
        // the parallel (PmuThenScatter) path keeps its drain-at-rank threshold so
        // its B2L fill st=2 (matrix close) is NOT mistaken for a singleton close.
        Bool singleton_accum_term = control.singleton_accum_term;
        StopToken store_st = control.store_st;
        TileSt store_t_st = (singleton_accum_term && rg_accum_reduces_t_st)
                                ? satSubTileSt(t_st_val, 1)
                                : t_st_val;

        VPStorageLoc loc = nf_guard;
        PMUTaggedTile tt = PMUTaggedTile { t: store_tile, st: store_st, t_st: store_t_st, et: 0 };
        // Parallel PMUs must capture a head at the reblock head-unit boundary,
        // not at the configured bufferize rank: a row (st>=1) for linear->blocked
        // and a sub-block (st>=2) for blocked->linear. Using the configured rank
        // (e.g. 3) under-captures heads and the strided read deadlocks.
        StopEval se = control.stop;
        // Release-on-end-token (GH #8): the whole stream is one chunk. Tiles keep
        // their natural stop levels; the chunk closes on EITHER trigger. Keep the
        // emit that processStopToken just computed -- with eff_rank == maxBound it
        // is exactly the "st == maxBound" max-rank arm -- and let the trailing
        // Tag_EndToken beat supply the other arm (phase7_close_on_end_token).
        // Overwriting se wholesale here used to discard the max-rank arm.
        // Passthrough is one continuous stream, not rank-sized chunks.
        // Preserve natural boundaries on both store and read paths.
        tt.st = rg_passthrough ? store_st : se.new_st;
        // Singleton reduce group: collapse exactly one level on the terminator
        // (oracle out_st = in_st - 1), independent of eff_rank's re-reduction.
        if (singleton_accum_term) tt.st = (st_val >= 1) ? (st_val - 1) : 0;

        // Passthrough appends one continuous linked list: never "emit" a chunk (so the
        // stream is not chopped into per-rank sub-streams and never gates on the token
        // slot). set_complete then follows only the natural set-full boundary below.
        Bool emit_now = control.emit_now;
        if (rg_shuffle) begin
            tt.st = min(st_val, rg_rank - 1);
            tt.t_st = min(t_st_val, rg_shuffle_logical_rank - 1);
        end

        Bool token_blocked = emit_now && !is_accum_fill && isValid(rg_pending_token_out[0]);
        Bool is_local = vpLocIsLocal(loc, px, py);
        VPMapping loc_map = is_local ? w_nf_vp_map
                                     : VPMapping { kind: LOC_ONCHIP, set: 0 };

        Bool remote_upd_ok = storeRemoteUpdateReady(loc);

        Bool updated_mem = False;

        if (!token_blocked && remote_upd_ok && is_local) begin
            if (loc_map.kind == LOC_ONCHIP) begin
                mem_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: onAddr(loc_map.set, loc.idx),
                    datain: pack(tt)
                });
                rg_pending_nk_none_on[1] <= tagged Valid onAddr(loc_map.set, loc.idx);

                if (loc.idx > 0) begin
                    writeNextKind(onAddr(loc_map.set, loc.idx - 1), NEXT_FRAME);
                end else if (rg_last_written matches tagged Valid .lw) begin
                    if (vpLocIsLocal(lw, px, py)) begin
                        VPMapping lw_map = w_lw_vp_map;
                        if (lw_map.kind == LOC_ONCHIP) begin
                            writeNextKind(onAddr(lw_map.set, lw.idx), NEXT_SET);
                            mem_np.upd(truncate(pack(lw_map.set)), vpLocToRef(loc));
                            `PMU_L1(("[%0t] PMU[%0d,%0d] LINK_SET on->on: prev vp=%0d idx=%0d set=%0d -> next vp=%0d",
                                     $time, px, py, lw.vp, lw.idx, lw_map.set, loc.vp));
                        end else begin
                            // Off-chip predecessor of an on-chip page: this
                            // store refreshes only the ON-chip pending, so a
                            // stale OFF-chip pending for lw's frame must be
                            // cancelled or it clobbers this NEXT_SET later.
                            cancelPendingNkNoneOc(ocAddr(lw_map.set, lw.idx));
                            oc_nk_bram.portA.request.put(BRAMRequest {
                                write: True, responseOnWrite: False,
                                address: ocAddr(lw_map.set, lw.idx), datain: NEXT_SET
                            });
                            oc_np_bram.portA.request.put(BRAMRequest {
                                write: True, responseOnWrite: False,
                                address: truncate(pack(lw_map.set)), datain: vpLocToRef(loc)
                            });
                        end
                    end else begin
                        let udir = routingDirection(px, py, lw.x, lw.y);
                        if (udir matches tagged Valid .udd)
                            fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, lw, vpLocToRef(loc), lw.x, lw.y)));
                    end
                end

                updated_mem = True;
            end else begin
                if (oc_wr_grant_w) begin
                    oc_bram.portA.request.put(BRAMRequest {
                        write: True, responseOnWrite: False,
                        address: ocAddr(loc_map.set, loc.idx), datain: tt
                    });
                    pw_oc_wr_store.send;
                    rg_pending_nk_none_oc[1] <= tagged Valid ocAddr(loc_map.set, loc.idx);

                    if (loc.idx > 0) begin
                        oc_nk_bram.portA.request.put(BRAMRequest {
                            write: True, responseOnWrite: False,
                            address: ocAddr(loc_map.set, loc.idx - 1), datain: NEXT_FRAME
                        });
                    end else if (rg_last_written matches tagged Valid .lw) begin
                        if (vpLocIsLocal(lw, px, py)) begin
                            VPMapping lw_map = w_lw_vp_map;
                            if (lw_map.kind == LOC_ONCHIP) begin
                                // On-chip predecessor of an OFF-chip page:
                                // this is the on->off quota-full transition.
                                // This store refreshes only the OFF-chip
                                // pending; cancel the stale ON-chip pending
                                // for lw's frame or its deferred NONE later
                                // clobbers this NEXT_SET (GH #2 wedge #2).
                                cancelPendingNkNoneOn(onAddr(lw_map.set, lw.idx));
                                writeNextKind(onAddr(lw_map.set, lw.idx), NEXT_SET);
                                mem_np.upd(truncate(pack(lw_map.set)), vpLocToRef(loc));
                                `PMU_L1(("[%0t] PMU[%0d,%0d] LINK_SET on->oc: prev vp=%0d idx=%0d set=%0d -> next vp=%0d",
                                         $time, px, py, lw.vp, lw.idx, lw_map.set, loc.vp));
                            end else begin
                                oc_nk_bram.portA.request.put(BRAMRequest {
                                    write: True, responseOnWrite: False,
                                    address: ocAddr(lw_map.set, lw.idx), datain: NEXT_SET
                                });
                                oc_np_bram.portA.request.put(BRAMRequest {
                                    write: True, responseOnWrite: False,
                                    address: truncate(pack(lw_map.set)), datain: vpLocToRef(loc)
                                });
                            end
                        end else begin
                            let udir = routingDirection(px, py, lw.x, lw.y);
                            if (udir matches tagged Valid .udd)
                                fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, lw, vpLocToRef(loc), lw.x, lw.y)));
                        end
                    end

                    updated_mem = True;
                end
            end
        end else if (!token_blocked && remote_upd_ok && !is_local && noc_out_fifo.notFull) begin
            noc_out_fifo.enq(pack(msgStore(px, py, loc, tt, tagged Invalid, loc.x, loc.y, rg_shuffle ? st_val >= rg_rank - 1 : emit_now, effectiveEvictRank())));
            if (loc.idx == 0 &&& rg_last_written matches tagged Valid .lw) begin
                if (vpLocIsLocal(lw, px, py)) begin
                    VPMapping lw_map = w_lw_vp_map;
                    if (lw_map.kind == LOC_ONCHIP) begin
                        // Remote successor: no local pending is refreshed at
                        // all, so cancel a stale one of either kind.
                        cancelPendingNkNoneOn(onAddr(lw_map.set, lw.idx));
                        writeNextKind(onAddr(lw_map.set, lw.idx), NEXT_SET);
                        mem_np.upd(truncate(pack(lw_map.set)), vpLocToRef(loc));
                        `PMU_L1(("[%0t] PMU[%0d,%0d] LINK_SET on->remote: prev vp=%0d idx=%0d set=%0d -> next vp=%0d owner=(%0d,%0d)",
                                 $time, px, py, lw.vp, lw.idx, lw_map.set, loc.vp, loc.x, loc.y));
                    end else begin
                        cancelPendingNkNoneOc(ocAddr(lw_map.set, lw.idx));
                        oc_nk_bram.portA.request.put(BRAMRequest {
                            write: True, responseOnWrite: False,
                            address: ocAddr(lw_map.set, lw.idx), datain: NEXT_SET
                        });
                        oc_np_bram.portA.request.put(BRAMRequest {
                            write: True, responseOnWrite: False,
                            address: truncate(pack(lw_map.set)), datain: vpLocToRef(loc)
                        });
                    end
                end else begin
                    let udir = routingDirection(px, py, lw.x, lw.y);
                    if (udir matches tagged Valid .udd)
                        fifo_out_upd[pack(udd)].enq(pack(msgUpdNext(px, py, lw, vpLocToRef(loc), lw.x, lw.y)));
                end
            end
            updated_mem = True;
        end

        if (updated_mem) begin
            Bit#(128) shuffle_remaining = rg_shuffle_remaining & ~(1 << rg_shuffle_bucket);
            w_data_in_accept <= !rg_shuffle || shuffle_remaining == 0;
            if (rg_shuffle) begin
                UInt#(7) bucket = rg_shuffle_bucket;
                Bit#(128) bit_mask = 1 << bucket;
                Bit#(128) remaining = rg_shuffle_remaining & ~bit_mask;
                if (rg_shuffle_valid[bucket] == 0)
                    vr_all_row_heads[bucket] <= loc;
                vr_shuffle_tails[bucket] <= loc;
                if (rg_shuffle_logical_start)
                    vr_shuffle_final_tile[bucket] <= loc;
                rg_shuffle_valid <= rg_shuffle_valid | bit_mask;
                if (remaining == 0) begin
                    rg_shuffle_segment_start <= False;
                    rg_shuffle_logical_start <= st_val >= rg_rank - rg_shuffle_logical_rank;
                    if (st_val >= rg_rank - 1) begin
                        if (st_val - (rg_rank - 1) != rg_shuffle_index_st)
                            $fatal(1, "shuffle input and index stop levels do not match");
                        rg_shuffle_mask_present <= False;
                        rg_shuffle_mask <= 0;
                        rg_shuffle_remaining <= 0;
                    end else
                        rg_shuffle_remaining <= rg_shuffle_mask;
                    if (st_val >= rg_rank) begin
                        if (st_val == maxBound || t_st_val == maxBound)
                            $fatal(1, "shuffle stop level overflow");
                        rg_shuffle_draining <= True;
                        rg_shuffle_region_st <= st_val;
                        rg_shuffle_region_t_st <= t_st_val;
                    end
                end else
                    rg_shuffle_remaining <= remaining;
            end
            rg_last_stored_loc <= tagged Valid loc;
            rg_last_store_retired[1] <= False;

            `PMU_L1(("[%0t] PMU[%0d,%0d] STORE_DBG: st=%0d store_st=%0d emit_now=%0d is_accum_fill=%0d accum_filled=%0d pos=%0d singleton=%0d data=%h",
                     $time, px, py, st_val, store_st, emit_now, is_accum_fill, rg_accum_filled, rg_accum_cursor.idx, singleton_accum_term, tile_data));

            if (is_local) begin
                if (loc_map.kind == LOC_ONCHIP)
                    cnt_tiles_stored_onchip <= cnt_tiles_stored_onchip + 1;
                else
                    cnt_offchip_tiles_written <= cnt_offchip_tiles_written + 1;
            end else
                cnt_tiles_sent_neighbor <= cnt_tiles_sent_neighbor + 1;

            PMUFrameId max_idx = frpsMaxIdx(loc_map.kind);
            Bool set_complete = emit_now || loc.idx >= max_idx || (rg_shuffle && st_val >= rg_rank - 1);

            // Passthrough: rg_pt_end_stored is now set by the trailing Tag_EndToken
            // beat (phase7_accept_data_end_token) rather than by the end-token tile,
            // since no tile carries the end token any more.

            // Latch what the end-token beat needs to close a release-on-end-token
            // chunk: it has no tile of its own to derive the token's levels from.
            rg_last_store_st   <= se.new_st;
            rg_last_store_t_st <= store_t_st;

            // A tile arriving after the previous stream closed begins a NEW stream:
            // retire that stream's end-token latches. rg_et_last_loc especially --
            // a recycled VP could otherwise make isFinalDataBeat fire early.
            if (rg_data_stream_closed) begin
                rg_data_stream_closed <= False;
                rg_et_last_loc        <= tagged Invalid;
                rg_release_closed     <= False;
            end

            if (par_accum && accum_fill_pass) begin
                if (!rg_accum_dirty) begin
                    rg_accum_head <= vpLocToRef(loc);
                    rg_accum_cursor <= loc;
                    rg_accum_first_head_index <= truncate(rg_all_row_head_count);
                    rg_accum_head_index <= truncate(rg_all_row_head_count);
                end
                rg_accum_dirty <= True;
                rg_accum_tail <= loc;
            end

            // Hold the parallel B2L read off until the reduced data is fully
            // written (cleared in phase7_accum_drain_rsp). Set on every fill
            // tile of the copy; the m-group head tokens emitted during fill
            // buffer in the token slot / RMU self-loop until then.
            if (par_accum && accum_fill_pass)
                rg_accum_reducing <= True;

            if (rg_shuffle) begin
                Bool segment_done = st_val >= rg_rank - 1;
                if (segment_done)
                    rg_emit_cooldown <= True;
                Bit#(128) next_mask = shuffle_remaining != 0 ? shuffle_remaining : rg_shuffle_mask;
                UInt#(7) next_bucket = firstShuffleBucket(next_mask);
                Bool switch_bucket = (shuffle_remaining != 0 || !segment_done)
                                     && next_bucket != rg_shuffle_bucket;
                if (switch_bucket) begin
                    selectShuffleBucket(next_bucket, False,
                        shuffle_remaining != 0 && rg_shuffle_segment_start);
                end else begin
                    rg_last_written <= tagged Valid loc;
                    if (!isValid(rg_head)) rg_head <= tagged Valid vpLocToRef(loc);
                    if (segment_done)
                        rg_next_free <= tagged Invalid;
                    else
                        installShuffleCursor(set_complete ? tagged Invalid
                            : tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1));
                    if (st_val >= rg_rank && shuffle_remaining == 0)
                        rg_shuffle_context <= False;
                end
            end else if (emit_now && is_accum_fill) begin
                `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM FILL COMPLETE, pos: %0d", $time, px, py, rg_accum_cursor.idx));
                rg_accum_head <= fromMaybe(vpLocToRef(loc), rg_head);
                rg_accum_cursor <= vpRefToLoc(fromMaybe(vpLocToRef(loc), rg_head), 0);
                rg_accum_tail <= loc;
                rg_accum_dirty <= True;
                rg_accum_filled <= True;
                if (rg_prefetch_free matches tagged Valid .pf) begin
                    rg_next_free <= tagged Valid pf;
                    rg_current_vp_ref <= rg_prefetch_vp_ref;
                    rg_prefetch_free <= tagged Invalid;
                    rg_prefetch_vp_ref <= tagged Invalid;
                end else
                    rg_next_free <= tagged Invalid;
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_emit_cooldown <= True;
                cnt_lines_written <= cnt_lines_written + 1;
                if (is_local && loc_map.kind == LOC_ONCHIP)
                    cnt_local_lines_written <= cnt_local_lines_written + 1;
                else if (is_local && loc_map.kind == LOC_OFFCHIP)
                    cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                else
                    cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
            end else if (emit_now && !is_accum_fill) begin
                `PMU_L1(("[%0t] PMU[%0d,%0d] EMITTING, se.new_st: %0d", $time, px, py, se.new_st));
                VPReference tok_head = fromMaybe(vpLocToRef(loc), rg_head);

                if (rg_parallel_active) begin
                    if (rg_all_row_head_count >= fromInteger(valueOf(MAX_PARALLEL_HEADS)))
                        $fatal(1, "parallel layout exceeds head table");
                    vr_all_row_heads[rg_all_row_head_count] <= vpRefToLoc(tok_head, 0);
                    w_new_row_head <= tagged Valid tuple2(truncate(rg_all_row_head_count), vpRefToLoc(tok_head, 0));
                    rg_all_row_head_count <= rg_all_row_head_count + 1;
                    // Parallel (PmuThenScatter) accum fill completes only at the
                    // matrix terminator (level just below accum_rank). Latch
                    // rg_accum_filled and reset the RMW/drain cursor so copy 1
                    // sums onto sub-block 0 frame 0. Heads for the whole matrix
                    // were captured across this fill copy's se.emit events.
                    if (par_accum_matrix_term) begin
                        `PMU_L1(("[%0t] PMU[%0d,%0d] PAR ACCUM FILL COMPLETE (matrix term st=%0d)",
                                 $time, px, py, st_val));
                        rg_accum_filled <= True;
                        if (singleton_accum_term) begin
                            rg_accum_singleton_ready <= True;
                            rg_accum_saved_st <= st_val;
                        end
                    end
                    UInt#(TLog#(TAdd#(MAX_PARALLEL_HEADS, 1))) next_in_mg = rg_par_head_in_mgroup + 1;
                    UInt#(16) heads_per_mg = rg_parallel_linear_to_blocked
                                               ? rg_par_rows_per_mgroup
                                               : rg_parallel_n;
                    if (extend(next_in_mg) == heads_per_mg) begin
                        rg_par_head_in_mgroup <= 0;
                        // Parallel-accum fill suppresses the per-m-group store
                        // token: the reduced result is read back only after the
                        // drain, and the read self-advances m-groups from
                        // vr_all_row_heads (rg_par_accum_read). Emitting m tokens
                        // here would need m parking slots (only ~2 exist) and would
                        // deadlock for m > 2. Pure parallel (non-accum) still emits.
                        if (!par_accum) begin
                            rg_pending_token_out[0] <= tagged Valid TokenOut {
                                head: tok_head, st: se.new_st, t_st: store_t_st, et: 0 };
                            cnt_tokens_out <= cnt_tokens_out + 1;
                        end
                        rg_parallel_mgroup_idx <= rg_parallel_mgroup_idx + 1;
                        // One matrix fully stored: stop accepting input until the
                        // read drains it (then do_ack resets the counters/table).
                        // Latch this final m-group token's outer stop level and
                        // stream end token so the read terminator re-sums/stamps
                        // them on every repeat, regardless of how the read side
                        // re-drives m-groups (external token, self-issue, replay).
                        if (rg_parallel_mgroup_idx + 1 >= rg_parallel_m) begin
                            rg_par_matrix_buffered <= True;
                            rg_par_matrix_head_st <= se.new_st;
                            rg_par_matrix_et <= rg_data_stream_closed ? 1 : 0;
                        end
                        `PMU_L1(("[%0t] PMU[%0d,%0d] PAR: m-group %0d complete, emitting first ref",
                                 $time, px, py, rg_parallel_mgroup_idx));
                    end else begin
                        rg_par_head_in_mgroup <= next_in_mg;
                    end
                end else begin
                    // dfsim finalize_chunk: the Ref carries the chunk's own
                    // logical level (last tile's t_st) — reduced for a
                    // singleton accumulation terminator (see store_t_st above).
                    //
                    // Token st convention: a PLAIN bufferize emits the
                    // rank-relative chunk-close level (se.new_st = st - rank);
                    // the read re-adds rg_rank (phase8_issue_load_rsp). A
                    // NON-PARALLEL ACCUM terminator token instead carries the
                    // ABSOLUTE reduced level: the drain path emits
                    // np_emit_st = saved_st - 1 (phase7_accum_drain_rsp) and
                    // the read consumes it as-is. A singleton accum terminator
                    // closing through THIS store path must follow the same
                    // absolute convention (tt.st = st_val - 1, set above) --
                    // emitting se.new_st here made the read stamp the
                    // terminator at (st - 1) - rank instead of (st - 1)
                    // (GH #7 residual: lane buffer final st=3 instead of 5).
                    rg_pending_token_out[0] <= tagged Valid TokenOut {
                        head: tok_head,
                        st: singleton_accum_term ? tt.st : se.new_st,
                        t_st: store_t_st, et: 0 };
                    cnt_tokens_out <= cnt_tokens_out + 1;
                end

                if (rg_prefetch_free matches tagged Valid .pf) begin
                    rg_next_free <= tagged Valid pf;
                    rg_current_vp_ref <= rg_prefetch_vp_ref;
                    rg_prefetch_free <= tagged Invalid;
                    rg_prefetch_vp_ref <= tagged Invalid;
                end else
                    rg_next_free <= tagged Invalid;
                rg_head <= tagged Invalid;
                rg_last_written <= tagged Invalid;
                rg_emit_cooldown <= True;
                cnt_lines_written <= cnt_lines_written + 1;
                if (is_local && loc_map.kind == LOC_ONCHIP)
                    cnt_local_lines_written <= cnt_local_lines_written + 1;
                else if (is_local && loc_map.kind == LOC_OFFCHIP)
                    cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                else
                    cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
            end else begin
                rg_last_written <= tagged Valid loc;
                if (!isValid(rg_head))
                    rg_head <= tagged Valid vpLocToRef(loc);
                if (loc.idx >= max_idx) begin
                    if (rg_prefetch_free matches tagged Valid .pf) begin
                        rg_next_free <= tagged Valid pf;
                        rg_current_vp_ref <= rg_prefetch_vp_ref;
                        rg_prefetch_free <= tagged Invalid;
                        rg_prefetch_vp_ref <= tagged Invalid;
                    end else
                        rg_next_free <= tagged Invalid;
                    cnt_lines_written <= cnt_lines_written + 1;
                    if (is_local && loc_map.kind == LOC_ONCHIP)
                        cnt_local_lines_written <= cnt_local_lines_written + 1;
                    else if (is_local && loc_map.kind == LOC_OFFCHIP)
                        cnt_offchip_lines_written <= cnt_offchip_lines_written + 1;
                    else
                        cnt_neighbor_lines_written <= cnt_neighbor_lines_written + 1;
                end else
                    rg_next_free <= tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
            end

            // Only a completed page changes the eviction list. Split that
            // case so ordinary tile stores can overlap retirement cleanup.
            //
            // Passthrough is excluded, and that exclusion is a THROUGHPUT fix, not
            // a tidy-up. ec_write plus the fifo_ec_patch enqueue put the eviction
            // bookkeeping in phase7_store's own readiness, and it lands on the last
            // frame of every set. Measured cost: a fixed 4-cycle bubble at each
            // 8-frame set crossing -- 8 stores then 4 idle cycles, i.e. 12 cycles
            // per 8 tiles, exactly the 0.66 tiles/cycle a passthrough stream shows
            // once anything has gone down the spill path (GH #63). It is invisible
            // whenever the reader trails the writer by several frames, because the
            // reader is not waiting on the store; it bites precisely in the
            // lockstep regime a cut-through buffer lives in.
            //
            // The list is dead weight here regardless. It exists to choose a victim
            // page to migrate off-chip, and a passthrough page is never a victim:
            // the reader deallocs behind itself, so pages turn over on their own.
            // Absorbing under sustained backpressure does not depend on it either
            // -- phase6_alloc allocates new pages straight from oc_freelist once
            // the on-chip list is empty, so the unbounded-spill contract holds
            // without ever evicting a resident page.
            //
            // The split is scoped to exactly that insert/no-insert choice. The
            // rank test belongs in the split condition, so an out-of-range rank
            // stays with the non-inserting rule, and the inner guard (always
            // true here) carries nosplit only to stop split recursing into the
            // body: the $fatal check, the old-head patch and the
            // evict_head[evict_rank] write (a 9-way case) otherwise multiplied
            // this rule into 152 copies -- 87% of the PMU's generated C++ --
            // without changing any conflict the schedule resolves.
            (* split *)
            if (set_complete && is_local && loc_map.kind == LOC_ONCHIP && !is_accum_fill
                && !rg_passthrough
                && effectiveEvictRank() < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
                StopToken evict_rank = effectiveEvictRank();
                (* nosplit *)
                if (evict_rank < fromInteger(valueOf(NUM_EVICT_RANKS))) begin
                    if (isValid(ec_member.sub(ec_idx(loc_map.set)))
                        || evict_head[evict_rank] == tagged Valid loc_map.set)
                        $fatal(1, "duplicate local eviction membership");
                    ec_member.upd(ec_idx(loc_map.set), tagged Valid loc.vp);
                    ec_write(loc_map.set, EvictListEntry {
                        vp: loc.vp,
                        rank: evict_rank,
                        next_set: evict_head[evict_rank],
                        prev_set: tagged Invalid
                    });
                    if (evict_head[evict_rank] matches tagged Valid .old_head)
                        fifo_ec_patch.enq(pack(EcPatch {
                            target: old_head,
                            new_prev_set: tagged Valid (tagged Valid loc_map.set),
                            new_next_set: tagged Invalid
                        }));
                    evict_head[evict_rank] <= tagged Valid loc_map.set;
                end
            end

        end
    endrule

    function Action publishParallelAccumResult(StopToken reduced_st, EndToken et);
        action
            rg_accum_reducing <= False;
            // The reduced sub-block this drain just wrote back (portA above) is
            // always committed. But the B2L READ must be triggered only ONCE the
            // WHOLE output matrix is buffered, not on every drain.
            //
            // When the reduce axis sits well above the matrix close (e.g.
            // accum_rank=5 with a deep per-copy structure) rg_accum_filled is set
            // once per matrix, so there is exactly ONE drain per matrix and that
            // drain is the matrix close. But when the reduce axis sits just above
            // the B2L matrix close (config_10: accum_rank=3, matrix close st=2)
            // rg_accum_filled is set per SUB-BLOCK, so there are m*n drains per
            // matrix (8 for config_10). Triggering the read on the first drain
            // starts the strided read before the remaining sub-blocks' heads are
            // captured -> the read reads an incomplete matrix and the PMU wedges.
            //
            // rg_par_matrix_buffered is set during the fill of the matrix's LAST
            // m-group (all heads captured). The matrix-closing drain runs after
            // that fill, so gating the trigger on rg_par_matrix_buffered fires it
            // exactly once -- on the final drain -- for both the single-drain and
            // per-sub-block cases. Intermediate sub-block drains fall through with
            // only their BRAM write-back.
            if (rg_par_matrix_buffered) begin
                // Stream end token rides on the reduce-axis terminator (copy
                // K-1's last tile), not the fill copy, so override the
                // fill-latched rg_par_matrix_et with the drain's.
                rg_par_matrix_et  <= pack(et);
                // Latch the matrix-close stop level for the read terminator,
                // using the SAME head-relative convention the (non-accum) store
                // path uses: head_st = matrix_close_st - eff_rank, where the
                // matrix close seen by the retile is the ACCUMULATOR'S OUTPUT
                // terminator reduced_st = saved_st - 1 (buffer.rs accum_ingest
                // collapses exactly one level: out_st = in_st - 1). The read
                // then emits tt.st = 2 + (head_st - eff_rank) = reduced_st - 2
                // for B2L -- identical to buffer.rs's PmuThenScatter chain,
                // where the scatter strips 3 levels and re-adds 1 at the block
                // tail (terminator = accum_out - 2). Verified against the dfsim
                // trace of the parallelized tiny_linear (GH issue #7): input
                // matrix close st=9 -> accum out 8 -> B2L terminator 6.
                // (The previous code latched drain_st = saved_st - accum_rank
                // + 2 directly, making the terminator re-carry ALL outer input
                // levels: st=8 here, st=4 in the two-stage repro -- so the
                // downstream accumulator never saw its st=2 sub-piece boundary
                // and passed data through unreduced.)
                StopToken par_eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
                rg_par_matrix_head_st <= (reduced_st >= par_eff_rank)
                                             ? reduced_st - par_eff_rank : 0;
                rg_par_accum_read <= True;
                // The parallel accum read spans n_chunks*m sub-blocks, each driven
                // by a ref that loops back (for repeat=0 configs this goes through
                // the interconnect via the RMU "direct" path). The stream end token
                // must ride the ref that drives the FINAL sub-block, NOT this initial
                // trigger: marking the first ref makes the RMU/output handshake tear
                // down to Idle once the first sub-block's data drains, before the
                // rest of the matrix is read -- dropping the remaining data and the
                // data end token (which rides the final data tile, see
                // phase8_issue_load_rsp). The final sub-block's driving ref is marked
                // with et below (chunk-advance / m-group-advance). Only when the
                // whole matrix is a single sub-block (m==1 and one chunk) is this
                // trigger itself the final ref.
                UInt#(16) trig_n_chunks = rg_parallel_linear_to_blocked
                                             ? rg_parallel_n : rg_par_rows_per_mgroup;
                Bool trig_is_only_subblk = (rg_parallel_m <= 1) && (trig_n_chunks <= 1);
                rg_pending_token_out[0] <= tagged Valid TokenOut {
                    head: vpLocToRef(vr_all_row_heads[0]), st: 0, t_st: 0,
                    et: (trig_is_only_subblk ? pack(et) : 0) };
                cnt_tokens_out <= cnt_tokens_out + 1;
            end
        endaction
    endfunction

    rule parallel_singleton_complete (rg_accum_singleton_ready
            && !isValid(rg_pending_token_out[0]) && !rg_emit_cooldown
            && !w_reconfiguring && !w_restoring);
        publishParallelAccumResult(rg_accum_saved_st - 1, 0);
        rg_accum_singleton_ready <= False;
        rg_accum_filled <= False;
        rg_accum_dirty <= False;
    endrule

    function Action publishAccumResult(StopToken st, TileSt t_st, EndToken et);
        action
            // Start at publication so an external token loop's in-flight gap
            // cannot cause an unnecessary spill before its reader starts.
            // This finite grace expires even if the consumer never advances.
            pw_accum_result_published.send();
            rg_pending_token_out[0] <= tagged Valid TokenOut {
                head: rg_accum_head, st: st, t_st: t_st, et: et };
            cnt_tokens_out <= cnt_tokens_out + 1;
        endaction
    endfunction

    function Action issueAccumSlow(VPStorageLoc loc, Tile addend, StopToken st,
                                  TileSt t_st, EndToken et, Bool finish,
                                  Bool rewind_piece, Bool force_close);
        action
            PMUNocMsg request = msgStore(px, py, loc,
                PMUTaggedTile { t: addend, st: st == 0 ? 0 : st - 1,
                    t_st: rg_accum_reduces_t_st ? satSubTileSt(t_st, 1) : t_st,
                    et: et }, tagged Invalid, loc.x, loc.y, False, 0);
            Bool next_head = rg_parallel_active && st >= 2;
            request.operation = force_close
                ? (rg_parallel_active ? NocAccumRetileForce : NocAccumForce)
                : (finish ? (rg_parallel_active ? NocAccumRetileDrain : NocAccumDrain) : NocAccumUpdate);
            request.needs_successor = !finish && !rewind_piece && !next_head;
            if (vpLocIsLocal(loc, px, py))
                accum_local_work.enq(pack(request));
            else
                noc_out_fifo.enq(pack(request));
            vr_accum_pending[rg_accum_issue_slot] <= tagged Valid AccumPending {
                loc: loc, finish: finish, needs_successor: request.needs_successor,
                st: st, et: et };
            vr_accum_completed[rg_accum_issue_slot] <= tagged Invalid;
            rg_accum_issue_slot <= rg_accum_issue_slot + 1;
            if (rg_accum_waiting) cnt_accum_overlap <= cnt_accum_overlap + 1;
            // Only known layout boundaries can advance before acknowledgement.
            // Unknown links and final publication remain completion barriers.
            rg_accum_cursor_blocked <= finish || request.needs_successor;
            if (!finish) begin
                if (rewind_piece) begin
                    rg_accum_cursor <= vpRefToLoc(rg_accum_head, 0);
                    if (rg_parallel_active) rg_accum_head_index <= rg_accum_first_head_index;
                end else if (next_head) begin
                    UInt#(16) next_index = zeroExtend(rg_accum_head_index) + 1;
                    if (next_index >= rg_all_row_head_count)
                        $fatal(1, "parallel accumulator exceeds captured layout heads");
                    rg_accum_cursor <= vr_all_row_heads[next_index];
                    rg_accum_head_index <= truncate(next_index);
                end
            end
            rg_accum_dirty <= True;
        endaction
    endfunction

    // Waiting for a remote completion never excludes serving another issuer.
    Bool accum_address_busy = False;
    for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
        if (vr_accum_pending[i] matches tagged Valid .pending)
            accum_address_busy = accum_address_busy || pending.loc == rg_accum_cursor;

    rule accum_slow_request (!isValid(vr_accum_pending[rg_accum_issue_slot])
            && !rg_accum_cursor_blocked && !accum_address_busy
            && rg_accum_filled && !rg_accum_singleton_ready
            && !rg_accum_bram_pending[1] && !rg_emit_cooldown
            && !w_reconfiguring && !w_restoring
            && (!vpLocIsLocal(rg_accum_cursor, px, py)
                || (!owner_lookup_reserved && w_accum_vp_map.kind == LOC_OFFCHIP))
            &&& rg_accum_rank matches tagged Valid .ar
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.d, .st, .tst}
            &&& d matches tagged Tag_Tile .tile);
        issueAccumSlow(rg_accum_cursor, tile, st, tst, 0,
                       st >= (rg_parallel_active ? ar : npDrain(ar)),
                       st >= (rg_parallel_active ? ar - 1 : npSub(ar)), False);
        rg_last_store_t_st <= tst;
        w_data_in_accept <= True;
    endrule

    function Bool nocHeadIsAccum(Bool ack);
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py
            && (ack ? m.operation == NocAccumAck
                    : m.operation != NocData && m.operation != NocAccumAck
                      && m.operation != NocClose);
    endfunction

    rule accum_receive_request (nocHeadIsAccum(False));
        accum_remote_work.enq(noc_in_fifo.first);
        noc_in_fifo.deq;
    endrule

    rule accum_receive_ack (nocHeadIsAccum(True));
        PMUNocMsg m = unpack(noc_in_fifo.first);
        Bool matched = False;
        for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
            if (vr_accum_pending[i] matches tagged Valid .pending)
                matched = matched || (pending.loc == m.body.loc
                    && m.hdr.origin_x == pending.loc.x && m.hdr.origin_y == pending.loc.y);
        if (!matched) $fatal(1, "unexpected accumulator completion");
        accum_local_done.enq(pack(PMUAccumCompletion {
            target_x: px, target_y: py, loc: m.body.loc, next: m.body.next,
            st: m.body.data.st, t_st: m.body.data.t_st, et: m.body.data.et }));
        noc_in_fifo.deq;
    endrule

    // Completion buffers are independent of memory execution and survive
    // reconfiguration. A full window of compact slots per remote issuer prevents
    // blocked acknowledgements from retaining the owner's execution resource.
    // Completions have a narrow, independent network. Payload backpressure
    // cannot block acknowledgements and hence cannot require a tile queue
    // large enough to absorb every issuer's outstanding window.
    rule accum_send_ack;
        PMUAccumCompletion c = unpack(accum_remote_done.first);
        if (routingDirection(px, py, c.target_x, c.target_y) matches tagged Valid .d) begin
            fifo_out_accum_ack[pack(d)].enq(pack(c));
            accum_remote_done.deq;
        end
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        PMUAccumCompletion c = unpack(fifo_in_accum_ack[d].first);
        rule accum_route_ack (c.target_x != px || c.target_y != py);
            if (routingDirection(px, py, c.target_x, c.target_y) matches tagged Valid .next_dir) begin
                fifo_out_accum_ack[pack(next_dir)].enq(pack(c));
                fifo_in_accum_ack[d].deq;
            end
        endrule
        rule accum_accept_ack (c.target_x == px && c.target_y == py);
            Bool matched = False;
            for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1)
                if (vr_accum_pending[i] matches tagged Valid .pending)
                    matched = matched || pending.loc == c.loc;
            if (!matched) $fatal(1, "unexpected accumulator completion");
            accum_local_done.enq(pack(c));
            fifo_in_accum_ack[d].deq;
        endrule
    end

    // Match by address; admission forbids two outstanding writes to one address.
    // Owners may complete out of order, but publication and slot reuse retire in order.
    rule accum_capture_completion;
        PMUAccumCompletion c = unpack(accum_local_done.first);
        accum_local_done.deq;
        Bool matched = False;
        for (Integer i = 0; i < valueOf(AccumWindow); i = i + 1) begin
            if (vr_accum_pending[i] matches tagged Valid .pending &&& pending.loc == c.loc) begin
                if (isValid(vr_accum_completed[i])) $fatal(1, "duplicate accumulator completion");
                vr_accum_completed[i] <= tagged Valid c;
                matched = True;
            end
        end
        if (!matched) $fatal(1, "accumulator completion location mismatch");
    endrule

    // Make the pending-window invariant explicit to the scheduler: retirement
    // cannot coincide with resident accumulation, which requires an empty window.
    rule accum_complete (rg_accum_waiting
            &&& vr_accum_pending[rg_accum_retire_slot] matches tagged Valid .pending
            &&& vr_accum_completed[rg_accum_retire_slot] matches tagged Valid .c
            &&& (!pending.finish || !isValid(rg_pending_token_out[0])));
        vr_accum_pending[rg_accum_retire_slot] <= tagged Invalid;
        rg_accum_retire_slot <= rg_accum_retire_slot + 1;
        if (pending.finish) begin
            if (rg_parallel_active)
                publishParallelAccumResult(pending.st - 1, pending.et);
            else
                publishAccumResult(c.st, c.t_st, c.et);
            rg_accum_filled <= False;
            rg_accum_dirty <= False;
            rg_accum_cursor_blocked <= False;
            rg_emit_cooldown <= isValid(rg_pending_nk_none_on[0])
                                || isValid(rg_pending_nk_none_oc[0]);
        end else if (pending.needs_successor) begin
            if (c.next matches tagged Valid .next_loc) rg_accum_cursor <= next_loc;
            else $fatal(1, "accumulator addend exceeds buffered piece");
            rg_accum_cursor_blocked <= False;
        end
    endrule

    // Give ordinary local work an admission opportunity after each peer
    // burst. With no peer traffic, the resident pipeline is unchanged.
    rule accum_owner_yield (rg_accum_owner_state == ACCUM_OWNER_IDLE && rg_owner_yield);
        rg_owner_yield <= False;
    endrule

    rule accum_owner_start (rg_accum_owner_state == ACCUM_OWNER_IDLE && owner_lookup_reserved
            && rg_v2p_inited
            && !rg_evicting && !rg_evict_bram_pending
            && !oc_read_active && !rg_accum_bram_pending[1]
            && !rg_load_bram_pending[1] && !rg_nbr_bram_pending[0]
            && !w_reconfiguring && !w_restoring);
        if (!vpLocIsLocal(owner_next_request.body.loc, px, py)
            || !isValid(w_accum_vp_entry))
            $fatal(1, "atomic update of an unowned or unmapped page");
        rg_owner_request <= owner_next_request;
        rg_owner_mapping <= w_accum_vp_map;
        rg_owner_local <= !owner_next_remote;
        if (owner_next_remote) accum_remote_work.deq;
        else accum_local_work.deq;
        rg_owner_prefer_remote <= !owner_next_remote;
        rg_owner_latency <= fromInteger(valueOf(OFFCHIP_LATENCY));
        rg_owner_burst <= 0;
        rg_owner_forwarded <= tagged Invalid;
        rg_accum_owner_state <= w_accum_vp_map.kind == LOC_OFFCHIP
            ? ACCUM_OWNER_LATENCY : ACCUM_OWNER_READ;
    endrule

    // Fire only on a violation. An unconditional no-op assertion rule can
    // otherwise win scheduling conflicts and prevent legal owner execution.
    rule check_accum_owner_ownership (rg_accum_owner_state != ACCUM_OWNER_IDLE
            && ((rg_owner_mapping.kind == LOC_OFFCHIP && oc_read_active)
                || (rg_owner_mapping.kind == LOC_ONCHIP
                    && (rg_load_bram_pending[1] || rg_nbr_bram_pending[0]
                        || rg_accum_bram_pending[1]))));
        if (rg_owner_mapping.kind == LOC_OFFCHIP && oc_read_active)
            $fatal(1, "simultaneous off-chip reader and accumulator ownership");
        if (rg_owner_mapping.kind == LOC_ONCHIP
            && (rg_load_bram_pending[1] || rg_nbr_bram_pending[0] || rg_accum_bram_pending[1]))
            $fatal(1, "simultaneous SRAM reader and accumulator owner execution");
    endrule

    rule accum_owner_latency (rg_accum_owner_state == ACCUM_OWNER_LATENCY);
        if (rg_owner_latency <= 1)
            rg_accum_owner_state <= ACCUM_OWNER_READ;
        else
            rg_owner_latency <= rg_owner_latency - 1;
    endrule

    function Maybe#(VPStorageLoc) accumSuccessor(VPStorageLoc loc, NextKind nk,
                                                VPReference next_page, LocKind kind);
        if (nk == NEXT_FRAME && loc.idx < frpsMaxIdx(kind))
            return tagged Valid vpRefToLoc(vpLocToRef(loc), loc.idx + 1);
        else if (nk == NEXT_SET)
            return tagged Valid vpRefToLoc(next_page, 0);
        else
            return tagged Invalid;
    endfunction

    // An owner can act on a frame once its link has committed and, when the
    // requester needs it, the successor is known.
    function Bool ownerFrameReady(PMUNocMsg request, NextKind nk, Maybe#(VPStorageLoc) successor) =
        nk != NEXT_PENDING && (!request.needs_successor || isValid(successor));

    // GH #82: like phase7_store in #77, a rule that fires without acting still
    // wins arbitration. An on-chip owner waiting for a successor link must not
    // block retirement (drain_pending_ack_dealloc) or accumulation issue.
    rule accum_owner_read (rg_accum_owner_state == ACCUM_OWNER_READ
            && !w_rt_portb_in_flight
            && (rg_owner_mapping.kind == LOC_ONCHIP
                ? ownerFrameReady(rg_owner_request, accum_metadata_kind,
                      accumSuccessor(rg_owner_request.body.loc, accum_metadata_kind,
                                     accum_metadata_next, LOC_ONCHIP))
                : oc_rd_grant_w));
        VPStorageLoc loc = rg_owner_request.body.loc;
        if (rg_owner_mapping.kind == LOC_ONCHIP) begin
            let addr = onAddr(rg_owner_mapping.set, loc.idx);
            NextKind nk = accum_metadata_kind;
            let next_loc = accumSuccessor(loc, nk,
                accum_metadata_next, LOC_ONCHIP);
            // Links arrive on an independent channel. They must remain able
            // to commit while an owner waits for the requested successor.
            if (ownerFrameReady(rg_owner_request, nk, next_loc)) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False, address: addr, datain: ? });
                rg_owner_next <= next_loc;
                rg_accum_owner_state <= ACCUM_OWNER_RESPONSE;
            end
        end else begin
            let addr = ocAddr(rg_owner_mapping.set, loc.idx);
            oc_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False, address: addr, datain: ? });
            pw_oc_rd_accum.send;
            oc_nk_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False, address: addr, datain: ? });
            oc_np_bram.portB.request.put(BRAMRequest {
                write: False, responseOnWrite: False,
                address: truncate(pack(rg_owner_mapping.set)), datain: ? });
            cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
            rg_accum_owner_state <= ACCUM_OWNER_RESPONSE;
        end
    endrule

    function PMUTaggedTile accumUpdate(PMUTaggedTile old, PMUNocMsg request);
        PMUTaggedTile result = old;
        if (request.operation != NocAccumForce && request.operation != NocAccumRetileForce)
            result.t = add_tile(old.t, request.body.data.t);
        if (request.operation == NocAccumDrain || request.operation == NocAccumForce
            || request.operation == NocAccumRetileDrain || request.operation == NocAccumRetileForce) begin
            // Parallel read reconstructs stop tokens from layout position.
            // Retain its stored block boundaries while updating drain metadata.
            if (request.operation == NocAccumDrain || request.operation == NocAccumForce)
                result.st = request.body.data.st;
            result.t_st = request.body.data.t_st;
            result.et = request.body.data.et;
        end
        return result;
    endfunction

    // These FIFOs are deliberately not bypass FIFOs. Their completions become
    // visible on the cycle after the associated SRAM write has committed.
    function Action depositOwnerResult(PMUTaggedTile result);
        action
            PMUAccumCompletion c = PMUAccumCompletion {
                target_x: rg_owner_request.hdr.origin_x,
                target_y: rg_owner_request.hdr.origin_y,
                loc: rg_owner_request.body.loc, next: rg_owner_next,
                st: result.st, t_st: result.t_st, et: result.et };
            if (rg_owner_local) accum_local_done.enq(pack(c));
            else accum_remote_done.enq(pack(c));
        endaction
    endfunction

    rule accum_owner_response (rg_accum_owner_state == ACCUM_OWNER_RESPONSE);
        if (rg_owner_mapping.kind == LOC_ONCHIP) begin
            let raw <- mem_bram.portB.response.get;
            PMUTaggedTile result = accumUpdate(fromMaybe(unpack(raw), rg_owner_forwarded), rg_owner_request);
            let written_addr = onAddr(rg_owner_mapping.set, rg_owner_request.body.loc.idx);
            mem_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False, address: written_addr, datain: pack(result) });
            depositOwnerResult(result);

            VPStorageLoc next_loc = owner_next_request.body.loc;
            let next_addr = onAddr(w_accum_vp_map.set, next_loc.idx);
            NextKind next_kind = accum_metadata_kind;
            let successor = accumSuccessor(next_loc, next_kind,
                accum_metadata_next, LOC_ONCHIP);
            Bool pipeline = owner_pipeline_slot && owner_lookup_reserved
                && isValid(w_accum_vp_entry) && vpLocIsLocal(next_loc, px, py)
                && w_accum_vp_map.kind == LOC_ONCHIP
                && ownerFrameReady(owner_next_request, next_kind, successor);
            if (pipeline) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False, address: next_addr, datain: ? });
                // BRAM read-during-write behavior is unspecified for the same
                // address. Forward the complete committed value, including tags.
                rg_owner_forwarded <= next_addr == written_addr ? tagged Valid result : tagged Invalid;
                if (next_addr == written_addr) cnt_owner_forwarded <= cnt_owner_forwarded + 1;
                rg_owner_request <= owner_next_request;
                rg_owner_mapping <= w_accum_vp_map;
                rg_owner_next <= successor;
                rg_owner_local <= !owner_next_remote;
                rg_owner_prefer_remote <= !owner_next_remote;
                if (owner_next_remote) accum_remote_work.deq;
                else accum_local_work.deq;
                rg_owner_burst <= rg_owner_burst + 1;
                rg_owner_yield <= False;
                rg_accum_owner_state <= ACCUM_OWNER_RESPONSE;
                cnt_owner_pipelined <= cnt_owner_pipelined + 1;
            end else begin
                rg_owner_yield <= !rg_owner_local;
                rg_accum_owner_state <= ACCUM_OWNER_IDLE;
            end
        end else begin
            let old <- oc_bram.portB.response.get;
            let nk <- oc_nk_bram.portB.response.get;
            let next_page <- oc_np_bram.portB.response.get;
            let next_loc = accumSuccessor(rg_owner_request.body.loc, nk, next_page, LOC_OFFCHIP);
            if (ownerFrameReady(rg_owner_request, nk, next_loc)) begin
                rg_owner_result <= accumUpdate(old, rg_owner_request);
                rg_owner_next <= next_loc;
                rg_accum_owner_state <= ACCUM_OWNER_WRITE;
            end else
                rg_accum_owner_state <= ACCUM_OWNER_READ;
        end
    endrule

    // Off-chip execution keeps its credit-controlled write/commit stages.
    // SRAM writes are issued with the read response above.
    rule accum_owner_write (rg_accum_owner_state == ACCUM_OWNER_WRITE && oc_wr_grant_w);
        oc_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: ocAddr(rg_owner_mapping.set, rg_owner_request.body.loc.idx),
            datain: rg_owner_result });
        pw_oc_wr_accum.send;
        cnt_offchip_tiles_written <= cnt_offchip_tiles_written + 1;
        rg_accum_owner_state <= ACCUM_OWNER_DONE;
    endrule

    // Writeback has committed. Deposit its completion and release the owner
    // before waiting for the network or the local result-token slot.
    rule accum_owner_done (rg_accum_owner_state == ACCUM_OWNER_DONE);
        depositOwnerResult(rg_owner_result);
        rg_owner_yield <= !rg_owner_local;
        rg_accum_owner_state <= ACCUM_OWNER_IDLE;
    endrule

    // ================================================================
    // Accumulate RMW: read-modify-write on stored tiles (subsequent groups)
    // Uses portB for read, portA for write-back so req+rsp can pipeline
    // to achieve 1 tile/cycle throughput (vs 0.5 with single port).
    // ================================================================
    (* preempts = "phase7_accum_rmw_req, phase7_store" *)
    (* preempts = "phase7_accum_rmw_req, phase6b_prefer_onchip" *)
    rule phase7_accum_rmw_req (w_data_in_msg matches tagged Valid .cm
                           &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                           &&& inner_data matches tagged Tag_Tile .tile_data
                           &&& rg_accum_rank matches tagged Valid .ar
                           &&& rg_accum_filled &&& !rg_accum_singleton_ready
                           &&& rg_accum_owner_state == ACCUM_OWNER_IDLE
                           &&& !rg_accum_waiting &&& !owner_lookup_reserved
                           &&& (vpLocIsLocal(rg_accum_cursor, px, py)
                                && w_accum_vp_map.kind == LOC_ONCHIP)
                           &&& st_val < (rg_parallel_active ? ar : npDrain(ar))
                           // No tile carries an end token any more, so a sub-drain
                           // tile is always accumulated here; the forced flush
                           // (buffer.rs force_drain_accum_on_close) is triggered by
                           // the trailing Tag_EndToken beat instead, in
                           // phase7_accum_force_drain_on_end.
                           &&& !rg_evicting
                           &&& !rg_accum_bram_pending[1]
                           &&& !w_reconfiguring &&& !w_restoring);
        // Parallel (blocked) layout walks (set_idx, frame); nonparallel follows
        // the virtual chain. Nonparallel uses the oracle
        // sub-piece boundary (max(ar-2,0)) for the cursor rewind, not rg_rank.
        StopToken eff_rank = rg_parallel_active
                                 ? (rg_parallel_linear_to_blocked ? 1 : 2)
                                 : npSub(ar);
        PMUFrameId frame_idx = rg_accum_cursor.idx;
        PMUSetId phys_set = w_accum_vp_map.set;
        Bit#(ON_ADDR_W) addr = onAddr(phys_set, frame_idx);

        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });

        rg_accum_bram_addr[1]    <= addr;
        // BRAM may return stale data on a same-address read/write. Carry the
        // just-written value with this request and use it at response time.
        rg_accum_forwarded[1] <= accumForwardedValue(addr);
        rg_accum_incoming_tile[1] <= tile_data;
        rg_accum_bram_pending[1] <= True;
        rg_accum_is_drain[1]     <= False;
        rg_accum_dirty           <= True;
        // Accum tiles never reach phase7_store, so latch t_st here too: an
        // end-token-forced drain has no tile of its own to inherit it from.
        rg_last_store_t_st       <= t_st_val;

        StopEval se = processStopToken(st_val, eff_rank);
        Bool rewind_piece = rg_parallel_active ? st_val >= ar - 1 : se.emit;
        if (rewind_piece) begin
            rg_accum_cursor <= vpRefToLoc(rg_accum_head, 0);
            if (rg_parallel_active)
                rg_accum_head_index <= rg_accum_first_head_index;
        end else if (rg_parallel_active && se.emit) begin
            UInt#(16) next_head = zeroExtend(rg_accum_head_index) + 1;
            if (next_head >= rg_all_row_head_count)
                $fatal(1, "parallel accumulator exceeds captured layout heads");
            rg_accum_cursor <= vr_all_row_heads[next_head];
            rg_accum_head_index <= truncate(next_head);
        end else begin
            // Pooled pages derive frame links from their exact length;
            // only head/tail metadata is initialized in SRAM.
            NextKind nk = rg_small_ready
                ? (frame_idx == truncate(rg_small_length - 1) ? NEXT_NONE : NEXT_FRAME)
                : accum_metadata_kind;
            if (nk == NEXT_FRAME)
                rg_accum_cursor <= vpRefToLoc(vpLocToRef(rg_accum_cursor), frame_idx + 1);
            else if (nk == NEXT_SET)
                rg_accum_cursor <= vpRefToLoc(accum_metadata_next, 0);
            else
                $fatal(1, "accumulator addend exceeds buffered piece");
        end

        `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM RMW REQ pos=%0d set=%0d frame=%0d st=%0d",
                 $time, px, py, rg_accum_cursor.idx, phys_set, frame_idx, st_val));
        w_data_in_accept <= True;
    endrule

    (* preempts = "phase7_accum_rmw_rsp, phase7_store" *)
    rule phase7_accum_rmw_rsp (rg_accum_bram_pending[0] &&& !rg_accum_is_drain[0]);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile old_tt = fromMaybe(unpack(raw), rg_accum_forwarded[0]);
        Tile new_t = add_tile(old_tt.t, rg_accum_incoming_tile[0]);
        PMUTaggedTile result_tt = PMUTaggedTile {
            t: new_t, st: old_tt.st, t_st: old_tt.t_st, et: old_tt.et };
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: rg_accum_bram_addr[0],
            datain: pack(result_tt)
        });
        rg_accum_bram_pending[0] <= False;
        w_accum_forward <= tagged Valid tuple2(rg_accum_bram_addr[0], result_tt);
        // End-token forced drains retain their conservative writeback guard.
        w_accum_wb.send();
    endrule

    // ================================================================
    // Accumulate drain: final RMW + token emission
    // Uses portB for read, portA for write-back (same as RMW above).
    // ================================================================
    (* preempts = "phase7_accum_drain_req, phase7_store" *)
    (* preempts = "phase7_accum_drain_req, phase6b_prefer_onchip" *)
    (* preempts = "phase7_accum_drain_req, apply_pending_nk_none" *)
    rule phase7_accum_drain_req (w_data_in_msg matches tagged Valid .cm
                             &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
                             &&& inner_data matches tagged Tag_Tile .tile_data
                             &&& rg_accum_rank matches tagged Valid .ar
                             &&& rg_accum_filled &&& !rg_accum_singleton_ready
                             &&& rg_accum_owner_state == ACCUM_OWNER_IDLE
                             &&& !rg_accum_waiting &&& !owner_lookup_reserved
                             &&& (vpLocIsLocal(rg_accum_cursor, px, py)
                                  && w_accum_vp_map.kind == LOC_ONCHIP)
                             // Drain on the stop-token trigger. The end-token arm
                             // (buffer.rs force_drain_accum_on_close) now lives in
                             // phase7_accum_force_drain_on_end, because the end
                             // token no longer rides a data tile.
                             &&& st_val >= (rg_parallel_active ? ar : npDrain(ar))
                             &&& !rg_evicting
                             &&& !rg_emit_cooldown
                             // Parallel-accum fill suppresses per-m-group tokens,
                             // so the slot is free here and the drain_rsp emits the
                             // single read trigger into it. Don't gate on the slot
                             // for the parallel path (non-parallel still emits its
                             // drain token from that slot, so it keeps the guard).
                             &&& (rg_parallel_active || !isValid(rg_pending_token_out[0]))
                             &&& !rg_accum_bram_pending[1]
                             &&& !w_reconfiguring &&& !w_restoring);
        PMUFrameId frame_idx = rg_accum_cursor.idx;
        PMUSetId phys_set = w_accum_vp_map.set;
        Bit#(ON_ADDR_W) addr = onAddr(phys_set, frame_idx);

        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });

        rg_accum_bram_addr[1]     <= addr;
        rg_accum_forwarded[1]     <= accumForwardedValue(addr);
        rg_accum_incoming_tile[1] <= tile_data;
        // Forced (end-token) drain: the trigger tile sits BELOW the drain
        // threshold, so substitute the virtual trigger buffer.rs uses
        // (st = drain threshold + 1); the drain response's np_emit_st =
        // saved_st - 1 then lands on npDrain(ar) = ar, matching dfsim's
        // force_drain_accum_on_close (last.st = accum_rank_df - 1).
        StopToken np_thresh = npDrain(ar);
        Bool forced = !rg_parallel_active && st_val < np_thresh;
        rg_accum_saved_st      <= forced ? (np_thresh + 1) : st_val;
        rg_accum_saved_t_st    <= t_st_val;
        rg_accum_saved_et      <= rg_data_stream_closed ? 1 : 0;
        rg_accum_bram_pending[1] <= True;
        rg_accum_is_drain[1]      <= True;
        rg_accum_dirty            <= False;

        `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM DRAIN REQ pos=%0d st=%0d",
                 $time, px, py, rg_accum_cursor.idx, st_val));

        rg_accum_filled <= False;
        rg_accum_singleton_ready <= False;
        rg_accum_head_index <= 0;
        rg_accum_first_head_index <= 0;
        w_data_in_accept <= True;
    endrule

    (* preempts = "phase7_accum_drain_rsp, phase7_store" *)
    rule phase7_accum_drain_rsp (rg_accum_bram_pending[0] &&& rg_accum_is_drain[0]);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile old_tt = fromMaybe(unpack(raw), rg_accum_forwarded[0]);
        Tile new_t = add_tile(old_tt.t, rg_accum_incoming_tile[0]);

        StopToken drain_st = rg_accum_saved_st - fromMaybe(0, rg_accum_rank) + 2;
        StopEval se = processStopToken(drain_st, rg_rank);
        // Non-parallel accumulator collapses EXACTLY the reduced level and passes
        // everything above through (oracle: out_st = in_st - 1). The parallel
        // path keeps its drain_st-based outer_boost transform below.
        StopToken np_emit_st = (rg_accum_saved_st >= 1) ? (rg_accum_saved_st - 1) : 0;
        // dfsim accum_ingest: drained tile inherits the trigger's t_st,
        // decremented when the accumulator collapses a logical dim.
        TileSt drain_t_st = rg_accum_reduces_t_st ? satSubTileSt(rg_accum_saved_t_st, 1) : rg_accum_saved_t_st;
`ifdef CACHE_PMU_TRACE
        $display("[BPMU x=%0d y=%0d DRAIN] saved_st=%0d saved_t_st=%0d emit=%0d drain_t_st=%0d reduces=%0d",
                 px, py, rg_accum_saved_st, rg_accum_saved_t_st, np_emit_st,
                 drain_t_st, pack(rg_accum_reduces_t_st));
`endif
        // Parallel B2L: keep the stored blocked stop token (like the RMW path and
        // a non-accum B2L store) so the strided read sees an identical layout;
        // the read engine derives output stop tokens from position. Non-parallel
        // accum collapses the reduced level into the stored st (se.new_st).
        StopToken store_back_st = rg_parallel_active ? old_tt.st : np_emit_st;
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: rg_accum_bram_addr[0],
            datain: pack(PMUTaggedTile { t: new_t, st: store_back_st, t_st: drain_t_st, et: rg_accum_saved_et })
        });

        `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM DRAIN RSP drain_st=%0d emit_st=%0d par=%0d",
                 $time, px, py, drain_st, se.new_st, rg_parallel_active));

        if (rg_parallel_active) begin
            publishParallelAccumResult(np_emit_st, rg_accum_saved_et);
        end else begin
            publishAccumResult(np_emit_st, drain_t_st, rg_accum_saved_et);
        end
        // Drain rewrites the accumulated value, not its links. If the fill
        // already committed every pending NEXT_NONE, there is no metadata work
        // for an extra cooldown cycle. Keep the parallel path unchanged.
        rg_emit_cooldown <= rg_parallel_active
            || isValid(rg_pending_nk_none_on[0])
            || isValid(rg_pending_nk_none_oc[0]);
        rg_accum_bram_pending[0] <= False;
    endrule

    rule update_accum_reclaim_grace (pw_accum_result_published || rg_accum_reclaim_grace != 0);
        rg_accum_reclaim_grace <= pw_accum_result_published
            ? fromInteger(valueOf(AccumReclaimCycles)) : rg_accum_reclaim_grace - 1;
    endrule

    // ================================================================
    // Issue local load (BRAM: split into req + rsp)
    // ================================================================

    Wire#(Bool) start_offchip_latency <- mkDWire(False);
    // Reconstruct retile metadata independently of the storage tier.
    function PMUTaggedTile stampParallelTile(PMUTaggedTile tt,
            UInt#(16) tile_in_chunk, UInt#(16) row_in_mgroup,
            UInt#(16) chunk_col, UInt#(16) mgroup_idx);
            UInt#(16) max_heads = rg_parallel_linear_to_blocked
                                     ? rg_par_rows_per_mgroup
                                     : rg_parallel_n;
            Bool is_last_tile_in_chunk =
                (tile_in_chunk + 1 == rg_par_cols_per_chunk);
            Bool is_last_head = (row_in_mgroup + 1 == max_heads);

            Bool is_last_cc = (chunk_col + 1 ==
                               (rg_parallel_linear_to_blocked ? rg_parallel_n
                                                              : rg_par_rows_per_mgroup));
            // The m-group index increments globally across every block (matrix)
            // in the stream and is used as-is for head addressing. "Last m-group"
            // must be evaluated PER BLOCK, otherwise it only ever fires for the
            // first block and every subsequent matrix loses its terminator
            // (observed: block 0 ends st=4, later blocks max out at st=3, the
            // stream-end token never appears, and the consumer deadlocks).
            UInt#(16) mg_in_block = (rg_parallel_m == 0)
                                       ? mgroup_idx
                                       : (mgroup_idx % rg_parallel_m);
            Bool is_last_mg = (mg_in_block + 1 == rg_parallel_m);

            // Re-sum the outer-dimension stop token onto the block terminator.
            // The reblock's internal terminator (st=4 for L2B, st=2 for B2L)
            // already represents the matrix boundary. The matrix-boundary head
            // carries that same boundary at level == eff_rank, plus one extra
            // level for every outer dimension that also closes here. So the
            // additional outer levels to re-sum are head_st - eff_rank (a pure
            // matrix boundary contributes 0; the stream end and higher outer
            // boundaries contribute 1, 2, ...). eff_rank is the parallel
            // head-capture rank (1 for L2B, 2 for B2L), matching phase7_store.
            StopToken eff_rank = rg_parallel_linear_to_blocked ? 1 : 2;
            // Outer boost is sourced from the store-latched matrix outer level so
            // it survives every read-side synthetic re-drive (replay/self-issue),
            // which would otherwise present st=0 for the terminator's m-group.
            StopToken outer_boost = (rg_par_matrix_head_st >= eff_rank)
                                        ? (rg_par_matrix_head_st - eff_rank) : 0;

            if (rg_parallel_linear_to_blocked) begin
                if (is_last_tile_in_chunk && is_last_head && is_last_cc && is_last_mg)
                    tt.st = 4 + outer_boost;
                else if (is_last_tile_in_chunk && is_last_head && is_last_cc)
                    tt.st = 3;
                else if (is_last_tile_in_chunk && is_last_head)
                    tt.st = 2;
                else if (is_last_tile_in_chunk)
                    tt.st = 1;
                else
                    tt.st = 0;
            end else begin
                // Blocked-to-linear: row-major output, matrix terminator is
                // st=2 (st=1 = end of row). Same per-block + outer re-summing
                // logic as L2B: is_last_mg is block-relative and the outer
                // boundary level is re-added on the matrix terminator.
                if (is_last_tile_in_chunk && is_last_head && is_last_cc && is_last_mg)
                    tt.st = 2 + outer_boost;
                else if (is_last_tile_in_chunk && is_last_head)
                    tt.st = 1;
                else
                    tt.st = 0;
            end

            Bool is_terminator =
                is_last_tile_in_chunk && is_last_head && is_last_cc && is_last_mg;
            Bool is_last_repeat = (rg_internal_repeat_max == 0)
                || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);

            // Repeat-promote: a section terminator (the tile carrying
            // st >= rg_repeat_rank; every interior tile of a section has
            // st < rg_repeat_rank) is FLATTENED down to exactly rg_repeat_rank
            // on every non-final pass -- even if its natural (no-repeat)
            // value is higher, e.g. this section also closes an outer
            // dimension (matrix boundary, outer_boost) -- because that outer
            // closure hasn't really happened yet; the section is about to
            // repeat. Only on the section's OWN FINAL pass does the
            // terminator show its true natural value + 1, the +1
            // representing the repeat dimension itself now also closing on
            // top of whatever outer levels the natural value already
            // represents. Mirrors elasticy-rust-sim's smu.rs
            // (parallel_l2b_repeat_promote_rank3_splits_intramatrix_sections),
            // itself verified byte-for-byte against hwsim-df's dfsim
            // reference for this exact PMU0 production config.
            if (rg_repeat_promotes && tt.st >= rg_repeat_rank) begin
                if (is_last_repeat)
                    tt.st = tt.st + 1;
                else
                    tt.st = rg_repeat_rank;
            end

            // Stamp the data-path end token on the true final tile of the
            // stream: the matrix terminator (all is_last_* true), on the last
            // repeat. Use the latched stream et (rg_par_matrix_et) because
            // matrix-level replays re-drive m-groups with et=0. Every other
            // parallel tile is forced to et=0, overriding any stored et that
            // landed on a permuted tile when the data was stored.
            tt.et = (is_terminator && is_last_repeat) ? rg_par_matrix_et : 0;
        return tt;
    endfunction

    // Advance the retile traversal. A row switch returns the current location
    // as a continuation marker; Invalid marks the end of a parallel section.
    function ActionValue#(Tuple2#(Maybe#(VPStorageLoc), Bool)) advanceParallelRead(
            VPStorageLoc loc, Maybe#(VPStorageLoc) nxt, Bool remote_stream, Bool local_pipeline);
        actionvalue
            Maybe#(VPStorageLoc) logical_next = nxt;
            Bool line_done = False;
            UInt#(16) next_tile = rg_pr_tile_in_chunk + 1;
            Bool row_done = (next_tile == rg_par_cols_per_chunk);
            rg_pr_tile_in_chunk <= row_done ? 0 : next_tile;
            UInt#(16) max_heads = rg_parallel_linear_to_blocked
                                     ? rg_par_rows_per_mgroup : rg_parallel_n;
            if (row_done) begin
                Vector#(MAX_PARALLEL_HEADS, VPStorageLoc) upd_heads = rg_parallel_heads;
                if (nxt matches tagged Valid .nloc)
                    upd_heads[rg_pr_row_in_mgroup] = nloc;
                rg_parallel_heads <= upd_heads;
                UInt#(16) next_row = rg_pr_row_in_mgroup + 1;
                if (next_row == max_heads) begin
                    rg_pr_row_in_mgroup <= 0;
                    rg_next_pending_load <= tagged Invalid;
                    logical_next = tagged Invalid;
                    line_done = True;
                end else begin
                    rg_pr_row_in_mgroup <= next_row;
                    rg_next_pending_load <= tagged Valid rg_parallel_heads[next_row];
                    logical_next = tagged Valid loc;
                end
            end else begin
                if (nxt matches tagged Valid .nloc
                    &&& !remote_stream
                    &&& (vpLocSamePage(nloc, loc)
                         || (local_pipeline && vpLocIsLocal(nloc, px, py))))
                    rg_next_pending_load <= nxt;
                else begin
                    rg_next_pending_load <= tagged Invalid;
                    line_done = True;
                end
            end
            return tuple2(logical_next, line_done);
        endactionvalue
    endfunction

    // Re-arms the off-chip latency countdown when a set read CONTINUES to its
    // next frame (nk == NEXT_FRAME). Without this, only the FIRST frame of an
    // off-chip set is ever delivered: the two start sites above/below are
    // guarded by !oc_read_active, and phase9_offchip_bram_issue only fires at
    // lat_rem == 1, so after the first response lat_rem parks at 0 with
    // oc_read_active still True and the reader wedges forever (GH issue #2:
    // the AccumLogicalTile scratch PMU froze mid-echo the moment its backlog
    // spilled past the 1024-tile on-chip capacity).
    PulseWire pw_ofc_chain_next_frame <- mkPulseWire;

    rule count_chained_chunks (pw_chunk_chained || pw_chained_chunk_retired);
        rg_chained_chunks <= rg_chained_chunks
                            + (pw_chunk_chained ? 1 : 0)
                            - (pw_chained_chunk_retired ? 1 : 0);
    endrule

    function PMUReadReq issueContext();
        return fromMaybe(fromMaybe(?, rg_next_to_dequeue), rg_chained_issue_context);
    endfunction

    // A short chunk can reach terminal issuance just before its next token.
    // Give lookahead at most two cycles to catch up, without waiting when an
    // ordinary stream's End is already arriving. The bound lets a feedback
    // producer observe this result before it supplies another chunk.
    Bool small_input_closing = False;
    if (w_data_in_msg matches tagged Valid .closing_msg
        &&& closing_msg.body matches tagged Tag_EndToken)
        small_input_closing = True;
    Bool small_terminal = small_accum_collapses
        || (fromMaybe(?, rg_next_pending_load).idx == truncate(rg_small_length - 1));
    Bool small_terminal_waiting = rg_small_ready && small_terminal
        && rg_small_length <= 3 && rg_small_repeats == 1
        && isValid(rg_next_pending_load) && !isValid(rg_token_lookahead_loc)
        && (small_accum_collapses || (!small_input_closing && !isValid(w_accepted_lookahead)))
        && !rg_token_stream_closed && !rg_data_stream_closed && rg_small_read_wait < 2;
    rule small_terminal_delay (small_terminal_waiting && !w_reconfiguring);
        rg_small_read_wait <= rg_small_read_wait + 1;
    endrule

    // Passthrough tail-guard livelock (companion to pt_stall in the body below).
    //
    // phase8_issue_load_req's guard used to test only isValid(rg_next_pending_load);
    // the tail guard was checked inside the body. So once the passthrough reader
    // caught up to the write tail it re-fired EVERY cycle while issuing nothing --
    // and the scheduler lists phase8_issue_load_req as a blocking rule for
    // phase7_accept_data_end_token. The reader therefore spun waiting for an end
    // token whose acceptance its own spinning prevented, and the final tile of every
    // passthrough stream never drained (mkPMUPassthroughStreamTest stalls at 39/40).
    //
    // Hoisting the condition into the guard fixes it: a reader that cannot make
    // progress simply does not fire, leaving the end-token rule free to run. This
    // only removes no-op firings -- when the guard is True the body behaved
    // identically before -- so no other mode's behavior changes.
    //
    // A tail that has not been previewed yet is not stalled: the body reads and
    // emits its payload once (pt_preview) and sets rg_pt_tail_sent. Only after
    // that does the reader wait here, so it still never spins.
    Bool pt_preview_open = !rg_pt_tail_sent && !rg_pt_end_stored;
    Bool pt_issue_stalled = False;
    if (rg_passthrough &&& rg_next_pending_load matches tagged Valid .pt_loc) begin
        VPMapping pt_map = w_pending_load_vp_map;
        if (vpLocIsLocal(pt_loc, px, py) && pt_map.kind == LOC_ONCHIP) begin
            NextKind pt_nk = rg_small_ready
                ? (small_accum_collapses || pt_loc.idx == truncate(rg_small_length - 1)
                       ? NEXT_NONE : NEXT_FRAME)
                : readNextKind(onAddr(pt_map.set, pt_loc.idx));
            Bool pt_tail = !isValid(rg_last_written)
                || (rg_last_written.Valid.x == pt_loc.x
                    && rg_last_written.Valid.y == pt_loc.y
                    && rg_last_written.Valid.vp == pt_loc.vp
                    && rg_last_written.Valid.idx == pt_loc.idx);
            pt_issue_stalled = pt_tail && !(rg_pt_end_stored && pt_nk == NEXT_NONE)
                               && !pt_preview_open;
        end
    end

    Bool issue_load_ready = rg_accum_owner_state == ACCUM_OWNER_IDLE && !owner_lookup_reserved
                            && !pt_issue_stalled
                            && isValid(rg_next_pending_load)
                            && !rg_load_bram_pending[1]
                            && !rg_accum_bram_pending[1]
                            && !rg_nbr_bram_pending[0]
                            && !rg_evict_bram_pending
                            && load_queue.hasReadSpace
                            && !(isValid(rg_oc_nbr_loc)
                                  && vpLocIsLocal(fromMaybe(?, rg_next_pending_load), px, py)
                                  && w_pending_load_vp_map.kind == LOC_OFFCHIP)
                            && !w_reconfiguring && !oc_read_active && configured == CONFIGURED;

    // The pool and general readers share one issue body. Only the pool's
    // terminal wait observes same-cycle data input, so only the general reader
    // may publish a final storage read to same-cycle admission.
    function Action issueLoad(Bool publish_final_read) = action
        rg_small_read_wait <= 0;
        Maybe#(VPStorageLoc) issue_lookahead_loc = rg_token_lookahead_loc;
        Bool issue_lookahead_dealloc = rg_token_lookahead_dealloc;
        StopToken issue_lookahead_st = rg_token_lookahead_st;
        if (!isValid(issue_lookahead_loc)
            && (rg_internal_repeat_max == 0 || rg_loads_initiated == rg_internal_repeat_max)
            && !rg_parallel_active && !isValid(rg_accum_rank) && !rg_passthrough
            &&& w_accepted_lookahead matches tagged Valid .fresh) begin
            issue_lookahead_loc = tagged Valid makeVPLoc(fresh.x, fresh.y, fresh.vp, fresh.idx);
            issue_lookahead_dealloc = fresh.dealloc;
            issue_lookahead_st = fresh.st;
        end


        VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
        Bool is_local = vpLocIsLocal(loc, px, py);
        rg_last_issued_page <= tagged Valid loc;
        `PMU_L1(("[%0t] PMU[%0d,%0d] ISSUE: vp=%0d idx=%0d owner=(%0d,%0d) local=%0d",
                 $time, px, py, loc.vp, loc.idx, loc.x, loc.y, pack(is_local)));
        VPMapping loc_map = is_local ? w_pending_load_vp_map
                                     : VPMapping { kind: LOC_ONCHIP, set: 0 };

        if (is_local && loc_map.kind == LOC_ONCHIP) begin
            NextKind nk_val = rg_small_ready
                ? (small_accum_collapses || loc.idx == truncate(rg_small_length - 1) ? NEXT_NONE : NEXT_FRAME)
                : readNextKind(onAddr(loc_map.set, loc.idx));
            // Passthrough tail guard: never read the current tail frame
            // (rg_last_written) while the stream is still growing -- its NextKind is
            // written by a deferred update and would race the concurrent store. Only
            // once the end-token tile is stored AND the tail's link has settled to
            // NEXT_NONE do we read the final frame (which terminates the read). All
            // non-tail frames are already fully linked (a later frame linked them), so
            // reading them is race-free.
            Bool pt_is_tail = rg_passthrough
                && (!isValid(rg_last_written)
                    || (rg_last_written.Valid.x == loc.x
                        && rg_last_written.Valid.y == loc.y
                        && rg_last_written.Valid.vp == loc.vp
                        && rg_last_written.Valid.idx == loc.idx));
            Bool pt_stall = pt_is_tail && !(rg_pt_end_stored && nk_val == NEXT_NONE);
            // Passthrough tail preview (GH #80). The guard above only protects the
            // tail's LINK; its payload was committed by the store at least a cycle ago
            // and is never written again. So read and emit the payload now, but do not
            // follow or retire the frame: keep rg_next_pending_load on it and read it
            // again once it is linked or the stream has ended. That second read
            // (pt_resolve) takes the ordinary path below, so deallocation, page
            // crossing and the trailing End are unchanged; only its payload is not
            // presented again. Without the preview the newest tile waits for its
            // successor or the data_in End, which deadlocks a Scan feedback loop.
            // After the End has been stored the tail is read the ordinary way.
            Bool pt_preview = pt_stall && pt_preview_open;
            if ((nk_val != NEXT_PENDING && !pt_stall) || pt_preview) begin
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False,
                    address: onAddr(loc_map.set, loc.idx), datain: ?
                });
                rg_load_bram_pending[1] <= True;
                rg_load_saved_nk <= nk_val;
                Bool next_issued = False;
                rg_load_saved_loc <= loc;
                rg_load_saved_pt_preview <= pt_preview;
                rg_load_saved_pt_resolve <= rg_passthrough && rg_pt_tail_sent;
                if (rg_passthrough)
                    rg_pt_tail_sent <= pt_preview;
                rg_pr_saved_tile_in_chunk <= rg_pr_tile_in_chunk;
                rg_pr_saved_row_in_mgroup <= rg_pr_row_in_mgroup;
                rg_pr_saved_chunk_col <= rg_pr_chunk_col;
                rg_pr_saved_mgroup_idx <= rg_pr_read_mgroup_idx;
                rg_pr_saved_reading <= rg_pr_reading;

                Bool req_load_dealloc;
                StopToken req_load_st;
                if (rg_small_ready) begin
                    Bool final_repeat = rg_small_read_iteration == rg_small_repeats;
                    req_load_dealloc = final_repeat && issueContext().dealloc;
                    req_load_st = final_repeat ? issueContext().st : 0;
                end else if (rg_pr_reading) begin
                    // Free storage incrementally AS the parallel read drains:
                    // a row's frames live in one set, so once a read reaches the
                    // row's last frame (nk != NEXT_FRAME -> end-of-set/stream) on
                    // the LAST repeat (earlier repeats must keep the data for
                    // replay), mark dealloc so do_ack frees that set. Deferring
                    // the dealloc to only the very last element of the matrix
                    // (the previous behavior) leaves every other row resident,
                    // which under one-matrix-at-a-time backpressure wedges the
                    // store waiting for space that is never reclaimed.
                    Bool last_rpt_pr = (rg_internal_repeat_max == 0)
                                       || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
                    Bool row_set_ends = (nk_val != NEXT_FRAME);
                    req_load_dealloc = last_rpt_pr && row_set_ends;
                    req_load_st = 0;
                    if (last_rpt_pr) pw_capacity_parallel_issue.send();
                end else if (rg_internal_repeat_max > 0) begin
                    Bool is_last_repeat_load = (rg_loads_initiated == rg_internal_repeat_max);
                    req_load_dealloc = is_last_repeat_load ? rg_repeat_dealloc : False;
                    req_load_st = is_last_repeat_load ? rg_repeat_st : 0;
                end else begin
                    req_load_dealloc = issueContext().dealloc;
                    req_load_st = issueContext().st;
                end
                rg_load_saved_dealloc <= req_load_dealloc;
                rg_load_saved_st <= req_load_st;

                Maybe#(VPStorageLoc) nxt = tagged Invalid;
                if (nk_val == NEXT_FRAME)
                    nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
                else if (nk_val == NEXT_SET) begin
                    VPReference np_ref = mem_np.sub(truncate(pack(loc_map.set)));
                    nxt = tagged Valid vpRefToLoc(np_ref, 0);
                end
                if (!rg_pr_reading && !rg_shuffle && !rg_passthrough
                    && req_load_dealloc && !isValid(nxt)) begin
                    if (publish_final_read) pw_capacity_final_read.send();
                    else pw_capacity_pool_final_read.send();
`ifdef STORAGE_CAPACITY_TRACE
                    $display("[%0t] STORAGE_FINAL_ISSUE[%0d,%0d]", $time, px, py);
`endif
                end
                if (rg_pr_reading) begin
                    let advance <- advanceParallelRead(loc, nxt, False, True);
                    rg_load_saved_nxt <= tpl_1(advance);
                    // Bind the continuation to this response rather than a
                    // global last-issued page that can advance before retirement.
                    if (nxt matches tagged Valid .nloc
                        &&& rg_pr_tile_in_chunk + 1 != rg_par_cols_per_chunk
                        &&& vpLocIsLocal(nloc, px, py))
                        next_issued = True;
                    if (tpl_2(advance)) begin
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end
                end else if (pt_preview) begin
                    // The tail's successor is unknown: stay on this frame.
                    rg_load_saved_nxt <= tagged Invalid;
                end else begin
                    rg_load_saved_nxt <= nxt;
                    if (nxt matches tagged Valid .nloc
                        &&& vpLocIsLocal(nloc, px, py)) begin
                        rg_next_pending_load <= nxt;
                        next_issued = True;
                    end else if (nk_val == NEXT_NONE && rg_small_ready
                                 && rg_small_read_iteration < rg_small_repeats) begin
                        VPStorageLoc head = makeVPLoc(loc.x, loc.y, loc.vp, 0);
                        rg_next_pending_load <= tagged Valid head;
                        rg_chained_issue_context <= tagged Valid issueContext();
                        rg_small_read_iteration <= rg_small_read_iteration + 1;
                        pw_chunk_chained.send();
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end else if (!isValid(nxt) && rg_internal_repeat_max > 0
                                 && rg_loads_initiated < rg_internal_repeat_max) begin
                        rg_next_pending_load <= tagged Valid rg_repeat_base;
                        rg_loads_initiated <= rg_loads_initiated + 1;
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end else if (nk_val == NEXT_NONE
                                 && (rg_internal_repeat_max == 0 || rg_loads_initiated == rg_internal_repeat_max)
                                 && !rg_passthrough && isValid(issue_lookahead_loc)
                                 && rg_chained_chunks < maxBound) begin
                        VPStorageLoc la = fromMaybe(?, issue_lookahead_loc);
                        if (rg_small_ready) rg_small_read_iteration <= 1;
                        Bool la_dealloc = issue_lookahead_dealloc;
                        if (rg_internal_repeat_max > 1) begin
                            rg_repeat_base <= la;
                            rg_repeat_st <= issue_lookahead_st;
                            rg_repeat_dealloc <= issue_lookahead_dealloc;
                            rg_loads_initiated <= 1;
                            la_dealloc = False;
                        end
                        rg_next_pending_load <= tagged Valid la;
                        rg_chained_issue_context <= tagged Valid PMUReadReq {
                            x: la.x, y: la.y, vp: la.vp, idx: la.idx,
                            dealloc: la_dealloc,
                            st: issue_lookahead_st };
                        pw_lookahead_consumed.send();
                        pw_chunk_chained.send();
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end else begin
                        rg_next_pending_load <= tagged Invalid;
                        cnt_local_lines_read <= cnt_local_lines_read + 1;
                        cnt_lines_read <= cnt_lines_read + 1;
                    end
                end
                rg_load_saved_next_issued <= next_issued;
            end
        end else if (is_local && loc_map.kind == LOC_OFFCHIP) begin
            if (oc_rd_grant_w && !oc_read_active
                && rg_accum_owner_state == ACCUM_OWNER_IDLE) begin
                oc_read_active <= True;
                start_offchip_latency <= True;
            end
        end else begin
            let dir = routingDirection(px, py, loc.x, loc.y);
            if (dir matches tagged Valid .dd) begin
                if (fifo_out_req_data[pack(dd)].notFull) begin
                    PMUReqDataMsg req = msgReqLoad(px, py, loc, loc.x, loc.y);
                    if (rg_pr_reading)
                        begin
                        // Remote transport serves at most the remainder of one
                        // physical page. Geometry counters stay16-bit; the
                        // independent eight-frame page-burst limit stays8-bit.
                        UInt#(16) chunk_left = rg_par_cols_per_chunk - rg_pr_tile_in_chunk;
                        UInt#(16) page_left = fromInteger(valueOf(FRAMES_PER_SET)) - zeroExtend(loc.idx);
                        req.body.frame_limit = truncate(min(chunk_left, page_left));
                    end
                    // A release-on-End stream can finish inside a remote page.
                    // Its final store did not carry an in-band stop, so the
                    // owner's next-kind metadata need not terminate that page.
                    if (!rg_pr_reading && rg_release_on_et && rg_data_stream_closed
                        &&& rg_et_last_loc matches tagged Valid .tail
                        &&& vpLocSamePage(loc, tail)) begin
                        req.body.frame_limit = zeroExtend(tail.idx) - zeroExtend(loc.idx) + 1;
                        req.body.discard_successor = True;
                    end
                    fifo_out_req_data[pack(dd)].enq(pack(req));
                    rg_next_pending_load <= tagged Invalid;
                end
            end
        end
    endaction;

    // ConfigReg reader state does not serialize same-cycle admission.
    // Preserve reader priority while granting the off-chip port to one user.
    (* preempts = "accum_owner_start, (phase8_issue_load_req, phase8_issue_load_req_small)" *)
    (* preempts = "(phase8_issue_load_req, phase8_issue_load_req_small), phase7_accum_rmw_req" *)
    (* preempts = "(phase8_issue_load_req, phase8_issue_load_req_small), phase7_accum_drain_req" *)
    rule phase8_issue_load_req (!rg_small_ready && issue_load_ready);
        issueLoad(True);
    endrule

    rule phase8_issue_load_req_small (rg_small_ready && !small_terminal_waiting && issue_load_ready);
        issueLoad(False);
    endrule

    (* preempts = "phase8_issue_load_rsp, phase7_accum_rmw_rsp" *)
    (* preempts = "phase8_issue_load_rsp, phase7_accum_drain_rsp" *)
    rule phase8_issue_load_rsp (rg_load_bram_pending[0] &&& load_buf.notFull);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        VPStorageLoc loc = rg_load_saved_loc;
        NextKind nk_val = rg_load_saved_nk;
        Maybe#(VPStorageLoc) nxt = rg_load_saved_nxt;

        `PMU_L1(("[%0t] PMU[%0d,%0d] LOAD RSP: vp=%0d idx=%0d tile=%h st=%0d nk=%0d",
                 $time, px, py, loc.vp, loc.idx, tt.t, tt.st, nk_val));
        cnt_tiles_loaded <= cnt_tiles_loaded + 1;

        Bool load_dealloc = rg_load_saved_dealloc;
        StopToken load_st = rg_load_saved_st;

        if (rg_pr_saved_reading) begin
            tt = stampParallelTile(tt, rg_pr_saved_tile_in_chunk,
                rg_pr_saved_row_in_mgroup, rg_pr_saved_chunk_col, rg_pr_saved_mgroup_idx);
        end else begin
            if (nk_val == NEXT_NONE && !rg_release_on_et && !rg_passthrough) begin
                // A non-parallel accumulator's drain token already carries the
                // FINAL reduced terminator (saved_st-1, oracle out_st = in_st-1),
                // which can be below the bufferize rank. Emit it directly. A plain
                // bufferize set's terminator instead sits at the bufferize rank,
                // so re-add rg_rank to the token-relative stop level.
                // Release-on-end-token and passthrough store natural stop
                // levels, including the terminator, without reconstruction.
                tt.st = (isValid(rg_accum_rank) && !rg_parallel_active)
                            ? load_st
                            : (rg_rank + load_st);
            end
            // Parallel reads forward the stored t_st unchanged; otherwise
            // apply the dfsim drain promotion.
            tt.t_st = drainTileSt(rg_token_promotes_t_st, load_dealloc, rg_rank, load_st, tt.t_st);
`ifdef CACHE_PMU_TRACE
            $display("[BPMU x=%0d y=%0d RD] meta_st=%0d nk_none=%0d dealloc=%0d rank=%0d accum=%0d promo=%0d -> (%0d,%0d)",
                     px, py, load_st, pack(nk_val == NEXT_NONE), pack(load_dealloc),
                     rg_rank, pack(isValid(rg_accum_rank)),
                     pack(rg_token_promotes_t_st), tt.st, tt.t_st);
`endif
        end

        // A preview computes its payload exactly like the read that later
        // retires the frame, but frees nothing: that read owns the dealloc.
        LoadBufEntry entry = LoadBufEntry {
            data: tt, loc: loc, next: nxt,
            dealloc: load_dealloc && !rg_load_saved_pt_preview,
            next_issued: rg_load_saved_next_issued,
            par_read: rg_pr_saved_reading,
            pt_preview: rg_load_saved_pt_preview,
            pt_resolve: rg_load_saved_pt_resolve
        };
        load_buf.enq(pack(entry));
        rg_load_bram_pending[0] <= False;
    endrule

    rule handle_ofc_latency (start_offchip_latency || pw_ofc_chain_next_frame
                             || oc_read_lat_rem > 0);
        if (start_offchip_latency || pw_ofc_chain_next_frame) begin
            oc_read_lat_rem <= fromInteger(valueOf(OFFCHIP_LATENCY));
        end else if (oc_read_lat_rem > 0 && !(oc_read_active && oc_read_lat_rem == 1 && w_rt_portb_in_flight)) begin
            oc_read_lat_rem <= oc_read_lat_rem - 1;
        end
    endrule

    // ================================================================
    // Accept token
    // ================================================================
    // Non-parallel repeat uses the restart rule + token gating below. Parallel
    // (section) repeat instead replays through the normal token path (do_ack
    // re-emits the section-start ref), so it must NOT gate accept_token; exclude
    // it here.
    Bool repeat_in_progress = (rg_internal_repeat_max > 0
                               && rg_internal_repeat_ctr > 0
                               && rg_internal_repeat_ctr < rg_internal_repeat_max
                               && !rg_parallel_active);

    rule phase8_internal_repeat_restart (!isValid(rg_next_to_dequeue)
                                         && repeat_in_progress
                                         && !rg_parallel_active
                                         && rg_chained_chunks == 0
                                         && rg_loads_initiated <= rg_internal_repeat_ctr
                                         && !w_reconfiguring);
        Bool is_last = (rg_internal_repeat_ctr + 1 == rg_internal_repeat_max);
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: rg_repeat_base.x, y: rg_repeat_base.y,
            vp: rg_repeat_base.vp, idx: 0,
            dealloc: is_last ? rg_repeat_dealloc : False,
            st: rg_repeat_st
        };
        rg_next_pending_load <= tagged Valid rg_repeat_base;
        rg_loads_initiated <= rg_loads_initiated + 1;
    endrule

    // Parallel section repeats are driven through the normal token path: when a
    // section boundary with repeats remaining is hit, do_ack restores the read
    // cursor to the section start and re-emits the section-start ref (self-loop),
    // which the accept-token rules below consume to replay the section.

    rule phase8_accept_token (!w_reconfiguring && !isValid(rg_next_to_dequeue)
                              && !isValid(rg_token_lookahead_loc)
                              && !repeat_in_progress
                              && !rg_pr_reading
                              && !rg_accum_reducing
                              && !rg_passthrough
                              &&& w_token_in_msg matches tagged Valid .cm
                              &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .*}
                              &&& inner_data matches tagged Tag_Ref {.addr, .dealloc});
        VPReference head_ref = unpack(truncate(addr));
        if (rg_small_ready) rg_small_read_iteration <= 1;
        rg_chained_issue_context <= tagged Invalid;
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_IN: head vp=%0d at (%0d,%0d) st=%0d dealloc=%0d",
                 $time, px, py, head_ref.vp, head_ref.x, head_ref.y, st_val, dealloc));
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);

        if (rg_parallel_active) begin
            UInt#(16) heads_per_mg = rg_parallel_linear_to_blocked
                                        ? rg_par_rows_per_mgroup
                                        : rg_parallel_n;
            UInt#(16) base_wide = rg_pr_read_mgroup_idx * heads_per_mg;
            UInt#(TLog#(MAX_PARALLEL_HEADS)) base = truncate(base_wide);

            Vector#(MAX_PARALLEL_HEADS, VPStorageLoc) heads;
            if (rg_pr_chunk_col == 0) begin
                heads = replicate(?);
                for (Integer i = 0; i < valueOf(MAX_PARALLEL_HEADS); i = i + 1)
                    if (fromInteger(i) < heads_per_mg)
                        heads[i] = snapshotRowHead(base + fromInteger(i));
                rg_parallel_heads <= heads;
            end else begin
                heads = rg_parallel_heads;
            end

            VPStorageLoc first_head = heads[0];
            rg_next_pending_load <= tagged Valid first_head;
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: first_head.x, y: first_head.y, vp: first_head.vp, idx: 0,
                dealloc: False, st: 0
            };
            rg_pr_reading <= True;
            rg_pr_row_in_mgroup <= 0;
            rg_pr_tile_in_chunk <= 0;
            rg_pr_need_row_switch <= False;
            rg_pr_saved_heads <= heads;
            // Snapshot the start of a fresh repeat section so it can be replayed.
            if (rg_par_new_section) begin
                rg_sect_start_heads <= heads;
                rg_sect_start_chunk_col <= rg_pr_chunk_col;
                rg_sect_start_mgroup <= rg_pr_read_mgroup_idx;
                rg_par_new_section <= False;
            end
            // (Matrix outer stop level and stream end token are latched at store
            // time into rg_par_matrix_head_st / rg_par_matrix_et; the read side
            // no longer captures them, so synthetic re-drives cannot zero them.)
            `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: starting m-group %0d, chunk_col %0d",
                     $time, px, py, rg_pr_read_mgroup_idx, rg_pr_chunk_col));
        end else begin
            rg_next_pending_load <= tagged Valid head_loc;
            Bool effective_dealloc = dealloc;
            if (rg_internal_repeat_max > 1) begin
                rg_repeat_base <= head_loc;
                rg_repeat_st <= st_val;
                rg_repeat_dealloc <= dealloc;
                rg_loads_initiated <= 1;
                effective_dealloc = False;
            end
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: head_ref.x, y: head_ref.y, vp: head_ref.vp, idx: 0,
                dealloc: effective_dealloc, st: st_val
            };
        end
        w_token_in_accept <= True;
        cnt_tokens_in <= cnt_tokens_in + 1;
    endrule

    rule commit_lookahead (!w_reconfiguring);
        if (pw_lookahead_consumed)
            rg_token_lookahead_loc <= tagged Invalid;
        else if (w_accepted_lookahead matches tagged Valid .req) begin
            rg_token_lookahead_loc <= tagged Valid makeVPLoc(req.x, req.y, req.vp, req.idx);
            rg_token_lookahead_st <= req.st;
            rg_token_lookahead_dealloc <= req.dealloc;
        end
    endrule

    (* preempts = "phase8_accept_token, phase8_accept_token_lookahead" *)
    rule phase8_accept_token_lookahead (
            (isValid(rg_next_to_dequeue) || repeat_in_progress || rg_chained_chunks > 0)
            && !isValid(rg_token_lookahead_loc)
            && !rg_accum_reducing
            && !rg_passthrough
            &&& w_token_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .*}
            &&& inner_data matches tagged Tag_Ref {.addr, .dealloc}
            &&& !w_reconfiguring
            &&& configured == CONFIGURED);
        VPReference head_ref = unpack(truncate(addr));
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);
        w_accepted_lookahead <= tagged Valid PMUReadReq {
            x: head_loc.x, y: head_loc.y, vp: head_loc.vp, idx: 0,
            st: st_val, dealloc: dealloc };
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_LOOKAHEAD: vp=%0d at (%0d,%0d) st=%0d",
                 $time, px, py, head_ref.vp, head_ref.x, head_ref.y, st_val));
        w_token_in_accept <= True;
        cnt_tokens_in <= cnt_tokens_in + 1;
    endrule

    // ================================================================
    // End-token beats
    // ================================================================
    // The end token arrives as its own Tag_EndToken message trailing the last data
    // element. These rules are what keeps the channel from wedging: every other
    // input rule matches Tag_Data + (Tag_Tile|Tag_Ref), and w_data_in_accept /
    // w_token_in_accept are only ever asserted inside those, so an unmatched body
    // would sit in the DWire forever -- and also pin isBusyStoring() at True.

    // Does the trailing end token still have to flush an accumulator?  Partials
    // sat below the drain threshold, so no rank trigger ever fired for them
    // A parallel accumulator also needs this when End closes a completed
    // fill or update contribution without an in-band reduction terminator.
    Bool et_needs_force_drain = isValid(rg_accum_rank) && rg_accum_filled
                                && !rg_accum_singleton_ready && rg_accum_dirty;

    // Does the trailing end token still have to close an open chunk?
    // For release-on-end-token (r=inf), no in-band stop closes the chunk
    // unless st==maxBound. For finite rank, Flatten/stream-end can replace
    // the outermost stop token with Tag_EndToken, leaving rg_head valid.
    Bool et_needs_release_close = !rg_passthrough && !isValid(rg_accum_rank)
                                  && !rg_parallel_active && !rg_release_closed
                                  && isValid(rg_head);

    (* preempts = "phase7_accept_data_end_token, phase7_store" *)
    (* preempts = "accum_owner_start, phase7_accept_data_end_token" *)
    rule phase7_accept_data_end_token (
            rg_accum_owner_state == ACCUM_OWNER_IDLE && !rg_accum_waiting && !rg_accum_singleton_ready && !rg_shuffle &&&
            w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken
            &&& !w_reconfiguring &&& !w_restoring
            // Only take the beat once we can also do whatever it triggers, so the
            // flush/close cannot be silently dropped.
            &&& (!et_needs_force_drain
                 || (!rg_evicting && !rg_emit_cooldown && !rg_accum_bram_pending[1]
                     && (!vpLocIsLocal(rg_accum_tail, px, py) || w_accum_tail_map.kind == LOC_ONCHIP || !oc_read_active)
                     && !w_accum_wb && !isValid(rg_pending_token_out[0])))
            &&& (!et_needs_release_close || !isValid(rg_pending_token_out[0])));

        if (rg_small_requested && rg_small_store_idx != 0)
            $fatal(1, "small-chunk size_hint mismatch: End in partial chunk");
        w_data_in_accept    <= True;
        rg_data_stream_closed <= True;
        // The read side needs the FINAL stored tile's location: `dealloc` marks the
        // last read of every chunk, and the per-tile et bit used to narrow that to
        // the last chunk of the stream.
        rg_et_last_loc      <= rg_last_stored_loc;
        // Normal retirement arms End below. If retirement preceded this close,
        // there will be no further do_ack event to do so.
        // Empty streams have no stored tile whose retirement could arm End.
        // This applies to the general path as well as reserved small pools.
        // Observe do_ack retirement through the later CReg port: close and
        // retirement may coincide, and neither may miss the other event.
        if (!isValid(rg_last_stored_loc)
            || rg_last_store_retired[1])
            rg_data_et_pending[0] <= True;
        // Unit-level latch already (never per-tile data), just re-sourced.
        rg_par_matrix_et    <= 1;
        // The ref/token stream gets its own trailing end token once the token slot
        // drains. A passthrough bufferize produces no ref stream at all.
        if (!rg_passthrough)
            rg_token_et_pending[0] <= True;
        // Passthrough: a NEXT_NONE link now marks the real end of the stream rather
        // than a still-growing tail (was set by the end-token tile's store).
        if (rg_passthrough) begin
            rg_pt_end_stored <= True;
            // Stores and close share the ordered data channel. A logical stop
            // does not close a passthrough chain; its trailing End does. This
            // also wakes a remote read already parked on the pending tail.
            if (rg_last_stored_loc matches tagged Valid .tail
                &&& !vpLocIsLocal(tail, px, py)) begin
                PMUNocMsg close = msgStore(px, py, tail, unpack(0), tagged Invalid,
                                           tail.x, tail.y, True, effectiveEvictRank());
                close.operation = NocClose;
                noc_out_fifo.enq(pack(close));
            end
        end

        `PMU_L1(("[%0t] PMU[%0d,%0d] DATA_IN END_TOKEN: release_close=%0d force_drain=%0d",
                 $time, px, py, et_needs_release_close, et_needs_force_drain));

        if (et_needs_release_close) begin
            // Mirror the non-parallel non-accum emit_now branch of phase7_store.
            // Release-on-end-token is plain-bufferize only (Configs.bsv), so that
            // is the only shape this ever has to close.
            rg_pending_token_out[0] <= tagged Valid TokenOut {
                head: fromMaybe(?, rg_head),
                st:   rg_release_on_et ? rg_last_store_st : 0,
                t_st: rg_last_store_t_st,
                et:   0 };
            cnt_tokens_out   <= cnt_tokens_out + 1;
            rg_release_closed <= True;
            rg_head          <= tagged Invalid;
            rg_last_written  <= tagged Invalid;
            rg_emit_cooldown <= True;
            // End has no payload. At a page boundary next_free may already
            // hold an untouched spare, or an allocation may fill an empty
            // slot this cycle. Neither belongs to the chunk being closed.
            // Only retire a cursor into the partially filled final page.
            if (rg_next_free matches tagged Valid .cursor &&& cursor.idx != 0) begin
                if (rg_prefetch_free matches tagged Valid .pf) begin
                    rg_next_free      <= tagged Valid pf;
                    rg_current_vp_ref <= rg_prefetch_vp_ref;
                    rg_prefetch_free  <= tagged Invalid;
                    rg_prefetch_vp_ref <= tagged Invalid;
                end else begin
                    rg_next_free <= tagged Invalid;
                    rg_current_vp_ref <= tagged Invalid;
                end
            end
            cnt_lines_written <= cnt_lines_written + 1;
            `PMU_L1(("[%0t] PMU[%0d,%0d] RELEASE_ON_ET: closing chunk from end token, st=%0d",
                     $time, px, py, rg_last_store_st));
        end

        if (!rg_passthrough && et_needs_force_drain &&& rg_accum_rank matches tagged Valid .ar) begin
            // Same request as phase7_accum_drain_req, but with no incoming tile:
            // the tile that used to carry the end token is now an ordinary beat and
            // has already been RMW'd in, so the drain adds zero and just flushes.
            if (!vpLocIsLocal(rg_accum_tail, px, py) || w_accum_tail_map.kind == LOC_OFFCHIP) begin
                issueAccumSlow(rg_accum_tail, 0, rg_parallel_active ? ar : npDrain(ar) + 1,
                             rg_last_store_t_st, 1, True, False, True);
            end else begin
                PMUFrameId frame_idx = rg_accum_tail.idx;
                PMUSetId phys_set = w_accum_tail_map.set;
                Bit#(ON_ADDR_W) addr = onAddr(phys_set, frame_idx);
                mem_bram.portB.request.put(BRAMRequest {
                    write: False, responseOnWrite: False, address: addr, datain: ?
                });
                rg_accum_bram_addr[1]     <= addr;
                rg_accum_forwarded[1]     <= tagged Invalid;
                rg_accum_incoming_tile[1] <= 0;
                // Virtual trigger buffer.rs uses for a forced drain: the real trigger
                // sat below the threshold, so np_emit_st = saved_st - 1 lands on
                // npDrain(ar) = ar, exactly what a genuine trigger at ar+1 emits.
                StopToken np_thresh = npDrain(ar);
                rg_accum_saved_st        <= rg_parallel_active ? ar : np_thresh + 1;
                rg_accum_saved_t_st      <= rg_last_store_t_st;
                rg_accum_saved_et        <= 1;
                rg_accum_bram_pending[1] <= True;
                rg_accum_is_drain[1]     <= True;
                rg_accum_dirty           <= False;
                rg_accum_filled          <= False;
                `PMU_L1(("[%0t] PMU[%0d,%0d] ACCUM FORCE DRAIN on end token pos=%0d",
                         $time, px, py, rg_accum_cursor.idx));
            end
        end
    endrule

    rule shuffle_end (rg_shuffle && rg_token_stream_closed && !rg_shuffle_draining && !rg_shuffle_mask_present
            && !isValid(rg_next_to_dequeue) && !w_reconfiguring
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken);
        if (rg_shuffle_group_open)
            $fatal(1, "shuffle input ended before a group boundary");
        w_data_in_accept <= True;
        rg_data_stream_closed <= True;
        rg_data_et_pending[0] <= True;
        rg_token_et_pending[0] <= True;
    endrule

    rule shuffle_truncated_item (rg_shuffle && rg_shuffle_mask_present && !rg_shuffle_draining
            &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken);
        $fatal(1, "shuffle input ended before selected item was complete");
    endrule

    rule shuffle_missing_index (rg_shuffle && rg_token_stream_closed && !rg_shuffle_mask_present
            && !rg_shuffle_draining &&& w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data .data);
        $fatal(1, "shuffle input outlived index stream");
    endrule

    // Token/ref-side end token: nothing downstream keys off it (the read side is
    // driven by refs), so just consume it and note the close.
    rule phase8_accept_token_end_token (
            w_token_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_EndToken
            &&& !w_reconfiguring);
        w_token_in_accept      <= True;
        rg_token_stream_closed <= True;
        `PMU_L1(("[%0t] PMU[%0d,%0d] TOKEN_IN END_TOKEN", $time, px, py));
    endrule

    // Passthrough self-trigger: with no external read token, start draining the
    // continuous linked list from rg_head as soon as any tile is stored. rg_head is
    // set once (first store) and, because passthrough suppresses per-chunk emit, is
    // never reset until this stream ends (do_ack), so this fires exactly once per
    // stream. dealloc=True frees sets behind the reader (recycling storage as it
    // drains), keeping the buffer unbounded.
    rule phase8_passthrough_self_read (rg_passthrough
                                       && !isValid(rg_next_to_dequeue)
                                       && !rg_pt_reading
                                       &&& rg_head matches tagged Valid .head_ref
                                       &&& !w_reconfiguring
                                       &&& configured == CONFIGURED);
        VPStorageLoc head_loc = vpRefToLoc(head_ref, 0);
        rg_next_pending_load <= tagged Valid head_loc;
        rg_next_to_dequeue <= tagged Valid PMUReadReq {
            x: head_ref.x, y: head_ref.y, vp: head_ref.vp, idx: 0,
            dealloc: True, st: 0
        };
        rg_pt_reading <= True;
        `PMU_L1(("[%0t] PMU[%0d,%0d] PASSTHROUGH: self-read start head vp=%0d at (%0d,%0d)",
                 $time, px, py, head_ref.vp, head_ref.x, head_ref.y));
    endrule

    rule phase8_consume_lookahead (!isValid(rg_next_to_dequeue)
                                   && !repeat_in_progress
                                   && !rg_pr_reading
                                   && !rg_accum_reducing
                                   && !rg_passthrough
                                   &&& rg_token_lookahead_loc matches tagged Valid .head_loc
                                   &&& !w_reconfiguring
                                   &&& configured == CONFIGURED);
        rg_chained_issue_context <= tagged Invalid;
        if (rg_small_ready) rg_small_read_iteration <= 1;
        if (rg_parallel_active) begin
            UInt#(16) heads_per_mg = rg_parallel_linear_to_blocked
                                        ? rg_par_rows_per_mgroup
                                        : rg_parallel_n;
            UInt#(16) base_wide = rg_pr_read_mgroup_idx * heads_per_mg;
            UInt#(TLog#(MAX_PARALLEL_HEADS)) base = truncate(base_wide);

            // chunk_col 0 starts a fresh m-group: (re)load the head table. For
            // chunk_col > 0 the running cursor in rg_parallel_heads already points
            // at this chunk's first frame (it advances as frames are read), so
            // preserve it -- reloading from vr_all_row_heads here would reset the
            // cursor back to idx 0 and re-read chunk_col 0's data. (Mirrors
            // phase8_accept_token; required for chunk_col>0 section replays that
            // flow through the lookahead path.)
            Vector#(MAX_PARALLEL_HEADS, VPStorageLoc) heads;
            if (rg_pr_chunk_col == 0) begin
                heads = replicate(?);
                for (Integer i = 0; i < valueOf(MAX_PARALLEL_HEADS); i = i + 1)
                    if (fromInteger(i) < heads_per_mg)
                        heads[i] = snapshotRowHead(base + fromInteger(i));
                rg_parallel_heads <= heads;
            end else begin
                heads = rg_parallel_heads;
            end
            rg_pr_saved_heads <= heads;
            // Snapshot the start of a fresh repeat section so it can be replayed.
            if (rg_par_new_section) begin
                rg_sect_start_heads <= heads;
                rg_sect_start_chunk_col <= rg_pr_chunk_col;
                rg_sect_start_mgroup <= rg_pr_read_mgroup_idx;
                rg_par_new_section <= False;
            end
            // (rg_par_matrix_head_st / rg_par_matrix_et are latched at store time.)

            VPStorageLoc first_head = heads[0];
            rg_next_pending_load <= tagged Valid first_head;
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: first_head.x, y: first_head.y, vp: first_head.vp, idx: 0,
                dealloc: False, st: 0
            };
            rg_pr_reading <= True;
            rg_pr_row_in_mgroup <= 0;
            rg_pr_tile_in_chunk <= 0;
            rg_pr_need_row_switch <= False;
            `PMU_L1(("[%0t] PMU[%0d,%0d] CONSUME_LOOKAHEAD_PAR: m-group %0d, chunk_col %0d",
                     $time, px, py, rg_pr_read_mgroup_idx, rg_pr_chunk_col));
        end else begin
            Bool effective_dealloc = rg_token_lookahead_dealloc;
            StopToken st_val = rg_token_lookahead_st;
            if (rg_internal_repeat_max > 1) begin
                rg_repeat_base <= head_loc;
                rg_repeat_st <= st_val;
                rg_repeat_dealloc <= rg_token_lookahead_dealloc;
                rg_loads_initiated <= 1;
                effective_dealloc = False;
            end
            rg_next_to_dequeue <= tagged Valid PMUReadReq {
                x: head_loc.x, y: head_loc.y, vp: head_loc.vp, idx: 0,
                dealloc: effective_dealloc, st: st_val
            };
            rg_next_pending_load <= tagged Valid head_loc;
            `PMU_L1(("[%0t] PMU[%0d,%0d] CONSUME_LOOKAHEAD: vp=%0d at (%0d,%0d) st=%0d",
                     $time, px, py, head_loc.vp, head_loc.x, head_loc.y, st_val));
        end
        pw_lookahead_consumed.send();
    endrule

    // ================================================================
    // Off-chip read pipeline — BRAM issue (1 cycle before phase9 consumes)
    // ================================================================
    // A parked neighbor burst retains its cursor but owns no memory port.
    // Rearm latency on resume: the counter otherwise reaches zero while held.
    (* preempts = "accum_owner_start, resume_offchip_neighbor" *)
    (* preempts = "resume_offchip_neighbor, (phase8_issue_load_req, phase8_issue_load_req_small)" *)
    rule resume_offchip_neighbor (!oc_read_active && isValid(rg_oc_nbr_loc)
            && !w_rt_portb_in_flight
            && (!rg_oc_nbr_retry_credit || oc_rd_grant_w)
            && neighbor_replies.notFull
            && rg_accum_owner_state == ACCUM_OWNER_IDLE && !owner_lookup_reserved
            && !rg_evicting && !rg_evict_bram_pending);
        oc_read_active <= True;
        rg_oc_nbr_retry_credit <= False;
        pw_ofc_chain_next_frame.send();
    endrule

    rule park_offchip_neighbor (oc_read_active && oc_read_lat_rem == 1
            && isValid(rg_oc_nbr_loc) && !neighbor_replies.notFull);
        oc_read_active <= False;
    endrule

    rule phase9_offchip_bram_issue (oc_read_active &&& oc_read_lat_rem == 1
            &&& !w_rt_portb_in_flight
            &&& (!isValid(rg_oc_nbr_loc) || neighbor_replies.notFull));
        Bit#(OC_ADDR_W) addr;
        Bit#(TLog#(OFFCHIP_SETS)) set_addr;
        if (rg_oc_nbr_loc matches tagged Valid .nbr_loc) begin
            VPMapping nbr_map = resolveB(nbr_loc.vp);
            rg_oc_nbr_cached_map <= nbr_map;
            addr = ocAddr(nbr_map.set, nbr_loc.idx);
            set_addr = truncate(pack(nbr_map.set));
        end else begin
            VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
            addr = ocAddr(w_pending_load_vp_map.set, loc.idx);
            set_addr = truncate(pack(w_pending_load_vp_map.set));
        end
        oc_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });
        pw_oc_rd_load.send;
        oc_nk_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: addr, datain: ?
        });
        oc_np_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: set_addr, datain: ?
        });
    endrule

    // ================================================================
    // Off-chip read pipeline — consume BRAM response
    // ================================================================
    (* preempts = "(phase9_offchip_local, phase9_offchip_neighbor), (phase8_issue_load_req, phase8_issue_load_req_small)" *)
    rule phase9_offchip_local (!rg_load_bram_pending[0] &&& oc_read_active &&& oc_read_lat_rem == 0
                               &&& rg_next_pending_load matches tagged Valid .loc
                               &&& !isValid(rg_oc_nbr_loc));
        VPMapping loc_map = w_pending_load_vp_map;
        PMUTaggedTile tt <- oc_bram.portB.response.get();
        NextKind nk_val  <- oc_nk_bram.portB.response.get();
        VPReference np_ref <- oc_np_bram.portB.response.get();
        Maybe#(VPStorageLoc) nxt = tagged Invalid;
        Bool done_with_set = True;

        if (nk_val == NEXT_FRAME) begin
            nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
            done_with_set = False;
        end else if (nk_val == NEXT_SET) begin
            nxt = tagged Valid vpRefToLoc(np_ref, 0);
        end

        cnt_tiles_loaded <= cnt_tiles_loaded + 1;
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;

        `PMU_L1(("[%0t] PMU[%0d,%0d] OC LOAD RSP: vp=%0d idx=%0d st=%0d nk=%0d np.vp=%0d done=%0d",
                 $time, px, py, loc.vp, loc.idx, tt.st, nk_val, np_ref.vp, pack(done_with_set)));

        if (rg_pr_reading) begin
            Bool last_repeat = (rg_internal_repeat_max == 0)
                || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
            Bool row_done = (rg_pr_tile_in_chunk + 1 == rg_par_cols_per_chunk);
            tt = stampParallelTile(tt, rg_pr_tile_in_chunk,
                rg_pr_row_in_mgroup, rg_pr_chunk_col, rg_pr_read_mgroup_idx);
            let advance <- advanceParallelRead(loc, nxt, False, False);
            load_buf.enq(pack(LoadBufEntry {
                data: tt, loc: loc, next: tpl_1(advance),
                dealloc: last_repeat && done_with_set,
                next_issued: False, par_read: True,
                pt_preview: False, pt_resolve: False
            }));
            if (last_repeat) pw_capacity_parallel_arrival.send();
            // A row boundary may occur inside an off-chip page. Stop the
            // sequential stream there; the saved head resumes it next block.
            // Each physical frame needs its own tile credit, including a
            // continuation inside the same off-chip page. The pending cursor
            // survives; phase8 readmits it only on a fresh grant.
            oc_read_active <= False;
            if (row_done || done_with_set) begin
                cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end
        end else begin
            Bool load_dealloc;
            StopToken load_st;
            if (rg_internal_repeat_max > 0) begin
                Bool is_last_repeat_load = (rg_loads_initiated == rg_internal_repeat_max);
                load_dealloc = is_last_repeat_load ? rg_repeat_dealloc : False;
                load_st = is_last_repeat_load ? rg_repeat_st : 0;
            end else begin
                load_dealloc = issueContext().dealloc;
                load_st = issueContext().st;
            end

            // Release-on-end-token and passthrough retain natural stop levels.
            if (nk_val == NEXT_NONE && !rg_release_on_et && !rg_passthrough)
                tt.st = (isValid(rg_accum_rank) && !rg_parallel_active) ? load_st : rg_rank + load_st;
            tt.t_st = drainTileSt(rg_token_promotes_t_st, load_dealloc, rg_rank, load_st, tt.t_st);
            LoadBufEntry entry = LoadBufEntry {
                data: tt, loc: loc, next: nxt,
                dealloc: load_dealloc,
                next_issued: False,
                par_read: False,
                pt_preview: False, pt_resolve: False
            };
            enqLoadBuf(entry);
            if (done_with_set) begin
                oc_read_active <= False;
                if (!isValid(nxt) && rg_internal_repeat_max > 0
                    && rg_loads_initiated < rg_internal_repeat_max) begin
                    rg_next_pending_load <= tagged Valid rg_repeat_base;
                    rg_loads_initiated <= rg_loads_initiated + 1;
                end else begin
                    rg_next_pending_load <= tagged Invalid;
                end
                cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end else begin
                rg_next_pending_load <= nxt;
                // Do not retain the off-chip port behind a blocked consumer.
                // Reserve room for the next response, or park the cursor and
                // let phase8 reissue when space returns. Accumulation can then
                // update another page even while previous results are held.
                // The previous grant paid for the frame just consumed.
                // Keep nxt pending and acquire a new credit for that frame.
                oc_read_active <= False;
            end
        end
    endrule

    rule phase9_offchip_neighbor (oc_read_active &&& oc_read_lat_rem == 0
                                  &&& rg_oc_nbr_loc matches tagged Valid .loc);
        VPMapping loc_map = rg_oc_nbr_cached_map;
        PMUTaggedTile tt <- oc_bram.portB.response.get();
        NextKind nk_val  <- oc_nk_bram.portB.response.get();
        VPReference np_ref <- oc_np_bram.portB.response.get();
        // Every response consumed here is a physical read, even when its
        // unresolved metadata prevents publishing a logical payload.
        cnt_offchip_tiles_read <= cnt_offchip_tiles_read + 1;
        Bool terminal_committed = False;
        if (nk_val == NEXT_PENDING && rg_oc_nbr_discard_successor
            && rg_oc_nbr_frames_left == 1) begin
            let committed = offchip_hosted_last_committed.sub(truncate(pack(loc_map.set)));
            terminal_committed = isValid(committed) && loc.idx <= fromMaybe(0, committed);
        end
        NextKind effective_nk = nk_val == NEXT_PENDING && terminal_committed
            ? NEXT_NONE : nk_val;

        `PMU_L2(("[%0t] PMU[%0d,%0d] OFFCHIP READ NEIGHBOR: for (%0d,%0d) vp=%0d set=%0d idx=%0d tile=%h nk=%0d",
                 $time, px, py, rg_oc_nbr_ox, rg_oc_nbr_oy, loc.vp, loc_map.set, loc.idx, tt.t, nk_val));
        if (effective_nk == NEXT_PENDING) begin
            // Keep the cursor, origin, remaining bound, and terminal policy.
            // Release the memory port so an independent link update can land.
            // Retrying is a new physical burst, not a paid backpressure resume.
            oc_read_active <= False;
            rg_oc_nbr_retry_credit <= True;
        end else begin
            Maybe#(VPStorageLoc) nxt = tagged Invalid;
            Bool done_with_set = True;
            if (effective_nk == NEXT_FRAME) begin
                nxt = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
                done_with_set = False;
            end else if (effective_nk == NEXT_SET) begin
                nxt = tagged Valid vpRefToLoc(np_ref, 0);
            end
            neighbor_replies.enq(pack(
                msgLoad(px, py, loc, tt, nxt,
                        rg_oc_nbr_ox, rg_oc_nbr_oy)));
            if (done_with_set || rg_oc_nbr_frames_left == 1) begin
                rg_oc_nbr_retry_credit <= False;
                oc_read_active <= False;
                rg_oc_nbr_loc <= tagged Invalid;
                rg_oc_nbr_discard_successor <= False;
                cnt_offchip_lines_read <= cnt_offchip_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end else begin
                rg_oc_nbr_loc <= nxt;
                if (rg_oc_nbr_frames_left != 0)
                    rg_oc_nbr_frames_left <= rg_oc_nbr_frames_left - 1;
                // Charge the storage owner's next frame separately. Unlike
                // parking before issue, the current admission is now spent.
                oc_read_active <= False;
                rg_oc_nbr_retry_credit <= True;
            end
        end
    endrule

    // ================================================================
    // Drain stale loads (epoch mismatch)
    // ================================================================
    // ================================================================
    // NoC message handler — stores (split from loads to avoid false
    // implicit-condition coupling on load_buf.notFull)
    // ================================================================

    function Bool nocHeadIsClose();
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py && m.operation == NocClose;
    endfunction

    function Bool nocHeadIsLocalStore();
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py && m.operation == NocData && !m.is_load;
    endfunction

    function Bool fifoResponse();
        PMUNocMsg m=unpack(noc_in_fifo.first);
        Bool matched=False;
        if(shared_expected.notEmpty) matched=m.body.loc==shared_expected.first;
        return matched;
    endfunction
    function Bool nocHeadIsLocalLoad();
        PMUNocMsg m = unpack(noc_in_fifo.first);
        return m.hdr.target_x == px && m.hdr.target_y == py && m.operation == NocData && m.is_load;
    endfunction

    (* preempts = "phase5_noc_receive_store, phase5_noc_receive_load" *)
    (* preempts = "phase7_accum_rmw_rsp, phase5_noc_receive_store" *)
    (* preempts = "phase7_accum_drain_rsp, phase5_noc_receive_store" *)
    (* preempts = "accum_owner_write, phase5_noc_receive_store" *)
    rule phase5_noc_receive_store (rg_accum_owner_state == ACCUM_OWNER_IDLE && nocHeadIsLocalStore());
        PMUNocMsg m = unpack(noc_in_fifo.first);
        noc_in_fifo.deq;
        MsgStoreLoad sl = m.body;
        VPStorageLoc loc = sl.loc;
        VPMapping loc_map = resolveB(loc.vp);
        mem_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: onAddr(loc_map.set, loc.idx),
            datain: pack(sl.data)
        });
        cnt_tiles_recv_neighbor <= cnt_tiles_recv_neighbor + 1;
        // Publish fresh link state atomically with every payload. A recycled
        // interior frame may still hold NEXT_NONE from its previous lease;
        // exposing it could terminate a reader and release this page early.
        // Its successor store will publish NEXT_FRAME through link_upd_fifo.
        writeNextKind(onAddr(loc_map.set, loc.idx), sl.eos ? NEXT_NONE : NEXT_PENDING);
        if (loc.idx > 0)
            link_upd_fifo.enq(pack(LinkUpdLocal {
                prev_vp: loc.vp, prev_idx: loc.idx - 1,
                next_ref: vpLocToRef(loc), kind: NEXT_FRAME
            }));
        Bool nbr_set_done = sl.eos || loc.idx == frpsMaxIdx(loc_map.kind);
        hosted_page_progress.upd(truncate(pack(loc_map.set)), HostedPageProgress {
            last_committed: tagged Valid loc.idx, complete: nbr_set_done
        });
        if (nbr_set_done && loc_map.kind == LOC_ONCHIP && fifo_nbr_evict_insert.notFull)
            fifo_nbr_evict_insert.enq(tuple3(loc_map.set, unpack(truncate(pack(sl.store_rank))), loc.vp));
    endrule

    // An ordered close carries no payload and cannot turn a logical boundary
    // into an eviction candidate. Full pages were inserted at their last store;
    // only a partial page transitions to complete here. A full page may already
    // have migrated, so use the usual VP-resolved link patch for either tier.

    rule phase5_noc_receive_close (!rg_evicting && nocHeadIsClose());
        PMUNocMsg m = unpack(noc_in_fifo.first);
        VPStorageLoc loc = m.body.loc;
        VPMapping loc_map = resolveB(loc.vp);
        link_upd_fifo.enq(pack(LinkUpdLocal {
            prev_vp: loc.vp, prev_idx: loc.idx, next_ref: unpack(0), kind: NEXT_NONE
        }));
        if (loc_map.kind == LOC_ONCHIP) begin
            HostedPageProgress progress = hosted_page_progress.sub(truncate(pack(loc_map.set)));
            if (!isValid(progress.last_committed)
                || fromMaybe(0, progress.last_committed) != loc.idx)
                $fatal(1, "remote close before final payload");
            if (!progress.complete) begin
                hosted_page_progress.upd(truncate(pack(loc_map.set)), HostedPageProgress {
                    last_committed: progress.last_committed, complete: True
                });
                fifo_nbr_evict_insert.enq(tuple3(loc_map.set,
                    unpack(truncate(pack(m.body.store_rank))), loc.vp));
            end
        end
        noc_in_fifo.deq;
    endrule

    // ================================================================
    // NoC message handler — load responses
    // ================================================================
    // Do not let an unrelated arrival consume a local BRAM read's reserved slot.

    rule shared_remote_capture (nocHeadIsLocalLoad() && fifoResponse());
        PMUNocMsg m=unpack(noc_in_fifo.first);noc_in_fifo.deq;
        shared_expected.deq;shared_response.enq(m.body.data);
        shared_captured<=shared_captured+1;
        cnt_tiles_loaded<=cnt_tiles_loaded+1;
    endrule
    rule shared_remote_read (shared_remote[pageOf(shared_issue)]==1
        && shared_issue!=shared_write
        && shared_issue-shared_release[0]<fromInteger(sharedReadSlots)
        && (!shared_ends.notEmpty || shared_issue!=shared_ends.first)
        && ((shared_issue==shared_captured && !shared_expected.notEmpty)
            || (shared_expected.notEmpty && vpLocSamePage(sharedRemoteAddress(shared_issue),shared_expected.first))));
        let loc=sharedRemoteAddress(shared_issue);
        let dir=routingDirection(px,py,loc.x,loc.y);
        if(dir matches tagged Valid .d) begin
            PMUReqDataMsg req=msgReqLoad(px,py,loc,loc.x,loc.y);
            req.body.frame_limit=1;req.body.discard_successor=True;
            fifo_out_req_data[pack(d)].enq(pack(req));
            shared_expected.enq(loc);shared_issue<=shared_issue+1;
        end
    endrule
    rule stage_noc_load (nocHeadIsLocalLoad() && !fifoResponse());
        noc_load_responses.enq(noc_in_fifo.first);
        noc_in_fifo.deq;
    endrule

    rule phase5_noc_receive_load (noc_load_responses.notEmpty &&& load_buf.notFull
                                 &&& !rg_load_bram_pending[0]
                                 &&& !(oc_read_active && !isValid(rg_oc_nbr_loc)));
        PMUNocMsg m = unpack(noc_load_responses.first);
        noc_load_responses.deq;
        MsgStoreLoad sl = m.body;
        // A bounded burst preserves the stored successor for parallel reads.
        // Release-on-End instead terminates at the captured final tile, even
        // when the remote page still has stale links beyond that tile.
        if (!rg_pr_reading && rg_release_on_et && rg_data_stream_closed
            &&& rg_et_last_loc matches tagged Valid .tail
            &&& sl.loc == tail)
            sl.next = tagged Invalid;
        cnt_tiles_loaded <= cnt_tiles_loaded + 1;
        PMUTaggedTile rsp_data = sl.data;
        Bool frame_done = !isValid(sl.next);
        if (sl.next matches tagged Valid .nloc)
            frame_done = frame_done || nloc.vp != sl.loc.vp;

        if (rg_pr_reading) begin
            Bool last_repeat = (rg_internal_repeat_max == 0)
                || (rg_internal_repeat_ctr + 1 >= rg_internal_repeat_max);
            rsp_data = stampParallelTile(rsp_data, rg_pr_tile_in_chunk,
                rg_pr_row_in_mgroup, rg_pr_chunk_col, rg_pr_read_mgroup_idx);
            let advance <- advanceParallelRead(sl.loc, sl.next, True, False);
            // The responder streams the remainder of this page/bounded burst.
            // Only a row switch queues a new head here; page crossings use ack.
            load_buf.enq(pack(LoadBufEntry {
                data: rsp_data, loc: sl.loc, next: tpl_1(advance),
                dealloc: last_repeat && frame_done,
                next_issued: False, par_read: True,
                pt_preview: False, pt_resolve: False
            }));
            if (last_repeat) pw_capacity_parallel_arrival.send();
            if (frame_done) begin
                cnt_neighbor_lines_read <= cnt_neighbor_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end
        end else begin
            Bool nbr_load_dealloc;
            StopToken nbr_load_st;
            if (rg_internal_repeat_max > 0) begin
                Bool is_last = (rg_loads_initiated == rg_internal_repeat_max);
                nbr_load_dealloc = is_last ? rg_repeat_dealloc : False;
                nbr_load_st = is_last ? rg_repeat_st : 0;
            end else begin
                nbr_load_dealloc = issueContext().dealloc;
                nbr_load_st = issueContext().st;
            end

            // Release-on-end-token and passthrough retain natural stop levels.
            if (!isValid(sl.next) && !rg_release_on_et && !rg_passthrough)
                rsp_data.st = (isValid(rg_accum_rank) && !rg_parallel_active)
                    ? nbr_load_st : rg_rank + nbr_load_st;
            rsp_data.t_st = drainTileSt(rg_token_promotes_t_st, nbr_load_dealloc, rg_rank, nbr_load_st, rsp_data.t_st);
            if (frame_done) begin
                cnt_neighbor_lines_read <= cnt_neighbor_lines_read + 1;
                cnt_lines_read <= cnt_lines_read + 1;
            end
            LoadBufEntry entry = LoadBufEntry {
                data: rsp_data, loc: sl.loc, next: sl.next,
                dealloc: nbr_load_dealloc,
                next_issued: False,
                par_read: False,
                pt_preview: False, pt_resolve: False
            };
            enqLoadBuf(entry);
        end
    endrule

    // ================================================================
    // Transit routing (dealloc, upd, and req_data transit only)
    // ================================================================
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule phase4_transit_dealloc (fifo_in_dealloc[d].notEmpty);
            PMUDeallocMsg m = unpack(fifo_in_dealloc[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                fifo_in_dealloc[d].deq;
                fifo_staged_dealloc.enq(m.body.loc.vp);
            end else begin
                let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
                if (next_dir matches tagged Valid .dd &&& fifo_out_dealloc[pack(dd)].notFull) begin
                    fifo_in_dealloc[d].deq;
                    fifo_out_dealloc[pack(dd)].enq(pack(m));
                end
            end
        endrule

        PMUUpdMsg transit_upd = unpack(fifo_in_upd[d].first);
        rule phase4_transit_upd (transit_upd.hdr.target_x != px || transit_upd.hdr.target_y != py);
            PMUUpdMsg m = transit_upd;
            let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
            if (next_dir matches tagged Valid .dd) begin
                fifo_in_upd[d].deq;
                fifo_out_upd[pack(dd)].enq(pack(m));
            end
        endrule

        rule phase4_transit_req_data (fifo_in_req_data[d].notEmpty
            &&& reqDataNotLocal(fifo_in_req_data[d].first, px, py));
            PMUReqDataMsg m = unpack(fifo_in_req_data[d].first);
            let next_dir = routingDirection(px, py, m.hdr.target_x, m.hdr.target_y);
            if (next_dir matches tagged Valid .dd) begin
                fifo_in_req_data[d].deq;
                fifo_out_req_data[pack(dd)].enq(pack(m));
            end
        endrule
    end

    // Arbitrate before resolving the VP so the four input directions share
    // one mapping-table read port, just as they share the link-update FIFO.
    Maybe#(Bit#(2)) local_upd_dir = tagged Invalid;
    PMUUpdMsg local_upd_msg = ?;
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        if (!isValid(local_upd_dir) && fifo_in_upd[d].notEmpty) begin
            PMUUpdMsg m = unpack(fifo_in_upd[d].first);
            if (m.hdr.target_x == px && m.hdr.target_y == py) begin
                local_upd_dir = tagged Valid fromInteger(d);
                local_upd_msg = m;
            end
        end
    end
    VPMapping local_upd_map = fromMaybe(unpack(0), v2p_read_C(local_upd_msg.body.prev.vp));
    // Eviction only selects completed pages, so an off-chip predecessor has
    // already received its terminal store. Keep readiness in the rule guard:
    // an empty/waiting update must not compete with stores for link_upd_fifo.
    rule phase4_receive_upd (isValid(local_upd_dir)
            && (local_upd_map.kind == LOC_OFFCHIP
                || hosted_page_progress.sub(truncate(pack(local_upd_map.set))).complete));
        fifo_in_upd[fromMaybe(0, local_upd_dir)].deq;
        link_upd_fifo.enq(pack(LinkUpdLocal {
            prev_vp: local_upd_msg.body.prev.vp, prev_idx: local_upd_msg.body.prev.idx,
            next_ref: local_upd_msg.body.next_ref, kind: NEXT_SET }));
    endrule

    rule process_staged_dealloc (!fifo_nbr_evict_insert.notEmpty
            && (!rg_evicting || fifo_staged_dealloc.first != rg_evict_vp));
        let vp = fifo_staged_dealloc.first;
        fifo_staged_dealloc.deq;
        // A delayed/duplicate release can arrive after its VP was retired.
        // resolveA defaults an absent mapping to on-chip set zero; using that
        // default here would free an unrelated live lease and corrupt its data.
        // Match the local retirement path: only mapped VPs own storage to free.
        if (v2p_read_A(vp) matches tagged Valid .dref_map) begin
            if (dref_map.kind == LOC_OFFCHIP) begin
                oc_freelist.free_safe(dref_map.set);
            end else begin
                if (ec_member.sub(ec_idx(dref_map.set)) == tagged Valid vp)
                    fifo_evict_remove.enq(dref_map.set);
                else
                    freelist.free_safe(dref_map.set);
                writeNextKind(onAddr(dref_map.set, 0), NEXT_PENDING);
            end
            fifo_pending_vp_free.enq(vp);
        end
    endrule

    // ================================================================
    // Handle neighbor load requests (BRAM: split into req + rsp using portB)
    // ================================================================
    // A neighbor read request that is never served is invisible: the requester
    // clears rg_next_pending_load when it sends and has no retry or timeout, and
    // the responder neither serves nor dequeues a request it cannot handle. Watch
    // the responder queue directly rather than the rule, so a request that parks
    // because the rule is permanently blocked is reported too (GH #2).
    // NB: this rule must not read any signal that phase4_handle_req_data
    // WRITES. Reading the request FIFOs already orders it before that rule's
    // deq; adding a reverse dependency (e.g. a PulseWire the rule sends) closes
    // a scheduling cycle and BSC drops phase4_handle_req_data entirely (G0021
    // "can never fire"), which silently disables every neighbor read.
    Reg#(UInt#(32)) rg_req_blocked_ctr <- mkReg(0);

    // Requester-side counterpart: a remote read is fire-and-forget
    // (phase8_issue_load_req clears rg_next_pending_load on send, with no retry
    // or timeout), so a response that never arrives leaves the read path parked
    // with rg_next_to_dequeue still Valid and nothing in flight -- a state every
    // existing probe reports as healthy. This is exactly how the scratch PMU
    // looked when tiny_linear_two wedged at cycle 3,648,664 (GH #2).
    Reg#(UInt#(32)) rg_read_stuck_ctr <- mkReg(0);
    rule count_read_stuck (configured == CONFIGURED);
        Bool waiting = isValid(rg_next_to_dequeue)
                    && !load_buf.notEmpty
                    && !rg_load_bram_pending[1]
                    && !rg_nbr_bram_pending[0]
                    && !isValid(rg_next_pending_load);
        if (waiting) begin
            rg_read_stuck_ctr <= rg_read_stuck_ctr + 1;
            if (`DEBUG_PMU_WATCH != 0 && rg_read_stuck_ctr == 3000) begin
                PMUReadReq q = fromMaybe(?, rg_next_to_dequeue);
                $display("[%0t] PMU[%0d,%0d] BUG READ_STUCK: awaiting response >3k cycles for vp=%0d idx=%0d owner=(%0d,%0d) dealloc=%0d st=%0d",
                         $time, px, py, q.vp, q.idx, q.x, q.y,
                         pack(q.dealloc), q.st);
            end
        end else
            rg_read_stuck_ctr <= 0;
    endrule
    rule count_req_data_blocked;
        Bool any_req = fifo_in_req_data[0].notEmpty || fifo_in_req_data[1].notEmpty
                    || fifo_in_req_data[2].notEmpty || fifo_in_req_data[3].notEmpty;
        PMUReqDataMsg head_msg = ?;
        Bool have_head = False;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (!have_head && fifo_in_req_data[i].notEmpty) begin
                head_msg = unpack(fifo_in_req_data[i].first);
                have_head = True;
            end
        if (any_req) begin
            rg_req_blocked_ctr <= rg_req_blocked_ctr + 1;
            if (`DEBUG_PMU_WATCH != 0 && rg_req_blocked_ctr == 3000)
                $display("[%0t] PMU[%0d,%0d] BUG REQ_DATA_PARKED: head targets (%0d,%0d) vp=%0d idx=%0d; oc_nbr=%0d evicting=%0d nbr_bram=%0d load_bram=%0d nbr_load=%0d dir=%0d",
                         $time, px, py,
                         head_msg.hdr.target_x, head_msg.hdr.target_y,
                         head_msg.body.loc.vp, head_msg.body.loc.idx,
                         pack(isValid(rg_oc_nbr_loc)), pack(rg_evicting),
                         pack(rg_nbr_bram_pending[0]), pack(rg_load_bram_pending[1]),
                         pack(isValid(rg_next_neighbor_load)), rg_neighbor_load_dir);
        end else
            rg_req_blocked_ctr <= 0;
    endrule

    Maybe#(Bit#(2)) neighbor_req_dir = tagged Invalid;
    PMUReqDataMsg neighbor_req_msg = ?;
    for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
        if (!isValid(neighbor_req_dir) && fifo_in_req_data[i].notEmpty) begin
            PMUReqDataMsg candidate = unpack(fifo_in_req_data[i].first);
            if (candidate.hdr.target_x == px && candidate.hdr.target_y == py
                && (!isValid(rg_next_neighbor_load) || rg_neighbor_load_dir == fromInteger(i))) begin
                neighbor_req_dir = tagged Valid fromInteger(i);
                neighbor_req_msg = candidate;
            end
        end
    end

    VPStorageLoc neighbor_req_loc = fromMaybe(neighbor_req_msg.body.loc, rg_next_neighbor_load);
    VPMapping neighbor_req_map = resolveB(neighbor_req_loc.vp);
    NextKind neighbor_req_nk = readNextKind(onAddr(neighbor_req_map.set, neighbor_req_loc.idx));
    UInt#(8) neighbor_frames_left = isValid(rg_next_neighbor_load)
        ? rg_nbr_frames_left : neighbor_req_msg.body.frame_limit;
    // The final bounded release-on-End read needs payload, not a successor.
    // This includes partial pages and singletons. A pending link alone cannot
    // prove that the payload has arrived, so consult the current lease's frontier.
    HostedPageProgress neighbor_progress = hosted_page_progress.sub(truncate(pack(neighbor_req_map.set)));
    Bool neighbor_terminal_committed = neighbor_req_msg.body.discard_successor
        && neighbor_frames_left == 1
        && isValid(neighbor_progress.last_committed)
        && neighbor_req_loc.idx <= fromMaybe(0, neighbor_progress.last_committed);
    NextKind neighbor_effective_nk = neighbor_req_nk == NEXT_PENDING
        && neighbor_terminal_committed ? NEXT_NONE : neighbor_req_nk;
    Bool neighbor_req_ready = isValid(neighbor_req_dir)
        && (neighbor_req_map.kind == LOC_ONCHIP
            ? neighbor_effective_nk != NEXT_PENDING : (!oc_read_active && oc_rd_grant_w));
    // Charge the storage owner for each admitted off-chip tile, just like
    // a local read. Parking before BRAM issue retains that paid admission;
    // continuing after a response requires a new credit for the next frame.
    Bool neighbor_read_credit_wanted = !oc_read_active && !rg_evicting
        && rg_accum_owner_state == ACCUM_OWNER_IDLE && !owner_lookup_reserved
        && !rg_nbr_bram_pending[0] && !rg_load_bram_pending[1] && neighbor_replies.notFull
        && ((isValid(neighbor_req_dir) && neighbor_req_map.kind == LOC_OFFCHIP
                && !isValid(rg_oc_nbr_loc))
            || (isValid(rg_oc_nbr_loc) && rg_oc_nbr_retry_credit));

    (* preempts = "accum_owner_start, phase4_handle_req_data" *)
    (* preempts = "phase4_handle_req_data, phase7_accum_rmw_req" *)
    (* preempts = "phase4_handle_req_data, phase7_accum_drain_req" *)
    (* preempts = "(phase8_issue_load_req, phase8_issue_load_req_small), phase4_handle_req_data" *)
    rule phase4_handle_req_data (rg_accum_owner_state == ACCUM_OWNER_IDLE &&& !owner_lookup_reserved
                                &&& !w_rt_portb_in_flight
                                &&& !isValid(rg_oc_nbr_loc) &&& !rg_evicting
                                &&& !rg_nbr_bram_pending[1] &&& neighbor_reply_queue.hasReadSpace
                                &&& !rg_load_bram_pending[1] &&& neighbor_req_ready);
        Maybe#(Bit#(2)) found_dir = neighbor_req_dir;
        PMUReqDataMsg found_msg = neighbor_req_msg;
        if (found_dir matches tagged Valid .d) begin
            VPStorageLoc loc = neighbor_req_loc;
            MsgReqLoad rl = found_msg.body;
            VPMapping loc_map = neighbor_req_map;
            rg_nbr_saved_map <= loc_map;

            if (loc_map.kind == LOC_ONCHIP) begin
                NextKind nk_val = neighbor_effective_nk;
                // NB: a NEXT_PENDING frame is neither served nor dequeued, so a
                // request for a page that was deallocated (dealloc resets frame
                // 0 to NEXT_PENDING) parks forever and head-of-line blocks this
                // neighbor's whole request queue. count_req_data_blocked watches
                // for that from the queue side (GH #2).
                if (nk_val != NEXT_PENDING) begin
                    mem_bram.portB.request.put(BRAMRequest {
                        write: False, responseOnWrite: False,
                        address: onAddr(loc_map.set, loc.idx), datain: ?
                    });
                    rg_nbr_bram_pending[1] <= True;
                    rg_nbr_saved_nk  <= nk_val;
                    rg_nbr_saved_loc <= loc;
                    rg_nbr_saved_msg <= found_msg;
                    rg_nbr_saved_dir <= truncate(d);

                    Maybe#(VPStorageLoc) nxt_in_set = tagged Invalid;
                    PMUFrameId max_idx = frpsMaxIdx(loc_map.kind);
                    UInt#(8) frames_left = isValid(rg_next_neighbor_load)
                        ? rg_nbr_frames_left : found_msg.body.frame_limit;
                    if (nk_val == NEXT_FRAME && loc.idx < max_idx && frames_left != 1)
                        nxt_in_set = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);

                    if (!isValid(nxt_in_set))
                        fifo_in_req_data[d].deq;

                    rg_next_neighbor_load <= nxt_in_set;
                    rg_nbr_frames_left <= frames_left == 0 ? 0 : frames_left - 1;
                    rg_neighbor_load_dir <= truncate(d);
                end
            end else if (!oc_read_active
                         && rg_accum_owner_state == ACCUM_OWNER_IDLE) begin
                oc_read_active      <= True;
                start_offchip_latency <= True;
                rg_oc_nbr_loc       <= tagged Valid loc;
                rg_oc_nbr_frames_left <= neighbor_frames_left;
                rg_oc_nbr_discard_successor <= found_msg.body.discard_successor;
                rg_oc_nbr_retry_credit <= False;
                // Transfer any SRAM continuation to the retained OC cursor.
                rg_next_neighbor_load <= tagged Invalid;
                rg_oc_nbr_ox        <= found_msg.hdr.origin_x;
                rg_oc_nbr_oy        <= found_msg.hdr.origin_y;
                fifo_in_req_data[d].deq;
            end
        end
    endrule

    (* preempts = "phase4_handle_req_data_rsp, phase7_accum_rmw_rsp" *)
    (* preempts = "phase4_handle_req_data_rsp, phase7_accum_drain_rsp" *)
    (* preempts = "phase8_issue_load_rsp, phase4_handle_req_data_rsp" *)
    rule phase4_handle_req_data_rsp (rg_nbr_bram_pending[0]);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        VPStorageLoc loc = rg_nbr_saved_loc;
        NextKind nk_val = rg_nbr_saved_nk;
        PMUReqDataMsg found_msg = rg_nbr_saved_msg;
        MsgReqLoad rl = found_msg.body;
        VPMapping loc_map = rg_nbr_saved_map;

        `PMU_L2(("[%0t] PMU[%0d,%0d] LOAD NEIGHBOR RSP: for (%0d,%0d) vp=%0d idx=%0d tile=%h nk=%0d",
                    $time, px, py, found_msg.hdr.origin_x, found_msg.hdr.origin_y, loc.vp, loc.idx, tt.t, nk_val));

        Maybe#(VPStorageLoc) nxt_snd = tagged Invalid;
        if (nk_val == NEXT_FRAME && loc.idx < frpsMaxIdx(loc_map.kind))
            nxt_snd = tagged Valid makeVPLoc(loc.x, loc.y, loc.vp, loc.idx + 1);
        else if (nk_val == NEXT_SET) begin
            VPReference np_ref = mem_np.sub(truncate(pack(loc_map.set)));
            nxt_snd = tagged Valid vpRefToLoc(np_ref, 0);
        end

        neighbor_replies.enq(pack(
            msgLoad(px, py, loc, tt, nxt_snd,
                found_msg.hdr.origin_x, found_msg.hdr.origin_y)));

        rg_nbr_bram_pending[0] <= False;
    endrule

    (* preempts = "send_neighbor_reply, phase7_store" *)
    rule send_neighbor_reply;
        noc_out_fifo.enq(neighbor_replies.first);
        neighbor_replies.deq;
    endrule

    function UInt#(8) distance(PMUCoord x1, PMUCoord y1, PMUCoord x2, PMUCoord y2);
        return extend((x1 > x2) ? (x1 - x2) : (x2 - x1)) + extend((y1 > y2) ? (y1 - y2) : (y2 - y1));
    endfunction

    function Bool other_is_further(
        PMUCoord me_x, PMUCoord me_y,
        PMUCoord other_x, PMUCoord other_y,
        PMUCoord source_x, PMUCoord source_y
    );
        return distance(other_x, other_y, source_x, source_y) > distance(me_x, me_y, source_x, source_y);
    endfunction

    (* descending_urgency = "return_shared_page, advance_shared_sweep" *)
    rule return_shared_page (sharedPageReclaimable(reclaim_page));
        if(shared_remote[reclaim_page]==1) begin
            fifo_pending_remote_dealloc.enq(shared_remote_pages.sub(reclaim_page));
            Bit#(FIFO_PAGE_SLOTS) remote_map=shared_remote;
            remote_map[reclaim_page]=0;shared_remote<=remote_map;
        end else freelist.free_safe(shared_pages.sub(reclaim_page));
        Bit#(FIFO_PAGE_SLOTS) mapping=shared_mapped;
        mapping[reclaim_page]=0;shared_mapped<=mapping;
    endrule

    function Bool linkedAppendDemand();
        Bool pending = False;
        if (w_data_in_msg matches tagged Valid .cm
            &&& cm.body matches tagged Tag_Data {.inner_data, .st_val, .t_st_val}
            &&& inner_data matches tagged Tag_Tile .tile_data)
            pending = configured == CONFIGURED
                && !(isValid(rg_accum_rank) && rg_accum_filled)
                && !(rg_parallel_active && rg_par_matrix_buffered);
        return pending;
    endfunction
    Reg#(Bool) shared_linked_demand <- mkReg(False);
    rule sample_linked_demand;
        shared_linked_demand<=isValid(w_data_in_msg);
    endrule
    // Borrow from the same neighbor allocator as linked PMUs. One direction
    // per transaction avoids speculative grants and makes ownership explicit.
    rule request_shared_remote ((!shared_closed || fifo_reservation_demand)
        && !rg_small_setup && freelist.is_empty && !rg_space_req_in_flight
        && valueOf(BFS_DEPTH)>0
        && !(isValid(unused_remote_spare) && shared_mapped[write_page]==0)
        && !shared_linked_demand && shared_mapped[reserve_page]==0);
        let d=shared_alloc_dir;
        if(neighbors[d] && fifo_out_req_space[d].notFull) begin
            fifo_out_req_space[d].enq(pack(msgReqSpace(px,py)));
            shared_alloc_remote<=True;shared_alloc_page<=reserve_page;
            rg_space_req_in_flight<=True;rg_space_resps_pending<=1;rg_got_space_yes<=False;
        end
        shared_alloc_dir<=shared_alloc_dir+1;
    endrule
    // ================================================================
    // Handle incoming space requests
    // ================================================================
    Bool have_space_request = False;
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1)
        have_space_request = have_space_request
            || (fifo_in_req_space[d].notEmpty && fifo_out_rsp_space[d].notFull);
    // A spare page may leave rg_next_free only once per cycle. The register is
    // a ConfigReg, so promotion could otherwise return a borrowed spare to its
    // host while this rule passes the same page to a neighbor (GH #84).
    (* preempts = "accum_promote_prefetch, phase6c_space_req" *)
    (* preempts="yield_unused_remote_spare, phase6c_space_req" *)
    rule phase6c_space_req (!rg_small_setup && !w_reconfiguring && !rt_reconfiguring && have_space_request);
        Maybe#(Bit#(2)) found_dir = tagged Invalid;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (!isValid(found_dir) && fifo_in_req_space[i].notEmpty && fifo_out_rsp_space[i].notFull)
                found_dir = tagged Valid fromInteger(i);

        if (found_dir matches tagged Valid .d) begin
            fifo_in_req_space[d].deq;
            PMUReqSpaceMsg request = unpack(fifo_in_req_space[d].first);

            Bool nf_is_onchip = False;
            if (rg_next_free matches tagged Valid .nf &&& nf.idx == 0) begin
                if (!vpLocIsLocal(nf, px, py))
                    nf_is_onchip = True;
                else
                    nf_is_onchip = w_nf_vp_map.kind == LOC_ONCHIP;
            end

            if (isBusyStoring() || isValid(rg_rt_cfg)) begin
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
            end else if (rg_next_free matches tagged Valid .nf
                         &&& nf.idx == 0
                         &&& nf_is_onchip) begin
                if (other_is_further(
                    px, py,
                    request.hdr.origin_x, request.hdr.origin_y,
                    nf.x, nf.y)) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: %s vp=%0d to dir %0d",
                             $time, px, py,
                             vpLocIsLocal(nf, px, py) ? "giving local" : "passing remote",
                             nf.vp, d));
                    fifo_out_rsp_space[d].enq(pack(msgRspYes(px, py, vpLocToRef(nf))));
                    if (vpLocIsLocal(nf, px, py)) begin
                        hosted_page_progress.upd(truncate(pack(w_nf_vp_map.set)), HostedPageProgress {
                            last_committed: tagged Invalid, complete: False
                        });
                        // A filled page may wait for its cross-page link. Its
                        // old or uninitialized tail must never look traversable.
                        w_invalidate_hosted_tail <= 1 << pack(w_nf_vp_map.set);
                    end
                    rg_next_free <= tagged Invalid;
                    rg_current_vp_ref <= tagged Invalid;
                    rg_space_found_dir <= tagged Invalid;
                end else begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_REQ: anti-thrash block, NO to dir %0d",
                             $time, px, py, d));
                    fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
                end
            end else begin
                fifo_out_rsp_space[d].enq(pack(msgRspNo(px, py)));
            end
        end
    endrule

    // ================================================================
    // Handle space responses
    // ================================================================
    function Bool hasSpaceResponse();
        Bool found = False;
        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1)
            if (fifo_in_rsp_space[i].notEmpty) found = True;
        return found;
    endfunction

    (* preempts = "phase6d_handle_space_rsp, drain_pending_vp_free" *)
    (* preempts = "phase6d_handle_space_rsp, phase6c_space_req" *)
    rule phase6d_handle_space_rsp (!rg_small_setup &&& rg_space_req_in_flight &&& hasSpaceResponse);

        Maybe#(Bit#(2)) best_dir = tagged Invalid;
        UInt#(8) best_dist = 255;
        UInt#(8) num_responses = 0;
        Bool any_yes = False;

        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
            if (fifo_in_rsp_space[i].notEmpty) begin
                num_responses = num_responses + 1;
                PMURspSpaceMsg r = unpack(fifo_in_rsp_space[i].first);
                if (r.body matches tagged Valid .space &&& !rg_got_space_yes) begin
                    any_yes = True;
                    UInt#(8) dx = extend((space.loc.x > px) ? (space.loc.x - px) : (px - space.loc.x));
                    UInt#(8) dy = extend((space.loc.y > py) ? (space.loc.y - py) : (py - space.loc.y));
                    UInt#(8) mdist = dx + dy;
                    if (!isValid(best_dir) || mdist < best_dist) begin
                        best_dir = tagged Valid fromInteger(i);
                        best_dist = mdist;
                    end
                end
            end
        end

        Bool accepted_any = rg_got_space_yes;
        Maybe#(VPReference) dealloc_ref_0 = tagged Invalid;
        Maybe#(VPReference) dealloc_ref_1 = tagged Invalid;

        for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
            if (fifo_in_rsp_space[i].notEmpty) begin
                PMURspSpaceMsg r = unpack(fifo_in_rsp_space[i].first);
                fifo_in_rsp_space[i].deq;

                if (r.body matches tagged Valid .space) begin
                    Bool is_best = isValid(best_dir) && fromMaybe(0, best_dir) == fromInteger(i);
                    if (is_best && !rg_got_space_yes) begin
                        `PMU_L2(("[%0t] PMU[%0d,%0d] SPACE_RSP: ACCEPT dir %0d vp=%0d at (%0d,%0d) dist=%0d",
                                 $time, px, py, i, space.loc.vp, space.loc.x, space.loc.y, best_dist));
                        if(shared_alloc_remote) begin
                            shared_remote_pages.upd(shared_alloc_page,space.loc);
                            Bit#(FIFO_PAGE_SLOTS) mapping=shared_mapped;
                            Bit#(FIFO_PAGE_SLOTS) remote_map=shared_remote;
                            mapping[shared_alloc_page]=1;remote_map[shared_alloc_page]=1;
                            shared_mapped<=mapping;shared_remote<=remote_map;
                        end else begin
                            rg_next_free <= tagged Valid vpRefToLoc(space.loc, 0);
                            rg_current_vp_ref <= tagged Valid space.loc;
                            rg_space_found_dir <= tagged Valid fromInteger(i);
                        end
                        accepted_any = True;
                    end else begin
                        if (!isValid(dealloc_ref_0))
                            dealloc_ref_0 = tagged Valid space.loc;
                        else
                            dealloc_ref_1 = tagged Valid space.loc;
                    end
                end
            end
        end

        Bool need_pending = False;
        VPReference pending_ref = ?;

        if (dealloc_ref_0 matches tagged Valid .ref0) begin
            let ddir = routingDirection(px, py, ref0.x, ref0.y);
            if (ddir matches tagged Valid .dd) begin
                fifo_out_dealloc[pack(dd)].enq(pack(
                    msgDealloc(px, py, ref0, ref0.x, ref0.y)));
                if (dealloc_ref_1 matches tagged Valid .ref1) begin
                    need_pending = True;
                    pending_ref = ref1;
                end
            end else begin
                need_pending = True;
                pending_ref = ref0;
            end
        end

        if (need_pending)
            fifo_pending_remote_dealloc.enq(pending_ref);

        if (rg_space_resps_pending <= num_responses) begin
            rg_space_req_in_flight <= False;
            rg_space_resps_pending <= 0;
            if (!shared_alloc_remote && !accepted_any && !vp_freelist.is_empty()) begin
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    offchip_hosted_last_committed.upd(truncate(pack(os)), tagged Invalid);
                    Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                    if (oc_vp matches tagged Valid .v) begin
                        v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os });
                        rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                        rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                        rg_space_found_dir <= tagged Invalid;
                        cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                    end
                end
            end
            rg_got_space_yes <= False;
            shared_alloc_remote <= False;
        end else begin
            rg_space_resps_pending <= rg_space_resps_pending - num_responses;
            rg_got_space_yes <= accepted_any;
        end
    endrule

    // ================================================================
    // Allocate free space (local -> neighbor -> off-chip)
    // ================================================================
    function Bool allocationCanProgress();
        Bool can_request = False;
        if (valueOf(BFS_DEPTH) > 0)
            for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1)
                can_request = can_request || (neighbors[d] && fifo_out_req_space[d].notFull);
        return can_request || (!vp_freelist.is_empty()
                               && (!freelist.is_empty() || !oc_freelist.is_empty()));
    endfunction

    // With an open shared FIFO, allocate for actual linked write demand.
    // Do not reacquire an empty page just returned to the prefetch producer.
    // Ordinary PMUs without a shared producer retain their warm-up policy.


    (* preempts = "phase6_alloc, drain_pending_vp_free" *)
    (* preempts = "phase6_alloc, phase6c_space_req" *)
    // An unsuccessful attempt must not starve the VP-free rule it preempts.
    // Remote allocation can still proceed without a free local VP.
    rule phase6_alloc ((shared_closed || linkedAppendDemand()) &&& (!rg_small_requested || (rg_small_ready
                            && !freelist.is_empty() && !vp_freelist.is_empty())) &&& (!rg_shuffle || (rg_shuffle_mask != 0 && !rg_shuffle_draining))
                      &&& !isValid(rg_rt_cfg)
                      &&& !isValid(rg_next_free) &&& !rg_space_req_in_flight
                      &&& !w_restoring &&& !rg_evicting &&& allocationCanProgress());
        Bool have_vp = !vp_freelist.is_empty();
        Maybe#(PMUSetId) alloc_set = tagged Invalid;
        if (have_vp)
            alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            Maybe#(VirtualPointer) alloc_vp <- vp_freelist.alloc();
            if (alloc_vp matches tagged Valid .v) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] ALLOC: onchip set=%0d vp=%0d", $time, px, py, s, v));
                v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_ONCHIP, set: s });
                cnt_sets_allocated <= cnt_sets_allocated + 1;
                rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                rg_space_found_dir <= tagged Invalid;
            end
        end else if (valueOf(BFS_DEPTH) > 0) begin
            Bool s0 = neighbors[0] && fifo_out_req_space[0].notFull;
            Bool s1 = neighbors[1] && fifo_out_req_space[1].notFull;
            Bool s2 = neighbors[2] && fifo_out_req_space[2].notFull;
            Bool s3 = neighbors[3] && fifo_out_req_space[3].notFull;
            UInt#(8) num_sent = (s0?1:0) + (s1?1:0) + (s2?1:0) + (s3?1:0);

            if (s0) fifo_out_req_space[0].enq(pack(msgReqSpace(px, py)));
            if (s1) fifo_out_req_space[1].enq(pack(msgReqSpace(px, py)));
            if (s2) fifo_out_req_space[2].enq(pack(msgReqSpace(px, py)));
            if (s3) fifo_out_req_space[3].enq(pack(msgReqSpace(px, py)));

            if (num_sent > 0) begin
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
            end else if (have_vp) begin
                Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
                if (oc_set matches tagged Valid .os) begin
                    offchip_hosted_last_committed.upd(truncate(pack(os)), tagged Invalid);
                    Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                    if (oc_vp matches tagged Valid .v) begin
                        v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os });
                        rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                        rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                        rg_space_found_dir <= tagged Invalid;
                        cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                    end
                end
            end
        end else if (have_vp) begin
            Maybe#(PMUSetId) oc_set <- oc_freelist.alloc();
            if (oc_set matches tagged Valid .os) begin
                offchip_hosted_last_committed.upd(truncate(pack(os)), tagged Invalid);
                Maybe#(VirtualPointer) oc_vp <- vp_freelist.alloc();
                if (oc_vp matches tagged Valid .v) begin
                    v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: os });
                    rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                    rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                    rg_space_found_dir <= tagged Invalid;
                    cnt_oc_sets_allocated <= cnt_oc_sets_allocated + 1;
                end
            end
        end
    endrule

    // ================================================================
    // Prefetch next set (double-buffer rg_next_free)
    // ================================================================
    (* preempts = "prefetch_next_set, drain_pending_vp_free" *)
    (* preempts = "phase6_alloc, prefetch_next_set" *)
    // Fire only when the allocation can actually SUCCEED. This rule preempts
    // drain_pending_vp_free (and conflicts with the ack-dealloc drain), so
    // firing uselessly while the on-chip freelist is empty starves the very
    // dealloc pipeline that would free a set: vp frees back up ->
    // fifo_pending_vp_free fills -> drain_pending_ack_dealloc blocks ->
    // fifo_pending_ack_dealloc fills -> do_ack blocks -> the reader halts
    // permanently (GH issue #2: scratch PMU froze once its unread backlog
    // covered all 128 on-chip sets).
    // Speculative allocation belongs to the current configuration. Suppress it
    // during reconfiguration, just like demand allocation and store admission.
    rule prefetch_next_set (shared_closed &&& !w_reconfiguring &&& !isValid(rg_rt_cfg) &&& !rg_small_requested &&& (!rg_shuffle || (rg_shuffle_mask != 0 && !rg_shuffle_draining))
                            &&& !isValid(rg_prefetch_free)
                            &&& isValid(rg_next_free)
                            &&& !rg_space_req_in_flight
                            &&& !rg_evicting
                            &&& !w_restoring
                            &&& !freelist.is_empty()
                            &&& !vp_freelist.is_empty()
                            &&& configured == CONFIGURED);
        Bool have_vp = !vp_freelist.is_empty();
        Maybe#(PMUSetId) alloc_set = tagged Invalid;
        if (have_vp)
            alloc_set <- freelist.alloc();
        if (alloc_set matches tagged Valid .s) begin
            Maybe#(VirtualPointer) alloc_vp <- vp_freelist.alloc();
            if (alloc_vp matches tagged Valid .v) begin
                `PMU_L2(("[%0t] PMU[%0d,%0d] PREFETCH_ALLOC: onchip set=%0d vp=%0d", $time, px, py, s, v));
                VPMapping pf_map = VPMapping { kind: LOC_ONCHIP, set: s };
                v2p_write(pack(v), tagged Valid pf_map);
                rg_prefetch_free <= tagged Valid makeVPLoc(px, py, v, 0);
                rg_prefetch_vp_ref <= tagged Valid makeVPRef(px, py, v);
                rg_prefetch_free_map <= pf_map;
            end
        end
    endrule

    // ================================================================
    // Periodic re-poll neighbors when storing off-chip or non-local
    // ================================================================

    rule tick_repoll_timer (rg_repoll_timer > 0);
        rg_repoll_timer <= rg_repoll_timer - 1;
    endrule

    (* preempts = "phase6e_repoll, drain_pending_vp_free" *)
    (* preempts = "phase6e_repoll, phase7_store" *)
    (* preempts = "phase7_store, phase6d_handle_space_rsp" *)
    (* preempts = "phase6_alloc, phase6e_repoll" *)
    (* preempts = "phase6e_repoll, phase6c_space_req" *)
    (* preempts = "accum_promote_prefetch, phase6e_repoll" *)
    rule phase6e_repoll ((!rg_small_requested || rg_small_ready) &&& !w_reconfiguring &&& !isValid(rg_rt_cfg) &&& rg_next_free matches tagged Valid .nf
                                   &&& nf.idx == 0
                                   &&& !rg_space_req_in_flight
                                   &&& !rg_evicting
                                   &&& !isValid(rg_next_to_dequeue)
                                   &&& (vpLocIsLocal(nf, px, py) ? w_nf_vp_map.kind != LOC_ONCHIP : True)
                                   &&& rg_repoll_timer == 0);

        if (!freelist.is_empty() && !vp_freelist.is_empty()) begin
            Maybe#(PMUSetId) local_set <- freelist.alloc();
            if (local_set matches tagged Valid .s) begin
                Maybe#(VirtualPointer) local_vp <- vp_freelist.alloc();
                if (local_vp matches tagged Valid .v) begin
                    `PMU_L2(("[%0t] PMU[%0d,%0d] REPOLL->LOCAL: returning old vp=%0d, using local set=%0d vp=%0d",
                            $time, px, py, nf.vp, s, v));
                    v2p_write(pack(v), tagged Valid VPMapping { kind: LOC_ONCHIP, set: s });
                    if (vpLocIsLocal(nf, px, py)) begin
                        VPMapping nf_map = w_nf_vp_map;
                        if (nf_map.kind == LOC_OFFCHIP)
                            oc_freelist.free_safe(nf_map.set);
                        // $display("[%0t] DBG PMU[%0d,%0d] VP_ENQ(repoll_local): vp=%0d", $time, px, py, nf.vp);
                        fifo_pending_vp_free.enq(nf.vp);
                    end else begin
                        fifo_pending_remote_dealloc.enq(vpLocToRef(nf));
                    end
                    rg_next_free <= tagged Valid makeVPLoc(px, py, v, 0);
                    rg_current_vp_ref <= tagged Valid makeVPRef(px, py, v);
                    rg_space_found_dir <= tagged Invalid;
                end
            end
        end else if (vpLocIsLocal(nf, px, py) && w_nf_vp_map.kind == LOC_OFFCHIP && valueOf(BFS_DEPTH) > 0) begin
            Bool s0 = neighbors[0] && fifo_out_req_space[0].notFull;
            Bool s1 = neighbors[1] && fifo_out_req_space[1].notFull;
            Bool s2 = neighbors[2] && fifo_out_req_space[2].notFull;
            Bool s3 = neighbors[3] && fifo_out_req_space[3].notFull;
            UInt#(8) num_sent = (s0?1:0) + (s1?1:0) + (s2?1:0) + (s3?1:0);

            if (s0) fifo_out_req_space[0].enq(pack(msgReqSpace(px, py)));
            if (s1) fifo_out_req_space[1].enq(pack(msgReqSpace(px, py)));
            if (s2) fifo_out_req_space[2].enq(pack(msgReqSpace(px, py)));
            if (s3) fifo_out_req_space[3].enq(pack(msgReqSpace(px, py)));

            if (num_sent > 0) begin
                rg_space_req_in_flight <= True;
                rg_space_resps_pending <= num_sent;
                rg_got_space_yes <= False;
                VPMapping nf_map = w_nf_vp_map;
                oc_freelist.free_safe(nf_map.set);
                cnt_oc_sets_freed_repoll <= cnt_oc_sets_freed_repoll + 1;
                // $display("[%0t] DBG PMU[%0d,%0d] VP_ENQ(repoll_bfs): vp=%0d", $time, px, py, nf.vp);
                fifo_pending_vp_free.enq(nf.vp);
                rg_next_free <= tagged Invalid;
                rg_current_vp_ref <= tagged Invalid;
                rg_space_found_dir <= tagged Invalid;
            end
        end
        rg_repoll_timer <= 16;
    endrule

    // ================================================================
    // Lazy eviction: triggered when data is waiting and rg_next_free is off-chip
    // ================================================================

    function Maybe#(Tuple2#(EvictRank, PMUSetId)) findEvictCandidate();
`ifdef DISABLE_PMU_EVICTION
        return tagged Invalid;
`else
        StopToken my_evict_rank = effectiveEvictRank();
        Maybe#(Tuple2#(EvictRank, PMUSetId)) candidate = tagged Invalid;
        for (Integer r = valueOf(NUM_EVICT_RANKS) - 1; r >= 0; r = r - 1) begin
            if (!isValid(candidate) && fromInteger(r) > my_evict_rank) begin
                if (evict_head[r] matches tagged Valid .phys_set)
                    candidate = tagged Valid tuple2(fromInteger(r), phys_set);
            end
        end
        return candidate;
`endif
    endfunction

    (* preempts = "start_eviction, phase7_store" *)
    (* preempts = "start_eviction, apply_evict_remove" *)
    (* preempts = "start_eviction, phase6e_repoll" *)
    (* preempts = "start_eviction, phase6b_prefer_onchip" *)
    (* preempts = "start_eviction, apply_nbr_evict_insert" *)
    (* preempts = "start_eviction, apply_ec_patch" *)
    (* preempts = "start_eviction, drain_ec_patch_overflow" *)
    // Promotion and eviction both consume the same unused off-chip spare.
    // Prefer the already-reserved SRAM page; never free an eviction's target.
    (* preempts = "accum_promote_prefetch, start_eviction" *)
    (* preempts = "accum_owner_start, start_eviction" *)
    rule start_eviction (rg_accum_owner_state == ACCUM_OWNER_IDLE
                         &&& !fifo_evict_remove.notEmpty
                         &&& !fifo_ec_patch.notEmpty &&& !isValid(rg_ec_patch_overflow)
                         &&& !rg_accum_bram_pending[1] &&& !rg_small_requested &&& !w_reconfiguring &&& rg_next_free matches tagged Valid .nf
                         &&& nf.idx == 0
                         &&& vpLocIsLocal(nf, px, py)
                         &&& w_nf_vp_map.kind == LOC_OFFCHIP
                         &&& isValid(w_data_in_msg)
                         &&& !rg_evicting
                         &&& findEvictCandidate() matches tagged Valid {.selected_rank, .cand_set});
        EvictListEntry cand = ec_read_A(cand_set);
        VPMapping cand_map = resolveA(cand.vp);

        if (ec_member.sub(ec_idx(cand_set)) == tagged Valid cand.vp
            && cand.rank == extend(selected_rank)
            && cand_map.kind == LOC_ONCHIP && cand_map.set == cand_set) begin
            VPMapping nf_map = w_nf_vp_map;

            `PMU_L1(("[%0t] PMU[%0d,%0d] EVICT_START: src_set=%0d vp=%0d rank=%0d -> dst_oc_set=%0d",
                     $time, px, py, cand_set, cand.vp, cand.rank, nf_map.set));

            rg_evicting <= True;
            rg_evict_src_set <= cand_set;
            rg_evict_dst_set <= nf_map.set;
            rg_evict_vp <= cand.vp;
            rg_evict_nf_vp <= nf.vp;
            rg_evict_idx <= 0;
            rg_evict_phase <= 0;
            rg_next_free <= tagged Invalid;
            rg_current_vp_ref <= tagged Invalid;
            ec_member.upd(ec_idx(cand_set), tagged Invalid);

            if (!isValid(cand.prev_set))
                evict_head[cand.rank] <= cand.next_set;

            if (cand.prev_set matches tagged Valid .prev)
                rg_ec_patch_overflow <= tagged Valid pack(EcPatch {
                    target: prev,
                    new_prev_set: tagged Invalid,
                    new_next_set: tagged Valid cand.next_set
                });
            if (cand.next_set matches tagged Valid .nxt)
                fifo_ec_patch.enq(pack(EcPatch {
                    target: nxt,
                    new_prev_set: tagged Valid cand.prev_set,
                    new_next_set: tagged Invalid
                }));
        end else begin
            // Use the selected list, not a rank left by a previous lease.
            // A corrupt self-link must not monopolize store arbitration.
            evict_head[selected_rank] <= (cand.rank == extend(selected_rank)
                && cand.next_set != tagged Valid cand_set) ? cand.next_set : tagged Invalid;
        end
    endrule

    (* preempts = "phase7_accum_rmw_req, do_eviction_step" *)
    (* preempts = "phase7_accum_drain_req, do_eviction_step" *)
    (* preempts = "phase8_issue_load_req, do_eviction_step" *)
    rule drive_non_rt_portb_busy;
        w_non_rt_portb_busy <= rg_nbr_bram_pending[0] || rg_evict_bram_pending
            || rg_load_bram_pending[0] || rg_accum_bram_pending[0]
            || rg_evicting || (rg_accum_owner_state != ACCUM_OWNER_IDLE)
            || oc_read_active || isValid(rg_oc_nbr_loc) || isValid(neighbor_req_dir);
    endrule

    rule do_eviction_step (rg_evicting &&& !rg_evict_bram_pending
                           &&& !w_rt_portb_in_flight
                           &&& !rg_load_bram_pending[1]
                           &&& rg_evict_phase <= extend(evict_max_phase));
        mem_bram.portB.request.put(BRAMRequest {
            write: False, responseOnWrite: False,
            address: onAddr(rg_evict_src_set, rg_evict_idx), datain: ?
        });
        rg_evict_saved_nk <= readNextKind(onAddr(rg_evict_src_set, rg_evict_idx));
        rg_evict_bram_pending <= True;
    endrule

    (* preempts = "phase7_accum_rmw_rsp, do_eviction_finish_step" *)
    (* preempts = "phase7_accum_drain_rsp, do_eviction_finish_step" *)
    (* preempts = "phase8_issue_load_rsp, do_eviction_finish_step" *)
    // Hold the SRAM response and mapping until the off-chip write is granted.
    // Eviction copies consume the same per-tile write budget as normal stores
    // and owner RMW; copying metadata is part of that tile transaction.
    rule do_eviction_finish_step (rg_evicting &&& rg_evict_bram_pending &&& oc_wr_grant_w);
        let raw <- mem_bram.portB.response.get;
        PMUTaggedTile tt = unpack(raw);
        NextKind nk = rg_evict_saved_nk;

        oc_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: ocAddr(rg_evict_dst_set, rg_evict_idx), datain: tt
        });
        pw_oc_wr_evict.send;
        oc_nk_bram.portA.request.put(BRAMRequest {
            write: True, responseOnWrite: False,
            address: ocAddr(rg_evict_dst_set, rg_evict_idx), datain: nk
        });

        if (nk == NEXT_SET) begin
            VPReference np_val = mem_np.sub(truncate(pack(rg_evict_src_set)));
            oc_np_bram.portA.request.put(BRAMRequest {
                write: True, responseOnWrite: False,
                address: truncate(pack(rg_evict_dst_set)), datain: np_val
            });
        end

        cnt_evicted_tiles_written <= cnt_evicted_tiles_written + 1;
        rg_evict_idx <= rg_evict_idx + 1;
        rg_evict_phase <= rg_evict_phase + 1;
        rg_evict_bram_pending <= False;
    endrule

    (* preempts = "do_eviction_complete, drain_pending_vp_free" *)
    rule do_eviction_complete (rg_evicting &&& !rg_evict_bram_pending
                               &&& rg_evict_phase > extend(evict_max_phase));
        // All copied payload writes precede this completion. Publish the
        // valid hosted frontier on the same commit as the new mapping, before
        // freeing the source SRAM page; partial-page frontiers stay partial.
        offchip_hosted_last_committed.upd(truncate(pack(rg_evict_dst_set)),
            hosted_page_progress.sub(truncate(pack(rg_evict_src_set))).last_committed);
        v2p_write(pack(rg_evict_vp), tagged Valid VPMapping { kind: LOC_OFFCHIP, set: rg_evict_dst_set });
        freelist.free_safe(rg_evict_src_set);
        fifo_pending_vp_free.enq(rg_evict_nf_vp);
        cnt_evictions <= cnt_evictions + 1;
        rg_evicting <= False;
    endrule

    // ================================================================
    // Drain pending remote dealloc
    // ================================================================
    rule drain_pending_dealloc;
        VPReference vr = fifo_pending_remote_dealloc.first;
        let dir = routingDirection(px, py, vr.x, vr.y);
        if (dir matches tagged Valid .dd) begin
            fifo_out_dealloc[pack(dd)].enq(pack(msgDealloc(px, py, vr, vr.x, vr.y)));
            fifo_pending_remote_dealloc.deq;
        end
    endrule

    rule drain_ack_remote_dealloc;
        VPReference vr = fifo_ack_remote_dealloc.first;
        let dir = routingDirection(px, py, vr.x, vr.y);
        if (dir matches tagged Valid .dd) begin
            fifo_out_dealloc[pack(dd)].enq(pack(msgDealloc(px, py, vr, vr.x, vr.y)));
            fifo_ack_remote_dealloc.deq;
        end
    endrule

    (* descending_urgency = "drain_pending_ack_dealloc, phase7_store" *)
    (* preempts = "drain_emit_nk_none, drain_pending_ack_dealloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase6b_prefer_onchip" *)
    (* preempts = "drain_pending_ack_dealloc, phase6_alloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase6d_handle_space_rsp" *)
    (* preempts = "drain_pending_ack_dealloc, phase6e_repoll" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_step" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_finish_step" *)
    (* preempts = "drain_pending_ack_dealloc, do_eviction_complete" *)
    (* preempts = "drain_pending_ack_dealloc, phase5_noc_receive_store" *)
    (* preempts = "drain_pending_ack_dealloc, apply_link_update" *)
    (* preempts = "drain_pending_ack_dealloc, apply_pending_nk_none" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc_1" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc_2" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_transit_dealloc_3" *)
    (* preempts = "drain_pending_ack_dealloc, phase7_accum_rmw_req" *)
    (* preempts = "drain_pending_ack_dealloc, phase7_accum_drain_req" *)
    (* descending_urgency = "drain_pending_ack_dealloc, phase8_issue_load_req" *)
    (* preempts = "drain_pending_ack_dealloc, phase4_handle_req_data" *)
    (* preempts = "drain_pending_ack_dealloc, drain_pending_vp_free" *)
    (* preempts = "drain_pending_vp_free, small_check_capacity" *)
    (* preempts = "drain_pending_ack_dealloc, small_check_capacity" *)
    (* preempts = "drain_pending_ack_dealloc, accum_owner_start" *)
    rule drain_pending_ack_dealloc (fifo_pending_ack_dealloc.notEmpty
            && (!rg_evicting || fifo_pending_ack_dealloc.first != rg_evict_vp)
            && (rg_accum_owner_state == ACCUM_OWNER_IDLE
                || fifo_pending_ack_dealloc.first != rg_owner_request.body.loc.vp));
        VirtualPointer vp = fifo_pending_ack_dealloc.first;
        let vp_entry = v2p_read_C(vp);
        if (isValid(vp_entry)) begin
            VPMapping vp_map = fromMaybe(unpack(0), vp_entry);
            (* split *)
            if (vp_map.kind == LOC_OFFCHIP) begin
                oc_freelist.free_safe(vp_map.set);
                oc_nk_bram.portA.request.put(BRAMRequest {
                    write: True, responseOnWrite: False,
                    address: ocAddr(vp_map.set, 0), datain: NEXT_PENDING
                });
                cnt_oc_sets_freed <= cnt_oc_sets_freed + 1;
            end else begin
                writeNextKind(onAddr(vp_map.set, 0), NEXT_PENDING);
                // With no older removal or patch in flight, reclaim this
                // entry immediately using the same unlink operation. The
                // deferred path remains available when ordering is unsettled.
                if (ec_member.sub(ec_idx(vp_map.set)) == tagged Valid vp) begin
                    if (!fifo_evict_remove.notEmpty && !fifo_ec_patch.notEmpty
                        && !isValid(rg_ec_patch_overflow)) begin
                        EvictListEntry entry = ec_read_A(vp_map.set);
                        if (!isValid(entry.prev_set))
                            evict_head[entry.rank] <= entry.next_set;
                        else begin
                            PMUSetId prev = fromMaybe(?, entry.prev_set);
                            EvictListEntry prev_entry = ec_read_A(prev);
                            ec_write(prev, EvictListEntry {
                                vp: prev_entry.vp, rank: prev_entry.rank,
                                next_set: entry.next_set, prev_set: prev_entry.prev_set });
                        end
                        if (entry.next_set matches tagged Valid .nxt)
                            fifo_ec_patch.enq(pack(EcPatch {
                                target: nxt,
                                new_prev_set: tagged Valid entry.prev_set,
                                new_next_set: tagged Invalid }));
                        `PMU_L1(("[%0t] PMU[%0d,%0d] FUSED_RECLAIM vp=%0d set=%0d", $time, px, py, vp, vp_map.set));
                        ec_member.upd(ec_idx(vp_map.set), tagged Invalid);
                        freelist.free_safe(vp_map.set);
                    end else
                        fifo_evict_remove.enq(vp_map.set);
                end else
                    freelist.free_safe(vp_map.set);
                cnt_sets_freed <= cnt_sets_freed + 1;
            end
            fifo_pending_vp_free.enq(vp);
        end
        fifo_pending_ack_dealloc.deq;
    endrule

    Wire#(Maybe#(ChannelMessageBits)) w_data_out_msg <- mkDWire(tagged Invalid);

    // GH #18: decouple presenting a beat from retiring it.
    //
    // Previously one beat could be outstanding: `attach` was blocked until
    // `do_ack` had finished the retirement bookkeeping, so the read path emitted
    // one beat every two cycles regardless of buffering. Retiring before
    // presenting in the same cycle is not an option -- it closes an ordering
    // cycle through eviction (do_ack -> attach -> start_eviction ->
    // apply_evict_remove -> drain_pending_ack_dealloc -> do_ack).
    //
    // Instead, load_buf is dequeued when the consumer acks, so the next head is
    // visible on the following cycle, and the acked entry waits in retire_q for
    // bookkeeping that may lag. Presentation never waits on retirement, so no
    // do_ack -> attach edge exists and the schedule stays acyclic.
    FIFOF#(LoadBufEntryBits) retire_q <- mkSizedFIFOF(2);
    Wire#(Maybe#(LoadBufEntryBits)) w_presented <- mkDWire(tagged Invalid);
    // A pt_resolve entry is never presented: the frame's payload already left
    // as its preview. attach hands it to retirement itself, as if acked.
    PulseWire pw_retire_unpresented <- mkPulseWire;

    rule attach if (load_buf.notEmpty &&& retire_q.notFull);
        w_presented <= tagged Valid load_buf.first;
        LoadBufEntry e = unpack(load_buf.first);
        if (rg_shuffle) begin
            Bool final_tile = rg_shuffle_in_final_tile || e.loc == rg_shuffle_read_final_tile;
            if (final_tile)
                e.data.t_st = rg_shuffle_out_t_st;
            if (e.loc == rg_shuffle_read_tail)
                e.data.st = rg_shuffle_out_st;
        end
        if (e.pt_resolve)
            pw_retire_unpresented.send();
        else
            w_data_out_msg <= tagged Valid pack(ChannelMessage {
                body: tagged Tag_Data tuple3(
                    tagged Tag_Tile e.data.t, e.data.st, e.data.t_st),
                id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
            });
    endrule

    // Is this the final data beat of the stream, i.e. the one the trailing
    // Tag_EndToken must follow?
    //
    // Parallel reads keep using data.et, which the read side stamps from the
    // rg_par_matrix_et latch on (is_terminator && is_last_repeat) -- a read-time
    // decision, not stored tile data. Non-parallel reads cannot use `dealloc`
    // alone: it marks the last read of EVERY chunk, and the per-tile et bit used
    // to narrow that to the last chunk. Compare against the location of the final
    // stored tile instead, snapshotted on the end-token beat.
    function Bool isFinalDataBeat(LoadBufEntry e);
        if (e.par_read)
            return e.data.et == 1;
        else if (rg_et_last_loc matches tagged Valid .fl)
            return e.dealloc && rg_data_stream_closed
                   && vpLocSamePage(e.loc, fl) && e.loc.idx == fl.idx;
        else
            return False;
    endfunction

    PulseWire do_deq <- mkPulseWire;
    rule deq if (do_deq || pw_retire_unpresented);
        load_buf.deq;
    endrule

    (*preempts = "deq, deq_failed" *)
    rule deq_failed if (do_deq);
        `PMU_L2(("[%0t] PMU[%0d,%0d] DATA_OUT: deq failed", $time, px, py));
    endrule

    PulseWire pw_shuffle_bucket_retired <- mkPulseWire;

    // Keep shuffle metadata writes out of ordinary retirement. Sharing these
    // registers with phase7_store makes BSC serialize stores and retirement
    // even in non-shuffle modes, halving resident Bufferize throughput.
    rule retire_shuffle_bucket (pw_shuffle_bucket_retired);
        Bit#(128) remaining = rg_shuffle_valid & ~(1 << rg_shuffle_bucket);
        rg_shuffle_valid <= remaining;
        rg_shuffle_reading <= False;
        rg_shuffle_announced <= False;
        if (remaining == 0) begin
            rg_shuffle_group_open <= False;
            rg_shuffle_draining <= False;
            rg_shuffle_logical_start <= True;
        end
    endrule

    PulseWire pw_capacity_matrix_retired <- mkPulseWire;

    rule do_ack (retire_q.notEmpty);
        LoadBufEntry e = unpack(retire_q.first);
        Bool final_store_retired = False;
        // Ordinary streams returned capacity at their final storage read.
`ifdef STORAGE_CAPACITY_TRACE
        if (!rg_shuffle && !rg_passthrough && !e.par_read
            && e.dealloc && !isValid(e.next))
            $display("[%0t] STORAGE_FINAL_RETIRED[%0d,%0d]", $time, px, py);
`endif
        if (rg_shuffle && !isValid(e.next)) begin
            if (e.loc != rg_shuffle_read_tail)
                $fatal(1, "PMU[%0d,%0d] shuffle bucket %0d ended before its stored tail", px, py, rg_shuffle_bucket);
            pw_shuffle_bucket_retired.send();
        end
        if (!e.par_read && e.dealloc &&& rg_last_stored_loc matches tagged Valid .last_loc
                &&& vpLocSamePage(e.loc, last_loc) &&& e.loc.idx == last_loc.idx)
            final_store_retired = True;
        // $display("[%0t] DBG DO_ACK: vp=%0d idx=%0d dealloc=%0d has_next=%0d",
        //          $time, e.loc.vp, e.loc.idx, e.dealloc, isValid(e.next));
        `PMU_L1(("[%0t] PMU[%0d,%0d] DATA_OUT: vp=%0d idx=%0d origin x=%0d y=%0d tile=%h st=%0d preview=%0d resolve=%0d",
        $time, px, py, e.loc.vp, e.loc.idx, e.loc.x, e.loc.y, e.data.t, e.data.st,
        pack(e.pt_preview), pack(e.pt_resolve)));
        if (!e.pt_resolve)
            cnt_data_out <= cnt_data_out + 1;

        if (rg_pr_reading) begin
            if (e.next matches tagged Valid .nloc) begin
                PMUReadReq nreq = PMUReadReq {
                    x: nloc.x, y: nloc.y, vp: nloc.vp, idx: nloc.idx,
                    dealloc: False, st: 0 };
                rg_next_to_dequeue <= tagged Valid nreq;
            end else begin
                rg_pr_reading <= False;
                rg_next_to_dequeue <= tagged Invalid;

                UInt#(16) n_chunks = rg_parallel_linear_to_blocked
                                        ? rg_parallel_n
                                        : rg_par_rows_per_mgroup;
                UInt#(16) heads_per_mg = rg_parallel_linear_to_blocked
                                            ? rg_par_rows_per_mgroup
                                            : rg_parallel_n;
                Bool last_cc = (rg_pr_chunk_col + 1 >= n_chunks);
                Bool last_mg = (rg_pr_read_mgroup_idx + 1 >= rg_parallel_m);
                // Output stop-token level this just-finished sub-block terminates
                // on (mirrors phase8_issue_load_rsp / golden model). A repeat
                // SECTION is the run of sub-blocks up to and including the one
                // whose level reaches rg_repeat_rank.
                StopToken sect_st = rg_parallel_linear_to_blocked
                    ? ((last_cc && last_mg) ? 4 : (last_cc ? 3 : 2))
                    : ((last_cc && last_mg) ? 2 : 1);
                Bool is_section_end = (sect_st >= rg_repeat_rank);
                Bool repeats_remain = (rg_internal_repeat_max > 0
                    && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max);

                if (is_section_end && repeats_remain) begin
                    // Replay the whole st>=repeat_rank section: restore the read
                    // cursor to the section start and re-emit its head ref. The
                    // accept-token path consumes it and re-reads the section
                    // (chunk_col / m-group advances within the section then flow
                    // normally, including rank>=4 m-group self-issue below).
                    rg_internal_repeat_ctr <= rg_internal_repeat_ctr + 1;
                    rg_parallel_heads <= rg_sect_start_heads;
                    rg_pr_chunk_col <= rg_sect_start_chunk_col;
                    rg_pr_read_mgroup_idx <= rg_sect_start_mgroup;
                    VPStorageLoc sect_head = rg_sect_start_heads[0];
                    rg_par_pending_token <= tagged Valid TokenOut {
                        head: vpLocToRef(sect_head), st: 0, t_st: 0, et: 0 };
                    `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: section done (st=%0d), repeat %0d/%0d",
                             $time, px, py, sect_st, rg_internal_repeat_ctr + 1, rg_internal_repeat_max));
                end else begin
                    if (is_section_end) begin
                        rg_internal_repeat_ctr <= 0;
                        rg_par_new_section <= True;
                    end
                    UInt#(16) next_cc = rg_pr_chunk_col + 1;
                    if (next_cc < n_chunks) begin
                        rg_pr_chunk_col <= next_cc;
                        VPStorageLoc first_head = rg_parallel_heads[0];
                        // For a parallel-accum read, ride the stream end token on the
                        // ref that drives the FINAL sub-block (last chunk of the last
                        // m-group of the final matrix) so the RMU acks ref-end only
                        // after the whole matrix is read and its data end token (on
                        // the final data tile) has gone out. L2B/non-accum reads
                        // carry their end token on the store-emitted tokens, so leave
                        // those refs at et=0.
                        Bool drives_final_subblk = rg_par_accum_read
                            && (rg_par_matrix_et == 1)
                            && (next_cc + 1 == n_chunks)
                            && (rg_pr_read_mgroup_idx + 1 == rg_parallel_m);
                        rg_par_pending_token <= tagged Valid TokenOut {
                            head: vpLocToRef(first_head), st: 0, t_st: 0,
                            et: (drives_final_subblk ? 1 : 0) };
                        `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: sub-block done, emitting ref for chunk_col %0d",
                                 $time, px, py, next_cc));
                    end else begin
                        rg_pr_chunk_col <= 0;
                        UInt#(16) next_mg = rg_pr_read_mgroup_idx + 1;
                        if (next_mg >= rg_parallel_m) begin
                            // Reordering means the final physical store need not
                            // be the final output. Record retirement only after
                            // the entire matrix's last repeat. Close can arrive
                            // before, with, or after this retirement; the later
                            // CReg port in phase7 observes the simultaneous case.
                            final_store_retired = True;
                            // Matrix fully read on its last repeat: reset the
                            // parallel counters/head-table cursor and release the
                            // input backpressure for the next matrix.
                            rg_pr_read_mgroup_idx <= 0;
                            rg_all_row_head_count <= 0;
                            rg_par_head_in_mgroup <= 0;
                            rg_parallel_mgroup_idx <= 0;
                            rg_par_matrix_buffered <= False;
                            pw_capacity_matrix_retired.send();
                            rg_par_matrix_et <= 0;
                            rg_par_matrix_head_st <= 0;
                            // Parallel-accum self-advance ends with the matrix;
                            // the next matrix re-arms it at its drain.
                            rg_par_accum_read <= False;
                            // rg_par_new_section is already set True above (matrix
                            // completion is a section end: st=4 >= repeat_rank), so
                            // do not write it again here -- a second write to the
                            // same register in one rule is illegal (G0004).
                            //
                            // Drop any stale read-side self-loop token left in the
                            // lookahead / pending slots from this matrix's final
                            // sub-block. Otherwise phase8_consume_lookahead would
                            // fire on it after the reset and re-issue an m-group-0
                            // load from vr_all_row_heads[0] -- but those heads have
                            // just been deallocated (last-repeat set frees), and the
                            // next matrix has not been stored yet (one-matrix-at-a-
                            // time blocks the store during the read), so the load
                            // targets freed memory and deadlocks. Clearing them makes
                            // the read wait for the next matrix's store-emitted head
                            // token (consumed via phase8_accept_token), exactly like
                            // the rank-4 matrix-to-matrix transition. The one-matrix
                            // backpressure guarantees the lookahead slot cannot hold
                            // a real next-matrix token here, so nothing is lost.
                            pw_lookahead_consumed.send();
                            rg_par_pending_token <= tagged Invalid;
                            `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: matrix complete, resetting parallel state",
                                     $time, px, py));
                        end else begin
                            rg_pr_read_mgroup_idx <= next_mg;
                            // During a matrix-level (rank>=4) replay the store's
                            // m-group tokens do not re-arrive; self-issue the next
                            // m-group's head from the (still-resident) table. The
                            // parallel-accum read also self-advances m-groups
                            // (fill suppressed the per-m-group store tokens), so
                            // it needs the same self-issue regardless of repeat.
                            // A completed section resets the counter below, but
                            // this rule still observes its old value. Do not let
                            // a rank-3 replay synthesize readiness for the next
                            // m-group; wait for its store-emitted token instead.
                            if ((!is_section_end && rg_internal_repeat_ctr > 0) || rg_par_accum_read) begin
                                UInt#(TLog#(MAX_PARALLEL_HEADS)) nmg_base = truncate(next_mg * heads_per_mg);
                                VPStorageLoc nmg_head = vr_all_row_heads[nmg_base];
                                // When each m-group is a single chunk (n_chunks==1),
                                // the final sub-block is driven by this m-group-
                                // advance ref, so ride the end token here for the
                                // last m-group of the final matrix (chunk-advance ref
                                // above never fires in that case).
                                Bool drives_final_subblk = rg_par_accum_read
                                    && (rg_par_matrix_et == 1)
                                    && (n_chunks <= 1)
                                    && (next_mg + 1 == rg_parallel_m);
                                rg_par_pending_token <= tagged Valid TokenOut {
                                    head: vpLocToRef(nmg_head), st: 0, t_st: 0,
                                    et: (drives_final_subblk ? 1 : 0) };
                            end
                            `PMU_L1(("[%0t] PMU[%0d,%0d] PAR_READ: m-group %0d complete",
                                     $time, px, py, rg_pr_read_mgroup_idx));
                        end
                    end
                end
            end
        end else if (e.pt_preview) begin
            // The reader is still parked on this frame (rg_pt_tail_sent). Its
            // pt_resolve read retires it and continues the stream; a preview
            // carries no successor and must not end the read here.
            noAction;
        end else if (rg_chained_chunks > 0) begin
            // The issue side has already started a later chunk. Retiring this
            // older chunk must neither reissue it nor consume another token.
            if (!isValid(e.next)) begin
                if (rg_internal_repeat_max > 0
                    && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max) begin
                    rg_internal_repeat_ctr <= rg_internal_repeat_ctr + 1;
                end else begin
                    if (rg_internal_repeat_max > 0)
                        rg_internal_repeat_ctr <= 0;
                    pw_chained_chunk_retired.send();
                    if (rg_chained_chunks == 1)
                        rg_next_to_dequeue <= rg_chained_issue_context;
                end
            end
        end else if (e.next matches tagged Valid .nloc) begin
            Bool cont_dealloc = isValid(rg_next_to_dequeue) ? rg_next_to_dequeue.Valid.dealloc : False;
            StopToken cont_st = isValid(rg_next_to_dequeue) ? rg_next_to_dequeue.Valid.st : rg_repeat_st;
            PMUReadReq nreq = PMUReadReq {
                x: nloc.x, y: nloc.y, vp: nloc.vp, idx: nloc.idx,
                dealloc: cont_dealloc,
                st: cont_st };
            rg_next_to_dequeue <= tagged Valid nreq;
        end else begin
            if (rg_internal_repeat_max > 0
                && rg_internal_repeat_ctr + 1 < rg_internal_repeat_max) begin
                rg_internal_repeat_ctr <= rg_internal_repeat_ctr + 1;
                rg_next_to_dequeue <= tagged Invalid;
            end else begin
                if (rg_internal_repeat_max > 0)
                    rg_internal_repeat_ctr <= 0;
                Maybe#(VPStorageLoc) retire_lookahead = rg_token_lookahead_loc;
                Bool retire_dealloc = rg_token_lookahead_dealloc;
                StopToken retire_st = rg_token_lookahead_st;
                if (retire_lookahead matches tagged Valid .la_loc) begin
                    if (rg_small_ready) rg_small_read_iteration <= 1;
                    rg_chained_issue_context <= tagged Invalid;
                    Bool la_dealloc = retire_dealloc;
                    StopToken la_st = retire_st;
                    if (rg_internal_repeat_max > 1) begin
                        rg_repeat_base <= la_loc;
                        rg_repeat_st <= la_st;
                        rg_repeat_dealloc <= retire_dealloc;
                        rg_loads_initiated <= 1;
                        la_dealloc = False;
                    end
                    rg_next_to_dequeue <= tagged Valid PMUReadReq {
                        x: la_loc.x, y: la_loc.y, vp: la_loc.vp, idx: 0,
                        dealloc: la_dealloc, st: la_st
                    };
                    rg_next_pending_load <= tagged Valid la_loc;
                    pw_lookahead_consumed.send();
                    `PMU_L1(("[%0t] PMU[%0d,%0d] DO_ACK_CONSUME_LOOKAHEAD: vp=%0d",
                             $time, px, py, la_loc.vp));
                end else begin
                    rg_next_to_dequeue <= tagged Invalid;
                end
            end
        end

        // Crossing to a new PAGE is what arms the next load: phase5_noc_receive_load
        // only delivers tiles, so if this is skipped no further request is ever
        // issued and the read path stops dead with every probe looking healthy.
        // Comparing VP numbers alone missed the case where the NEXT_SET successor
        // reuses the number of the page just finished (GH #2, cycle 3,648,664).
        // A page read over the NoC has no self-chain: the responder streams the
        // frames of one set and hands back the NEXT_SET target, so this is the
        // only place the following page is ever requested. Identify pages by
        // owner AND number -- VP spaces are per-PMU and numbers get recycled, so
        // a successor that happens to reuse the current number is still a
        // different page (GH #2: that collision stopped the read dead at cycle
        // 3,648,664, with nothing in flight and every probe reading healthy).
        Bool next_is_new_page = case (e.next) matches
            tagged Valid .nloc : !vpLocSamePage(nloc, e.loc);
            default            : False;
        endcase;
        Bool next_already_issued = e.next_issued;

        if (e.next matches tagged Valid .nloc
            &&& rg_chained_chunks == 0
            &&& next_is_new_page &&& !next_already_issued) begin
            `PMU_L1(("[%0t] PMU[%0d,%0d] ACK_BATON: from vp=%0d idx=%0d owner=(%0d,%0d) to vp=%0d owner=(%0d,%0d) pend_valid=%0d",
                     $time, px, py, e.loc.vp, e.loc.idx, e.loc.x, e.loc.y,
                     nloc.vp, nloc.x, nloc.y,
                     pack(isValid(rg_next_pending_load))));
            if (!isValid(rg_next_pending_load))
                rg_next_pending_load <= e.next;
        end

        // Assertion (GH #2): on a plain sequential walk the only legal same-page
        // successor is the next frame. Anything else means the walk followed a
        // stale NEXT_SET/np link -- the metadata of a recycled set -- and is
        // about to re-enter a page it just finished (which it then deallocates,
        // leaving the follow-up request unanswerable).
        // Excluded: parallel reads walk m-group row heads and repeats re-read a
        // frame, so both revisit indices by design.
        if (`DEBUG_PMU_WATCH != 0) begin
            if (e.next matches tagged Valid .nloc
                &&& !e.par_read &&& !rg_par_accum_read
                &&& rg_internal_repeat_max == 0
                &&& nloc.vp == e.loc.vp
                &&& nloc.x == e.loc.x &&& nloc.y == e.loc.y
                &&& nloc.idx != e.loc.idx + 1)
                $display("[%0t] PMU[%0d,%0d] BUG SELF_LOOP_NEXT: at vp=%0d idx=%0d owner=(%0d,%0d) next idx=%0d dealloc=%0d",
                         $time, px, py, e.loc.vp, e.loc.idx, e.loc.x, e.loc.y,
                         nloc.idx, pack(e.dealloc));
        end

        if (e.dealloc) begin
            Bool e_local = vpLocIsLocal(e.loc, px, py);
            if (e.par_read) begin
                // Parallel reads overload e.next for sub-block traversal control,
                // so the generic last_frame heuristic below does not apply. The
                // load-issue stage already set dealloc exactly on the read that
                // consumed a row's last frame (set boundary) on the last repeat,
                // so free that row's set now. (Each row is its own VP; freeing it
                // reclaims all of the row's frames at once.)
                if (e_local)
                    fifo_pending_ack_dealloc.enq(e.loc.vp);
                else
                    fifo_ack_remote_dealloc.enq(vpLocToRef(e.loc));
            end else begin
                VPMapping e_map = e_local ? resolveB(e.loc.vp)
                                          : VPMapping { kind: LOC_ONCHIP, set: 0 };
                PMUFrameId max_idx = frpsMaxIdx(e_map.kind);
                Bool last_frame = (e.loc.idx == max_idx)
                    || !isValid(e.next)
                    || (isValid(e.next) && !vpLocSamePage(fromMaybe(?, e.next), e.loc));
                if (last_frame && e_local) begin
                    if (rg_small_ready)
                        small_free.enq(makeVPLoc(px, py, e.loc.vp, 0));
                    else fifo_pending_ack_dealloc.enq(e.loc.vp);
                end else if (last_frame && !e_local) begin
                    fifo_ack_remote_dealloc.enq(vpLocToRef(e.loc));
                end
            end
        end

        if (final_store_retired)
            rg_last_store_retired[0] <= True;
        // End may arrive after the final parallel load was issued, so its
        // read-time et bit alone cannot cover every close/retirement ordering.
        if (isFinalDataBeat(e)
            || (e.par_read && final_store_retired && rg_data_stream_closed))
            rg_data_et_pending[0] <= True;
        retire_q.deq;
    endrule

    rule display_fifo_pending_ack_dealloc_full if (`PMU_PERF_COUNTERS_DISPLAY != 0 && `DEBUG_PMU_WATCH != 0 && !fifo_pending_ack_dealloc.notFull);
        $display("PMU[%0d,%0d] FIFO_PENDING_ACK_DEALLOC is full", px, py);
    endrule


    Wire#(Bool) w_data_out_activity <- mkDWire(False);
    Wire#(Bool) w_token_out_activity <- mkDWire(False);

    PulseWire ack_data_out <- mkPulseWire;
    (* fire_when_enabled *)
    rule do_ack_data_out if (ack_data_out);
        w_data_out_activity <= True;
        // ack() cannot say WHICH beat it acked, so recompute what dataout offered.
        // A trailing Tag_EndToken has no load_buf entry behind it, so it must not
        // arm the entry-retirement path.
        if (isValid(w_data_out_msg))
            do_deq.send();
        else
            rg_data_et_pending[1] <= False;
    endrule

    (* fire_when_enabled *)
    rule track_shuffle_final_tile (rg_shuffle && ack_data_out
                                  &&& w_presented matches tagged Valid .raw);
        LoadBufEntry e = unpack(raw);
        if (e.loc == rg_shuffle_read_final_tile)
            pw_shuffle_enter_final.send();
    endrule

    // attach only presents while retire_q has room, so this enq always has a slot;
    // the watchdog exists because a dropped push would silently strand a page.
    rule push_retire ((ack_data_out || pw_retire_unpresented)
                      &&& w_presented matches tagged Valid .eb);
        retire_q.enq(eb);
    endrule
    (* preempts = "push_retire, push_retire_failed" *)
    rule push_retire_failed ((ack_data_out || pw_retire_unpresented) &&& isValid(w_presented));
        $display("[%0t] PMU[%0d,%0d] BUG RETIRE_Q_PUSH_DROPPED", $time, px, py);
    endrule

    // Parallel store refs announce row-group readiness. Exposing one during
    // an active sub-block lets lookahead spend it as a read-continuation ref;
    // the displaced continuation can then be overwritten by the next do_ack.
    // Admit store refs only at first-pass row-group boundaries. Replays and
    // intra-group steps are driven by the read-side continuation slot.
    function Bool storeTokenVisible();
        return isValid(rg_pending_token_out[0])
            && (!rg_parallel_active || (!rg_pr_reading
                && !isValid(rg_next_to_dequeue) && rg_pr_chunk_col == 0
                && rg_internal_repeat_ctr == 0));
    endfunction
    Wire#(Bool) w_store_token_visible <- mkDWire(False);
    rule snapshot_store_token_visible;
        w_store_token_visible <= storeTokenVisible();
    endrule

    PulseWire ack_token_out <- mkPulseWire;
    (* fire_when_enabled *)
    rule do_ack_token_out if (ack_token_out);
        // dataout() emits only ONE token, prioritizing the store-side
        // eligible rg_pending_token_out over the read-side rg_par_pending_token. Clear
        // only the one that was actually emitted; clearing both would silently
        // drop the lower-priority read self-loop ref when the two contend in the
        // same cycle (store m-group head vs read chunk-col/section ref), stalling
        // the parallel read. This collision happens once one-matrix-at-a-time
        // backpressure makes the store run concurrently with the read.
        if (w_store_token_visible)
            rg_pending_token_out[1] <= tagged Invalid;
        else if (isValid(rg_par_pending_token))
            rg_par_pending_token <= tagged Invalid;
        else
            // Neither slot was occupied, so what dataout offered was the trailing
            // Tag_EndToken.
            rg_token_et_pending[1] <= False;
        w_token_out_activity <= True;
    endrule

    // The token path has nothing further to emit: both ref slots are empty (checked
    // by dataout) and no accumulator drain is still in flight that would produce one
    // more ref after the end token. Without this the trailing ref end token could
    // overtake an accum drain token that lands a couple of cycles later.
    Bool token_stream_quiet = !rg_accum_waiting && !rg_accum_bram_pending[1]
                              && !rg_accum_dirty
                              && !rg_accum_reducing;

    rule snapshot_oc_rd_credit_wanted (!w_reconfiguring && !w_restoring);
        Bool rd_w = False;
        if (isValid(rg_next_pending_load) && !oc_read_active && configured == CONFIGURED) begin
            VPStorageLoc loc = fromMaybe(?, rg_next_pending_load);
            if (vpLocIsLocal(loc, px, py)) begin
                VPMapping loc_map = w_pending_load_vp_map;
                rd_w = (loc_map.kind == LOC_OFFCHIP);
            end
        end
        rg_oc_rd_want_snap <= rd_w || neighbor_read_credit_wanted || (isValid(rg_rt_cfg) && rt_oc_rd_want)
            || (rg_accum_owner_state == ACCUM_OWNER_READ && rg_owner_mapping.kind == LOC_OFFCHIP);
    endrule

    // Split from the read snapshot: this one observes same-cycle data input,
    // which may depend on the reader's final-read publication.
    rule snapshot_oc_wr_credit_wanted (!w_reconfiguring && !w_restoring);
        Bool wr_w = False;
        if (rg_next_free matches tagged Valid .nf_guard
            &&& configured == CONFIGURED
            // Request for queued store data, not an idle off-chip spare. Keep
            // requesting through a burst without waiting for a grant or banking
            // one. Owner RMW and eviction advertise their own demand below.
            &&& w_data_in_msg matches tagged Valid .store_msg
            &&& store_msg.body matches tagged Tag_Data {.store_data, .*, .*}
            &&& store_data matches tagged Tag_Tile .store_tile
            &&& (!isValid(rg_accum_rank) || !rg_accum_filled)) begin
            VPStorageLoc loc = nf_guard;
            Bool is_local = vpLocIsLocal(loc, px, py);
            VPMapping loc_map = is_local ? w_nf_vp_map
                                         : VPMapping { kind: LOC_ONCHIP, set: 0 };
            wr_w = is_local && loc_map.kind == LOC_OFFCHIP
                && !(isValid(rg_accum_rank) && !rg_parallel_active
                     && loc.idx == 0 && rg_accum_reclaim_grace != 0);
        end
        rg_oc_wr_want_snap <= wr_w || (isValid(rg_rt_cfg) && rt_oc_wr_want)
            || (rg_evicting && rg_evict_bram_pending)
            || (rg_accum_owner_state == ACCUM_OWNER_WRITE && rg_owner_mapping.kind == LOC_OFFCHIP);
    endrule

    rule small_begin_release (rg_small_ready && rg_data_stream_closed && rg_token_stream_closed
                          && !isValid(rg_token_lookahead_loc) && rg_chained_chunks == 0
                          && !isValid(rg_next_to_dequeue) && !isValid(rg_next_pending_load)
                          && !retire_q.notEmpty && !load_buf.notEmpty
                          && !rg_load_bram_pending[1] && !w_reconfiguring);
        rg_small_ready <= False;
        rg_small_releasing <= True;
        rg_small_release_idx <= 0;
    endrule

    rule small_release (rg_small_releasing && rg_small_count != 0 && !w_reconfiguring);
        match {.vp, .ps} = small_reservations.sub(truncate(pack(rg_small_release_idx)));
        freelist.free_safe(ps);
        vp_freelist.free_safe(vp);
        v2p_write(pack(vp), tagged Invalid);
        mem_nk_head.upd(truncate(pack(ps)), NEXT_PENDING);
        rg_small_count <= rg_small_count - 1;
        rg_small_release_idx <= rg_small_release_idx + 1;
        cnt_sets_freed <= cnt_sets_freed + 1;
        if (rg_small_count == 1) begin
            rg_small_releasing <= False;
            rg_small_requested <= False;
            rg_internal_repeat_max <= rg_small_repeats > 1 ? rg_small_repeats : 0;
        end
    endrule

    // Debug-only stall probe: dump the pending-load state periodically so a
    // silently-wedged read path (GH #2) is visible in the log.
    Reg#(UInt#(32)) rg_stall_probe_ctr <- mkReg(0);
    rule state_probe (configured == CONFIGURED);
        rg_stall_probe_ctr <= rg_stall_probe_ctr + 1;
        if (rg_stall_probe_ctr % 8192 == 8190) begin
            `PMU_L1(("[%0t] PMU[%0d,%0d] STATE_PROBE: lbuf_ne=%0d pend_ack=%0d ackdl_ne=%0d vpfree_ne=%0d vpfl_empty=%0d pf_valid=%0d nf_valid=%0d evicting=%0d pend_load=%0d",
                     $time, px, py, pack(load_buf.notEmpty),
                     pack(retire_q.notEmpty),
                     pack(fifo_pending_ack_dealloc.notEmpty),
                     pack(fifo_pending_vp_free.notEmpty),
                     pack(vp_freelist.is_empty()),
                     pack(isValid(rg_prefetch_free)), pack(isValid(rg_next_free)),
                     pack(rg_evicting), pack(isValid(rg_next_pending_load))));
        end
    endrule
    rule stall_probe (isValid(rg_next_pending_load));
        if (rg_stall_probe_ctr % 8192 == 8191) begin
            VPStorageLoc pl = fromMaybe(?, rg_next_pending_load);
            NextKind pnk = (w_pending_load_vp_map.kind == LOC_ONCHIP)
                ? readNextKind(onAddr(w_pending_load_vp_map.set, pl.idx))
                : NEXT_PENDING;
            `PMU_L1(("[%0t] PMU[%0d,%0d] STALL_PROBE: pend vp=%0d idx=%0d kind=%0d set=%0d nk=%0d oc_active=%0d grant=%0d want=%0d lbuf_nf=%0d lbp=%0d abp=%0d nbp=%0d ebp=%0d",
                     $time, px, py, pl.vp, pl.idx,
                     pack(w_pending_load_vp_map.kind), w_pending_load_vp_map.set,
                     pnk, pack(oc_read_active), pack(oc_rd_grant_w),
                     pack(rg_oc_rd_want_snap), pack(load_buf.notFull),
                     pack(rg_load_bram_pending[1]), pack(rg_accum_bram_pending[1]),
                     pack(rg_nbr_bram_pending[0]), pack(rg_evict_bram_pending)));
        end
    endrule

    // ================================================================
    // CommitIFC interfaces
    // ================================================================
    method Bool fifo_replay_active=fifo_replay && isValid(fifo_output_owner);
    method Maybe#(Tuple2#(Bool,StopToken)) fifo_replay_meta;
        Maybe#(Tuple2#(Bool,StopToken)) result=tagged Invalid;
        if(fifo_replay && isValid(fifo_output_owner)) begin
            if(fifo_at_end) result=tagged Valid tuple2(False,0);
            else if(shared_response.notEmpty) result=tagged Valid tuple2(True,shared_response.first.st);
        end
        return result;
    endmethod
    method Action fifo_replay_allow(Bool allowed);replay_allowed<=allowed;endmethod
    method Bool fifo_replay_accepted=replay_allowed && fifo_replay && isValid(fifo_output_owner) && w_data_in_accept;
    // Account the accepted offer, not the FIFO head after concurrent capture.
    // Reading shared_response here couples bookkeeping to the SRAM capture
    // schedule and can let a store fire without its logical-capacity reserve.
    method Maybe#(Tuple2#(Bool,StopToken)) fifo_replay_commit;
        Maybe#(Tuple2#(Bool,StopToken)) result=tagged Invalid;
        if(replay_allowed && fifo_replay && isValid(fifo_output_owner) && w_data_in_accept
            &&& w_data_in_msg matches tagged Valid .cm) begin
            case(cm.body) matches
                tagged Tag_Data {.d,.st,.*}: result=tagged Valid tuple2(True,st);
                tagged Tag_EndToken: result=tagged Valid tuple2(False,0);
            endcase
        end
        return result;
    endmethod


    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED || isValid(fifo_input_owner));
            ChannelMessage cm_din = unpack(bits);
            external_data_offered.send;
            if (isValid(rg_rt_cfg))
                w_rt_data_in <= tagged Valid cm_din;
            else if(isValid(fifo_input_owner) && cm_din.id.sid==fromMaybe(?,fifo_input_owner).sid)
                w_fifo_data_in<=tagged Valid cm_din;
            else w_data_in_msg <= tagged Valid cm_din;
        endmethod
        method Bool accept();
            return external_data_offered && (isValid(rg_rt_cfg) ? w_rt_data_accept : (isValid(w_fifo_data_in) ? w_fifo_data_accept : w_data_in_accept));
        endmethod
    endinterface

    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) if (configured == CONFIGURED);
            w_token_in_msg <= tagged Valid unpack(bits);
        endmethod
        method Bool accept();
            return w_token_in_accept;
        endmethod
    endinterface

    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout();
            Maybe#(ChannelMessageBits) result = tagged Invalid;
            result = w_data_out_msg;
            // Trailing end token: a second beat after the final real message,
            // which is why it can only be presented when there is no real message
            // to present. Ordering is safe because isFinalDataBeat only arms it
            // once that final message has been acked.
            if (!retire_q.notEmpty && !isValid(w_data_out_msg) && rg_data_et_pending[0]
                    && (!rg_shuffle || !rg_token_et_pending[0]))
                result = tagged Valid pack(ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                });
            if(!fifo_replay &&& fifo_output_owner matches tagged Valid .owner) begin
                result=tagged Invalid;
                if(shared_ends.notEmpty && shared_release[0]==shared_ends.first)
                    result=tagged Valid pack(ChannelMessage{id:owner,body:tagged Tag_EndToken});
                else if(shared_response.notEmpty) begin
                    let t=shared_response.first;
                    result=tagged Valid pack(ChannelMessage{id:owner,body:tagged Tag_Data tuple3(tagged Tag_Tile t.t,t.st,t.t_st)});
                end
            end
            if (isValid(rg_rt_cfg)) begin
                result = rt_out_q.notEmpty ? tagged Valid pack(rt_out_q.first) : tagged Invalid;
            end
            return result;
        endmethod
        method Action ack();
            if (isValid(rg_rt_cfg)) rt_output_ack.send();
            else if(!fifo_replay && isValid(fifo_output_owner)) fifo_output_ack.send();
            else ack_data_out.send();
        endmethod
    endinterface

    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout();
            // A store ref becomes visible only after its terminal metadata update
            // has been scheduled. Read-side continuation refs are already registered.
            // do_ack_token_out must use this same store-priority snapshot.
            Maybe#(TokenOut) tok_val = storeTokenVisible()
                ? rg_pending_token_out[0] : tagged Invalid;
            if (!isValid(tok_val))
                tok_val = rg_par_pending_token;
            if (rg_shuffle && isValid(rg_shuffle_index_out))
                return rg_shuffle_index_out;
            else if (tok_val matches tagged Valid .tok) begin
                Ref_Inner ref_bits = zeroExtend(pack(tok.head));
                ChannelMessage tok_cm = ChannelMessage {
                    body: tagged Tag_Data tuple3(
                        tagged Tag_Ref tuple2(ref_bits, True), tok.st, tok.t_st),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                };
                return tagged Valid pack(tok_cm);
            end else if (rg_token_et_pending[0]
                         && token_stream_quiet
                         // A parallel read is driven by a chain of refs. There are
                         // idle gaps between sub-blocks where both ref slots are
                         // temporarily empty, but the matrix is not finished. Do
                         // not let the trailing end token close the one-shot RMU
                         // output handshake during one of those gaps; the next ref
                         // would then be dropped and only the first sub-block would
                         // reach the downstream PMU.
                         && !(rg_parallel_active && rg_par_matrix_buffered)) begin
                // Trailing ref end token. Unlike the data side there is no "final
                // ref" to hang it off, so gate on the token path being quiet --
                // both slots empty AND no accumulator drain still in flight that
                // would emit one more ref after this.
                return tagged Valid pack(ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 }
                });
            end else
                return tagged Invalid;
        endmethod
        method Action ack();
            if (rg_shuffle) pw_shuffle_index_ack.send();
            else ack_token_out.send();
        endmethod
    endinterface

    interface out_req_space = map(toGet, fifo_out_req_space);
    interface out_rsp_space = map(toGet, fifo_out_rsp_space);
    interface out_dealloc   = map(toGet, fifo_out_dealloc);
    interface out_upd       = map(toGet, fifo_out_upd);
    interface out_accum_ack       = map(toGet, fifo_out_accum_ack);
    interface out_req_data  = map(toGet, fifo_out_req_data);

    interface in_req_space = map(toPut, fifo_in_req_space);
    interface in_rsp_space = map(toPut, fifo_in_rsp_space);
    interface in_dealloc   = map(toPut, fifo_in_dealloc);
    interface in_upd       = map(toPut, fifo_in_upd);
    interface in_accum_ack       = map(toPut, fifo_in_accum_ack);
    interface in_req_data  = map(toPut, fifo_in_req_data);

    method Bool has_remote_output();
        Bool pending = noc_out_fifo.notEmpty;
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1)
            pending = pending || fifo_out_req_space[d].notEmpty
                || fifo_out_rsp_space[d].notEmpty || fifo_out_dealloc[d].notEmpty
                || fifo_out_accum_ack[d].notEmpty
                || fifo_out_upd[d].notEmpty || fifo_out_req_data[d].notEmpty;
        return pending;
    endmethod

    interface noc_out = toGet(noc_out_fifo);
    interface noc_in  = toPut(noc_in_fifo);

    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
        rg_spill_origin_x <= x;
        rg_spill_origin_y <= y;
        rg_cross_neighbors <= cross_dirs;
    endmethod

    interface PMUFifoContextIfc fifo_context;
        method Action enable_reservations() if(shared_write==shared_release[0] && shared_reserved==0);
            fifo_reservations<=True;
        endmethod
        method Action reservation_demand(Bool needed);fifo_reservation_demand<=needed;endmethod
        method UInt#(32) available;
            UInt#(32) live=zeroExtend(shared_reserved-shared_release[0]);
            UInt#(32) pageSlots=fromInteger(valueOf(FRAMES_PER_SET))-zeroExtend(shared_reserved % fromInteger(valueOf(FRAMES_PER_SET)));
            if(shared_mapped[ahead_page]==1) begin
                pageSlots=pageSlots+fromInteger(valueOf(FRAMES_PER_SET));
                if(shared_mapped[ahead_page2]==1) pageSlots=pageSlots+fromInteger(valueOf(FRAMES_PER_SET));
            end
            return shared_mapped[reservation_page]==1 ? min(pageSlots,fromInteger(valueOf(FIFO_MAX_ENTRIES))-live) : 0;
        endmethod
        method Action reserve() if(fifo_reservations && shared_mapped[reservation_page]==1
             && shared_reserved-shared_release[0]<fromInteger(valueOf(FIFO_MAX_ENTRIES)));
            fifo_reserve_frame.send;
        endmethod
        method Action configure_input(GlobalPortID owner) if(shared_closed && shared_ends.notFull);
            fifo_input_owner<=tagged Valid owner;shared_closed<=False;
        endmethod
        method Action configure_output(GlobalPortID owner, Bool replay) if(!isValid(fifo_output_owner));
            fifo_output_owner<=tagged Valid owner;fifo_replay<=replay;
        endmethod
        method Bool input_closed=shared_closed;
        method Bool output_closed=!isValid(fifo_output_owner);
        method Maybe#(StreamID) input_owner=isValid(fifo_input_owner) ? tagged Valid fromMaybe(?,fifo_input_owner).sid : tagged Invalid;
        method UInt#(32) occupied_and_reserved=zeroExtend(shared_reserved-shared_release[0]);
    endinterface


    method Action reconfigure(Maybe#(StopToken) new_rank, Maybe#(UInt#(8)) new_evict_priority, Maybe#(StopToken) new_accum_rank, UInt#(16) internal_repeat, StopToken repeat_rank_in, Bool repeat_promotes_in, Maybe#(ParallelConfig) parallel_cfg, Bool accum_reduces_t_st_level, Bool token_promotes_t_st_level, Bool passthrough_in) if (rg_small_count == 0 && rg_v2p_inited && rg_ec_inited && !retire_q.notEmpty && !rg_load_bram_pending[1] && !rg_nbr_bram_pending[0] && !rg_accum_bram_pending[1] && !oc_read_active && rg_accum_owner_state == ACCUM_OWNER_IDLE && !rg_accum_waiting);
        w_reconfiguring <= True;
        rg_internal_repeat_max <= internal_repeat;
        rg_repeat_rank <= repeat_rank_in;
        rg_repeat_promotes <= repeat_promotes_in;
        rg_accum_reduces_t_st <= accum_reduces_t_st_level;
        rg_token_promotes_t_st <= token_promotes_t_st_level;
        rg_passthrough <= passthrough_in;
        rg_shuffle <= False;
        rg_shuffle_index_offset <= 0;
        // Sentinel rank selects blocking (release-on-end-token) mode.
        if (new_rank matches tagged Valid .rr &&& isReleaseOnEndTokenRank(rr))
            rg_release_on_et <= True;
        else
            rg_release_on_et <= False;
        rg_pt_reading <= False;
        rg_pt_end_stored <= False;
        rg_pt_tail_sent <= False;

        if (parallel_cfg matches tagged Valid .pcfg) begin
            UInt#(16) heads_per_group = pcfg.mode == Linear_To_Blocked
                ? zeroExtend(pcfg.rows_per_mgroup) : zeroExtend(pcfg.n);
            UInt#(32) total_heads = zeroExtend(heads_per_group) * zeroExtend(pcfg.m);
            if (pcfg.n == 0 || pcfg.m == 0 || pcfg.rows_per_mgroup == 0
                || pcfg.cols_per_chunk == 0 || heads_per_group > fromInteger(valueOf(MAX_PARALLEL_HEADS))
                || total_heads > fromInteger(valueOf(MAX_PARALLEL_HEADS)))
                $fatal(1, "invalid parallel layout dimensions or head-table capacity");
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
        rg_all_row_head_count <= 0;
        rg_par_head_in_mgroup <= 0;
        rg_parallel_mgroup_idx <= 0;
        rg_pr_chunk_col <= 0;
        rg_pr_row_in_mgroup <= 0;
        rg_pr_tile_in_chunk <= 0;
        rg_pr_reading <= False;
        rg_pr_read_mgroup_idx <= 0;
        rg_par_matrix_buffered <= False;
        rg_par_new_section <= True;
        rg_par_matrix_et <= 0;
        rg_par_matrix_head_st <= 0;
        // End-token transport state is per-stream; a reconfigure starts a new one.
        rg_data_stream_closed  <= False;
        rg_token_stream_closed <= False;
        rg_et_last_loc         <= tagged Invalid;
        rg_last_stored_loc     <= tagged Invalid;
        rg_last_store_retired[1] <= False;
        rg_release_closed      <= False;
        rg_data_et_pending[0]  <= False;
        rg_token_et_pending[0] <= False;
        rg_last_store_st       <= 0;
        rg_last_store_t_st     <= 0;
        rg_accum_dirty         <= False;
        rg_sect_start_chunk_col <= 0;
        rg_sect_start_mgroup <= 0;

        if (new_rank matches tagged Valid .r) begin
            configured <= CONFIGURED;
            rg_rank <= r;
            rg_priority <= new_evict_priority;
        end else begin
            configured <= NOT_SELECTED;
        end

        rg_accum_rank <= new_accum_rank;
        rg_accum_filled <= False;
        rg_accum_singleton_ready <= False;
        rg_accum_head_index <= 0;
        rg_accum_first_head_index <= 0;
        rg_accum_reducing <= False;
        rg_par_accum_read <= False;

        rg_head <= tagged Invalid;
        rg_last_written <= tagged Invalid;
        rg_next_to_dequeue <= tagged Invalid;
        rg_chained_issue_context <= tagged Invalid;
        rg_chained_chunks <= 0;
        rg_next_pending_load <= tagged Invalid;
        rg_internal_repeat_ctr <= 0;
        rg_loads_initiated <= 0;
        rg_token_lookahead_loc <= tagged Invalid;

        if (rg_next_free matches tagged Valid .loc &&& loc.idx != 0) begin
            rg_next_free <= tagged Invalid;
            rg_current_vp_ref <= tagged Invalid;
        end
        if (rg_prefetch_free matches tagged Valid .pf) begin
            let pf_map = rg_prefetch_free_map;
            if (pf_map.kind == LOC_ONCHIP)
                freelist.free_safe(pf_map.set);
            else
                oc_freelist.free_safe(pf_map.set);
            vp_freelist.free_safe(pf.vp);
            v2p_write(pack(pf.vp), tagged Invalid);
        end
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
        rg_pending_token_out[0] <= tagged Invalid;
        rg_par_pending_token <= tagged Invalid;
    endmethod

    method Action configure_shuffle(StopToken logical_rank, UInt#(8) num_buckets, ShuffleOffset index_offset) if (configured == CONFIGURED);
        if (logical_rank == 0 || rg_rank < logical_rank || rg_rank == maxBound
            || rg_parallel_active || isValid(rg_accum_rank) || rg_passthrough
            || rg_internal_repeat_max != 0)
            $fatal(1, "invalid shuffle configuration");
        w_reconfiguring <= True;
        if (num_buckets == 0 || num_buckets > 128)
            $fatal(1, "invalid shuffle bucket count");
        rg_shuffle <= True;
        rg_shuffle_logical_rank <= logical_rank;
        rg_shuffle_num_buckets <= num_buckets;
        rg_shuffle_index_offset <= index_offset;
        // Dynamic bucket state returns to empty when its region retires. Do
        // not reset it here: ordinary registers must retain read-before-write
        // ordering between mask acceptance, stores, and bucket retirement.
        if (rg_prefetch_free matches tagged Valid .pf) begin
            let pf_map = rg_prefetch_free_map;
            if (pf_map.kind == LOC_ONCHIP)
                freelist.free_safe(pf_map.set);
            else
                oc_freelist.free_safe(pf_map.set);
            vp_freelist.free_safe(pf.vp);
            v2p_write(pack(pf.vp), tagged Invalid);
        end
        rg_prefetch_free <= tagged Invalid;
        rg_prefetch_vp_ref <= tagged Invalid;
    endmethod

    method Action configure_small_chunk(Bool enabled, UInt#(32) slots, UInt#(16) repeats, UInt#(16) length) if (rg_small_count == 0);
        rg_small_repeats <= repeats;
        rg_small_read_iteration <= 1;
        rg_small_requested <= enabled;
        rg_small_setup <= enabled;
        rg_small_checked <= False;
        rg_small_ready <= False;
        rg_small_releasing <= False;
        rg_small_slots <= truncate(slots);
        rg_small_store_idx <= 0;
        rg_small_length <= length;
        rg_small_sum <= 0;
        rg_small_read_wait <= 0;
        rg_small_release_idx <= 0;
        small_free.clear;
    endmethod

    method Action configure_retile_transpose(Maybe#(RetileTransposeConfig) cfg)
        if (rt_fifo_in_flight[0] == 0 && rt_mem_in_flight[0] == 0 && !rt_accum_rmw_pend && rt_pg_alloc_count[0] == 0);
        rt_reconfiguring.send();
        rg_rt_cfg <= cfg;
        rt_oc_rd_want <= False;
        rt_oc_wr_want <= False;
        rt_input_seen <= False;
        rt_write_slot <= 0;
        rt_read_slot <= 0;
        rt_slots_used[0] <= 0;
        rt_write_row <= 0;
        rt_read_row <= 0;
        rt_end_seen <= False;
        rt_end_sent <= False;
        rt_out_q.clear;
        rt_mem_wr_base <= 0;
        rt_mem_used[0] <= 0;
        rt_mem_batch_q.clear;
        rt_mem_cur_tokens <= 0;
        rt_mem_cur_hidden <= 1;
        rt_mem_wr_t <= 0;
        rt_mem_wr_b <= 0;
        rt_mem_wr_idx <= 0;
        rt_mem_rd_t <= 0;
        rt_mem_rd_b <= 0;
        rt_mem_rep_idx <= 0;
        rt_blk_rep_idx <= 0;
        rt_mem_resp_meta.clear;
        rt_blk_len_q.clear;
        rt_fifo_wr_ptr <= 0;
        rt_fifo_rd_ptr <= 0;
        rt_fifo_count[0] <= 0;
        rt_accum_rmw_is_oc <= False;
        rt_pg_alloc_ptr <= 0;
        rt_pg_free_ptr <= 0;
        rt_rd_tail_addr[0] <= 0;
        rt_rd_is_oc.clear;
    endmethod

    method Action set_default();
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            rg_last_written <= tagged Invalid;
            rg_next_to_dequeue <= tagged Invalid;
            rg_head <= tagged Invalid;
            rg_next_pending_load <= tagged Invalid;
            configured <= CONFIGURED;
        end
    endmethod

    method Bool capacity_pool_active() = rg_small_ready;
    method UInt#(32) capacity_chunks_retired() = (pw_capacity_final_read ? 1 : 0) + (pw_capacity_pool_final_read ? 1 : 0)
        + (pw_capacity_final_loaded ? 1 : 0);
    method Bool capacity_final_read() = pw_capacity_final_read;
    method UInt#(2) capacity_parallel_tiles_read() =
        (pw_capacity_parallel_issue ? 1 : 0) + (pw_capacity_parallel_arrival ? 1 : 0);
    method Bool capacity_matrix_retired() = pw_capacity_matrix_retired;
    method Bool capacity_parallel() = rg_parallel_active;

    method Bool is_active();
        return rg_small_setup || rg_small_releasing || w_data_in_accept || w_token_in_accept || w_data_out_activity || w_token_out_activity || pw_shuffle_index_ack || w_rt_data_accept || rt_output_ack || (rt_pg_alloc_count[0] != 0);
    endmethod

    method Action print_stats();
        // One record per memory endpoint, keyed by chip-wide PMU coordinates.
        // Spill writes cover demand spills and evictions; reloads are off-chip reads.
        $display("MEMORY_TRAFFIC {\"x\":%0d,\"y\":%0d,\"counter_bits\":64,\"storage_spill_write_tiles\":%0d,\"storage_reload_read_tiles\":%0d,\"neighbor_store_tiles\":%0d,\"neighbor_hosted_tiles\":%0d,\"local_store_tiles\":%0d,\"evictions\":%0d,\"peak_onchip_sets\":%0d,\"onchip_sets\":%0d,\"local_only\":%0d,\"no_priority\":%0d,\"offchip_reads\":%0d,\"offchip_writes\":%0d,\"offchip_read_grants\":%0d,\"offchip_write_grants\":%0d,\"simulator_tile_bits\":%0d}",
            px, py, cnt_offchip_tiles_written + cnt_evicted_tiles_written, cnt_offchip_tiles_read,
            cnt_tiles_sent_neighbor, cnt_tiles_recv_neighbor, cnt_tiles_stored_onchip, cnt_evictions,
            rg_peak_sets_used, freelist.capacity, pack(rg_local_only), pack(rg_no_priority),
            cnt_oc_bram_reads, cnt_oc_bram_writes, cnt_oc_rd_grants, cnt_oc_wr_grants, valueOf(SizeOf#(Tile)));
        $display("OWNER_PIPELINE issued=%0d forwarded=%0d", cnt_owner_pipelined, cnt_owner_forwarded);
        $display("ISSUER_WINDOW overlap=%0d", cnt_accum_overlap);
        $display("OFFCHIP_TRANSACTIONS stores=%0d reads=%0d eviction_writes=%0d",
                 cnt_offchip_tiles_written, cnt_offchip_tiles_read, cnt_evicted_tiles_written);
        if (`PMU_PERF_COUNTERS_DISPLAY != 0) begin
            UInt#(64) onchip_in_use = fromInteger(valueOf(SETS)) - extend(freelist.num_free());
            UInt#(64) offchip_in_use = fromInteger(valueOf(OFFCHIP_SETS)) - extend(oc_freelist.num_free());
            $display("+----------------------------------------------------------");
            $display("| PMU [%0d,%0d]  (%0d on-chip sets, %0d off-chip sets, %0d tiles/set)",
                     px, py, valueOf(SETS), valueOf(OFFCHIP_SETS), valueOf(FRAMES_PER_SET));
            $display("+----------------------------------------------------------");
            $display("| Lines written:    %0d  (local: %0d, offchip: %0d, neighbor: %0d)",
                     cnt_lines_written, cnt_local_lines_written, cnt_offchip_lines_written, cnt_neighbor_lines_written);
            $display("| Lines read:       %0d  (local: %0d, offchip: %0d, neighbor: %0d)",
                     cnt_lines_read, cnt_local_lines_read, cnt_offchip_lines_read, cnt_neighbor_lines_read);
            UInt#(64) total_stored = cnt_tiles_stored_onchip + cnt_offchip_tiles_written
                                   + cnt_tiles_sent_neighbor + cnt_tiles_recv_neighbor;
            $display("| Tiles stored:     %0d  (onchip: %0d, offchip: %0d, sent_nbr: %0d, recv_nbr: %0d)",
                     total_stored, cnt_tiles_stored_onchip, cnt_offchip_tiles_written,
                     cnt_tiles_sent_neighbor, cnt_tiles_recv_neighbor);
            $display("| Tiles loaded:     %0d", cnt_tiles_loaded);
            $display("| Off-chip tiles:   %0d written, %0d read", cnt_offchip_tiles_written, cnt_offchip_tiles_read);
            $display("| Evictions:        %0d  (evicted tiles: %0d)", cnt_evictions, cnt_evicted_tiles_written);
            $display("| Data out (acks):  %0d", cnt_data_out);
            $display("+--");
            $display("| On-chip sets allocated: %0d   freed: %0d   in-use (now): %0d   peak: %0d / %0d",
                     cnt_sets_allocated, cnt_sets_freed, onchip_in_use,
                     cnt_peak_onchip_sets, valueOf(SETS));
            $display("| Off-chip sets allocated: %0d  freed: %0d   in-use (now): %0d   peak: %0d / %0d",
                     cnt_oc_sets_allocated, cnt_oc_sets_freed + cnt_oc_sets_freed_repoll, offchip_in_use,
                     cnt_peak_offchip_sets, valueOf(OFFCHIP_SETS));
            $display("| Total cycles: %0d", cnt_total_cycles);
            $display("+----------------------------------------------------------");
        end
    endmethod

    method Bool offchip_read_credit_wanted() = rg_oc_rd_want_snap;
    method Bool offchip_write_credit_wanted() = rg_oc_wr_want_snap;

    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod

endmodule

endpackage
`endif
