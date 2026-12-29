`ifdef RTL_FREEZE
package SynthBSV_PMU;

import Parameters::*;
`ifdef RTL_FREEZE
import FreezeAXI::*;
`endif
import PMUTypes::*;
import Types::*;
import Configs::*;
import BSV_PMU::*;
import CommitIfc::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import ConfigReg::*;

// Bufferize storage_limit accounting (GH #75) for one configuration, derived
// by the RMU. Admission is decided inside this boundary, next to the PMU: at
// full rate a stream final storage read lands in the cycle the stream two
// behind arrives, so the refund must be visible to admission in that cycle.
typedef struct {
    UInt#(32) limit;
    UInt#(32) unit;
    // Retile streams count tiles; each final-pass tile read returns one.
    Bool tiles;
    // A stored stream closes at this stop level.
    StopToken rank;
    Bool accum;
    // Shuffle, passthrough and external-loop accumulation ignore the limit.
    Bool exempt;
    // Shuffle and external-loop accumulation also take no refunds.
    Bool refunds;
    // Trace only: the short-stream pool may hold one filling reservation over.
    Bool pool;
} SynthPMUCapacityConfig deriving (Bits, Eq, FShow);

// One transaction contains ordinary, small-pool, and optional shuffle setup.
// Configuration remains internal to the PMU schedule; exporting its separate
// register-writing methods creates cyclic rule/method ordering requirements.
typedef struct {
    Maybe#(StopToken) new_rank;
    Maybe#(UInt#(8)) new_evict_priority;
    Maybe#(StopToken) new_accum_rank;
    UInt#(16) internal_repeat;
    StopToken repeat_rank_in;
    Bool repeat_promotes_in;
    Maybe#(ParallelConfig) parallel_cfg;
    Bool accum_reduces_t_st_level;
    Bool token_promotes_t_st_level;
    Bool passthrough_in;
    Bool small_enabled;
    UInt#(32) small_slots;
    UInt#(16) small_repeats;
    UInt#(16) small_length;
    Maybe#(Tuple3#(StopToken, UInt#(8), ShuffleOffset)) shuffle_setup;
    SynthPMUCapacityConfig capacity;
} SynthPMUConfig deriving (Bits, Eq, FShow);

interface SynthBSV_PMU_IFC;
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
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits)) out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits)) out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits)) out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits)) out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits)) in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits)) in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits)) in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits)) in_req_data;
    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;
    method Action configure(SynthPMUConfig cfg);
    method Action configuration_applied();
    method Bool streams_empty();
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

// Fixed-width runtime ports permit one generated PMU implementation to serve
// independent instances, each retaining all existing memory banks/features.
(* synthesize *)
module mkSynthBSV_PMU#(
        PMUCoord px,
        PMUCoord py,
        Bit#(NUM_DIRS) neighbor_bits,
        Bit#(4) stage_position)(SynthBSV_PMU_IFC);
`ifdef RTL_FREEZE
    Reg#(Bool) rg_internal_error <- mkReg(False);
    Vector#(1,PulseWire) pw_internal_errors <- replicateM(mkPulseWireOR);
    Bool internal_error_now = False;
    for (Integer fault = 0; fault < valueOf(1); fault = fault + 1)
        internal_error_now = internal_error_now || pw_internal_errors[fault];
    rule latch_internal_error(internal_error_now);
        rg_internal_error <= True;
    endrule
`endif
    let pmu <- mkBSV_PMU(px, py, unpack(neighbor_bits), stage_position);
    FIFOF#(SynthPMUConfig) pending <- mkSizedFIFOF(1);
    FIFOF#(Bool) applied <- mkSizedFIFOF(1);
    Reg#(Bool) ordinary_applied <- mkReg(False);
    PulseWire configuring <- mkPulseWire;
    // Do not derive exported stream gating from FIFO occupancy: applying a
    // request changes that occupancy and would order accept() before the same
    // config rule that must precede the PMU internal datapath rules.
    Reg#(Bool) transaction_busy <- mkReg(False);
    Bool blocked = transaction_busy || configuring;

    // Stream ports cross this boundary unbuffered, exactly as the PMU own
    // Commit interfaces behave inline. A FIFO here costs a cycle on every
    // token round trip and holds one more tile than the storage_limit
    // contract allows for transport. Each method only touches a wire and an
    // internal rule talks to the PMU in the same cycle. BSC cannot break a
    // scheduling cycle through an exported method, and a value method that
    // reads PMU state outranks every rule it conflicts with (one such rule
    // could never fire). Between rules it can do both, as it does for these
    // paths when the PMU is inlined.
    RWire#(ChannelMessageBits) w_data_offer <- mkRWire;
    RWire#(ChannelMessageBits) w_token_offer <- mkRWire;
    Wire#(ChannelMessageBits) w_data_presented <- mkDWire(?);
    Wire#(Bool) w_data_accepted <- mkDWire(False);
    Wire#(Bool) w_token_accepted <- mkDWire(False);
    Wire#(Maybe#(ChannelMessageBits)) w_data_out <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessageBits)) w_token_out <- mkDWire(tagged Invalid);
    PulseWire pw_data_ack <- mkPulseWire;
    PulseWire pw_token_ack <- mkPulseWire;

    // Storage-limit accounting (GH #75). Live stored chunks, including the one
    // being filled. A reference accepted by a reader keeps its reservation until
    // the final deallocating storage read; accepting a reference is not
    // consumption. Admission is per whole stream: a stream reserves on its
    // first stored tile, and once reserved its remainder is never stalled.
    // Retile streams reserve per tile, and start only if a whole unit fits.
    //
    // This must stay inside the synthesis boundary: the PMU final-read and
    // retirement pulses are combinational here, whereas exporting them creates
    // a method -> configuration -> load-rule -> method scheduling cycle, and a
    // registered copy costs a cycle at every stream boundary at limit 2.
    Reg#(SynthPMUCapacityConfig) capacity_cfg <- mkConfigReg(SynthPMUCapacityConfig {
        limit: 0, unit: 1, tiles: False, rank: 0, accum: False,
        exempt: True, refunds: False, pool: False });
    Reg#(UInt#(32)) rank_count <- mkConfigReg(0);
    Reg#(Bool) capacity_filling <- mkConfigReg(False);
    PulseWire pw_rank_inc <- mkPulseWire;
    PulseWire pw_rank_reset <- mkPulseWire;
    Wire#(UInt#(32)) w_rank_dec_amt <- mkDWire(0);
    PulseWire capacity_stalled <- mkPulseWire;
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_rank_count (pw_rank_reset || pw_rank_inc || w_rank_dec_amt != 0
`ifdef STORAGE_CAPACITY_TRACE
                           || capacity_stalled
`endif
                          );
        if (pw_rank_reset)
            rank_count <= 0;
        else begin
            UInt#(32) next_count = rank_count + (pw_rank_inc ? 1 : 0) - w_rank_dec_amt;
            rank_count <= next_count;
`ifdef STORAGE_CAPACITY_TRACE
            let c = capacity_cfg;
            if (pw_rank_inc || w_rank_dec_amt != 0 || capacity_stalled)
                $display("[%0t] STORAGE_CAPACITY[%0d,%0d] reserve=%0d retire=%0d live=%0d limit=%0d stalled=%0d pool=%0d unit=%0d",
                         $time, px, py, pack(pw_rank_inc), w_rank_dec_amt,
                         next_count, c.limit, pack(capacity_stalled), pack(c.pool), c.unit);
            if (w_rank_dec_amt > rank_count + (pw_rank_inc ? 1 : 0)
                || (pw_rank_inc && next_count > c.limit && next_count - c.limit > (c.pool ? 1 : 0)))

`ifdef RTL_FREEZE
                        pw_internal_errors[0].send();
`else
                        $fatal(1, "STORAGE_CAPACITY invariant failed");
`endif

`endif
        end
    endrule

    function Bool isTile(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        if (cm.body matches tagged Tag_Data {.d, .*, .*} &&& d matches tagged Tag_Tile .*)
            return True;
        else
            return False;
    endfunction

    // A tile waiting on capacity is not presented, so it stays in the
    // producer FIFO.
    function Bool capacityAvailable();
        let c = capacity_cfg;
        // The active pool free-slot FIFO is its capacity gate. An extra gate
        // here serializes scalar fill against same-cycle reclaim. If
        // reservation fell back to general storage, retain this gate.
        // A stream already filling holds its reservation to its stop.
        // A final storage read this cycle frees its slot this cycle.
        UInt#(32) live_now = rank_count
            - ((!c.tiles && pmu.capacity_final_read) ? 1 : 0);
        return c.exempt || pmu.capacity_pool_active || capacity_filling
            || live_now + c.unit <= c.limit;
    endfunction

    function Action reserve(ChannelMessageBits bits) = action
        let c = capacity_cfg;
        ChannelMessage cm = unpack(bits);
        if (!c.exempt) begin
            Bool is_tile = isTile(bits);
            if (is_tile && (c.tiles || !capacity_filling))
                pw_rank_inc.send();
            // Accumulation addends belong to the same live result. Its input
            // closes at npDrain(ar), matching the PMU, not at the lower
            // fill/subpiece rank. ET never reserves an empty chunk.
            Bool boundary = !is_tile;
            if (cm.body matches tagged Tag_Data {.*, .st, .*})
                boundary = st >= c.rank;
            capacity_filling <= !boundary;
        end
    endaction;

    // The RMU offers only this unit tiles and End tokens on data_in.
    rule present_data (!blocked && isValid(w_data_offer.wget));
        let bits = fromMaybe(0, w_data_offer.wget);
        if (!isTile(bits) || capacityAvailable()) begin
            pmu.data_in.datain(bits);
            w_data_presented <= bits;
        end else
            capacity_stalled.send();
    endrule
    // The reservation is taken when the PMU accepts the presented tile.
    rule reserve_accepted (!blocked && pmu.data_in.accept());
        reserve(w_data_presented);
    endrule
    rule present_token (!blocked && isValid(w_token_offer.wget));
        pmu.token_in.datain(fromMaybe(0, w_token_offer.wget));
    endrule
    rule sample_data_accept (!blocked && pmu.data_in.accept());
        w_data_accepted <= True;
    endrule
    rule sample_token_accept (!blocked && pmu.token_in.accept());
        w_token_accepted <= True;
    endrule
    // Sample only when an output is valid. An unconditional sampler conflicts
    // with phase7_accum_drain_rsp over the token-out state and, being enabled
    // every cycle, would starve it.
    rule sample_data_out (!blocked && isValid(pmu.data_out.dataout()));
        w_data_out <= pmu.data_out.dataout();
    endrule
    rule sample_token_out (!blocked && isValid(pmu.token_out.dataout()));
        w_token_out <= pmu.token_out.dataout();
    endrule
    rule forward_data_ack (!blocked && pw_data_ack);
        pmu.data_out.ack();
    endrule
    rule forward_token_ack (!blocked && pw_token_ack);
        pmu.token_out.ack();
    endrule
    rule refund_retired_chunks (!blocked && capacity_cfg.refunds
                                && (pmu.capacity_matrix_retired
                                    || pmu.capacity_parallel_tiles_read != 0
                                    || pmu.capacity_chunks_retired != 0));
        // Parallel accumulation may span several stored row groups in one
        // logical result. The PMU admits one such matrix at a time.
        let c = capacity_cfg;
        if (pmu.capacity_matrix_retired && c.accum)
            w_rank_dec_amt <= rank_count;
        else if (c.tiles)
            w_rank_dec_amt <= zeroExtend(pmu.capacity_parallel_tiles_read);
        else if (!c.accum || !pmu.capacity_parallel)
            w_rank_dec_amt <= pmu.capacity_chunks_retired;
    endrule

    Reg#(Bool) waiting_settle <- mkConfigReg(False);

    rule apply_ordinary (transaction_busy && !ordinary_applied && !waiting_settle && !applied.notEmpty);
        let c = pending.first;
        pmu.configure_small_chunk(c.small_enabled, c.small_slots, c.small_repeats, c.small_length);
        pmu.reconfigure(c.new_rank, c.new_evict_priority, c.new_accum_rank,
            c.internal_repeat, c.repeat_rank_in, c.repeat_promotes_in, c.parallel_cfg,
            c.accum_reduces_t_st_level, c.token_promotes_t_st_level, c.passthrough_in);
        if (isValid(c.shuffle_setup)) ordinary_applied <= True;
        else waiting_settle <= True;
    endrule
    rule apply_shuffle (transaction_busy && ordinary_applied && !waiting_settle);
        let c = pending.first;
        match {.rank, .buckets, .offset} = fromMaybe(?, c.shuffle_setup);
        pmu.configure_shuffle(rank, buckets, offset);
        ordinary_applied <= False;
        waiting_settle <= True;
    endrule
    rule finish_config_apply (transaction_busy && waiting_settle && !pmu.config_busy());
        pending.deq;
        applied.enq(True);
        waiting_settle <= False;
    endrule

    method Action configure(SynthPMUConfig cfg) if (!transaction_busy);
        pending.enq(cfg);
        transaction_busy <= True;
        configuring.send();
        capacity_cfg <= cfg.capacity;
        pw_rank_reset.send();
        capacity_filling <= False;
    endmethod
    method Action configuration_applied();
        applied.deq;
        transaction_busy <= False;
    endmethod
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) = w_data_offer.wset(bits);
        method Bool accept() = w_data_accepted;
    endinterface
    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) = w_token_offer.wset(bits);
        method Bool accept() = w_token_accepted;
    endinterface
    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout() = w_data_out;
        method Action ack() = pw_data_ack.send();
    endinterface
    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout() = w_token_out;
        method Action ack() = pw_token_ack.send();
    endinterface
`ifdef RTL_FREEZE
    interface memory_masters = pmu.memory_masters;
    method Bool memory_pending = pmu.memory_pending;
    method Bool memory_error = pmu.memory_error || rg_internal_error;
`endif
    interface out_req_space = pmu.out_req_space;
    interface out_rsp_space = pmu.out_rsp_space;
    interface out_dealloc = pmu.out_dealloc;
    interface out_upd = pmu.out_upd;
    interface out_accum_ack = pmu.out_accum_ack;
    interface out_req_data = pmu.out_req_data;
    interface in_req_space = pmu.in_req_space;
    interface in_rsp_space = pmu.in_rsp_space;
    interface in_dealloc = pmu.in_dealloc;
    interface in_upd = pmu.in_upd;
    interface in_accum_ack = pmu.in_accum_ack;
    interface in_req_data = pmu.in_req_data;
    interface noc_out = pmu.noc_out;
    interface noc_in = pmu.noc_in;
    method Bool streams_empty() = !transaction_busy
`ifdef RTL_FREEZE
        && !pmu.memory_pending
`endif
        ;
    method Action print_stats() = pmu.print_stats();
    method Bool has_remote_output() = pmu.has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu.set_spill_origin(x, y, cross_dirs);
    method Bool offchip_read_credit_wanted() = pmu.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = pmu.offchip_write_credit_wanted();
    method Action offchip_read_credit_grant(Bool g) = pmu.offchip_read_credit_grant(g);
    method Action offchip_write_credit_grant(Bool g) = pmu.offchip_write_credit_grant(g);
endmodule

endpackage
`else
package SynthBSV_PMU;

import Parameters::*;
import PMUTypes::*;
import PMUTokenDescriptor::*;
import Types::*;
import Configs::*;
import MemoryBackendIfc::*;
`ifndef USE_CACHE_MEMORY
import BSV_PMU::*;
`endif
import CommitIfc::*;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import ConfigReg::*;
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import Connectable::*;
import CacheTypes::*;
import CacheImports::*;
import CachePMU::*;
`ifdef CACHE_TEST_LOCAL_L2
import L2Stub::*;
`endif
`endif

// Bufferize storage_limit accounting (GH #75) for one configuration, derived
// by the RMU. Admission is decided inside this boundary, next to the PMU: at
// full rate a stream final storage read lands in the cycle the stream two
// behind arrives, so the refund must be visible to admission in that cycle.
typedef struct {
    UInt#(32) limit;
    UInt#(32) unit;
    // Retile streams count tiles; each final-pass tile read returns one.
    Bool tiles;
    // A stored stream closes at this stop level.
    StopToken rank;
    Bool accum;
    // Shuffle, passthrough and external-loop accumulation ignore the limit.
    Bool exempt;
    // Shuffle and external-loop accumulation also take no refunds.
    Bool refunds;
    // Trace only: the short-stream pool may hold one filling reservation over.
    Bool pool;
} SynthPMUCapacityConfig deriving (Bits, Eq, FShow);

// One transaction contains ordinary, small-pool, and optional shuffle setup.
// Configuration remains internal to the PMU schedule; exporting its separate
// register-writing methods creates cyclic rule/method ordering requirements.
typedef struct {
    Maybe#(StopToken) new_rank;
    Maybe#(UInt#(8)) new_evict_priority;
    Maybe#(StopToken) new_accum_rank;
    UInt#(16) internal_repeat;
    StopToken repeat_rank_in;
    Bool repeat_promotes_in;
    Maybe#(ParallelConfig) parallel_cfg;
    Bool accum_reduces_t_st_level;
    Bool token_promotes_t_st_level;
    Bool passthrough_in;
    Bool small_enabled;
    UInt#(32) small_slots;
    UInt#(16) small_repeats;
    UInt#(16) small_length;
    Maybe#(Tuple3#(StopToken, UInt#(8), ShuffleOffset)) shuffle_setup;
    Maybe#(RetileTransposeConfig) retile_transpose_cfg;
    SynthPMUCapacityConfig capacity;
} SynthPMUConfig deriving (Bits, Eq, FShow);

interface SynthBSV_PMU_IFC;
    interface PMUFifoContextIfc fifo_context;
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) fifo_data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) fifo_data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;
    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits)) out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits)) out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits)) out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits)) out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits)) in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits)) in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits)) in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits)) in_req_data;
    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;
    method Action configure(SynthPMUConfig cfg);
    method Action configuration_applied();
    method Bool streams_empty();
    method Action print_stats();
    method Bool has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs);
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
`ifdef USE_CACHE_MEMORY
    // Line port to the chip-wide L2: the cache backend only way off chip.
    interface Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)) toL2;
`endif
endinterface

// Fixed-width runtime ports permit one generated PMU implementation to serve
// independent instances, each retaining all existing memory banks/features.
(* synthesize *)
module mkSynthBSV_PMU#(
        PMUCoord px,
        PMUCoord py,
        Bit#(NUM_DIRS) neighbor_bits,
        Bit#(4) stage_position)(SynthBSV_PMU_IFC);
`ifdef USE_CACHE_MEMORY
    // The cache backend swaps the linked storage for a private L1 behind the
    // same PMU interface. Everything around it -- storage_limit admission,
    // configuration handoff, the commit ports -- is shared, so both memory
    // systems see identical admission and timing at this boundary.
    CachePMU_IFC cache_pmu <- mkCachePMU(px, py, unpack(neighbor_bits), stage_position);
    MemoryBackendIfc pmu = cache_pmu.pmu;
`ifdef CACHE_TEST_LOCAL_L2
    // Directed tests attach nothing to toL2, so a write-allocate miss would
    // never be answered; a local behavioral L2 keeps them runnable unmodified.
    // Test-only: fabric builds never set this define.
    let l2_stub <- mkL2Stub;
    mkConnection(cache_pmu.toL2, l2_stub);
`endif
`else
    let pmu <- mkBSV_PMU(px, py, unpack(neighbor_bits), stage_position);
`endif
    FIFOF#(SynthPMUConfig) pending <- mkSizedFIFOF(1);
    FIFOF#(Bool) applied <- mkSizedFIFOF(1);
    Reg#(Bool) ordinary_applied <- mkReg(False);
    PulseWire configuring <- mkPulseWire;
    // Do not derive exported stream gating from FIFO occupancy: applying a
    // request changes that occupancy and would order accept() before the same
    // config rule that must precede the PMU internal datapath rules.
    Reg#(Bool) transaction_busy <- mkReg(False);
    Bool blocked = transaction_busy || configuring;

    // Export only staged control state at the synthesis boundary. Direct
    // methods touching the allocator create rule/method scheduling cycles.
    Reg#(Bool) fifo_enable_pending <- mkReg(False);
    FIFOF#(GlobalPortID) fifo_input_configs <- mkFIFOF;
    FIFOF#(Tuple2#(GlobalPortID,Bool)) fifo_output_configs <- mkFIFOF;
    Reg#(UInt#(32)) fifo_pending_count <- mkReg(0);
    PulseWire fifo_reservation_enqueued <- mkPulseWire;
    Reg#(UInt#(32)) fifo_space_snapshot <- mkReg(0);
    Wire#(Bool) fifo_demand <- mkDWire(False);
    PulseWire fifo_reservation_applied <- mkPulseWire;
    Reg#(Bool) fifo_applied_previous <- mkReg(False);
    rule apply_fifo_enable(fifo_enable_pending);
        pmu.fifo_context.enable_reservations;fifo_enable_pending<=False;
    endrule
    (* descending_urgency = "apply_fifo_input, apply_fifo_output" *)
    rule apply_fifo_input (fifo_input_configs.notEmpty);
        if (pmu.fifo_context.can_configure_input(fifo_input_configs.first.sid)) begin
            pmu.fifo_context.configure_input(fifo_input_configs.first);
            fifo_input_configs.deq;
        end
    endrule
    rule apply_fifo_output (!fifo_input_configs.notEmpty);
        match {.owner,.replay}=fifo_output_configs.first;
        pmu.fifo_context.configure_output(owner,replay);fifo_output_configs.deq;
    endrule
    rule apply_fifo_reservation(fifo_pending_count!=0);
        pmu.fifo_context.reserve;
        
        fifo_reservation_applied.send;
    endrule
    rule count_fifo_pending (fifo_reservation_enqueued || fifo_reservation_applied);
        fifo_pending_count<=fifo_pending_count+(fifo_reservation_enqueued ? 1 : 0)-(fifo_reservation_applied ? 1 : 0);
    endrule
    rule snapshot_fifo_space (fifo_space_snapshot != pmu.fifo_context.available);
        fifo_space_snapshot<=pmu.fifo_context.available;
    endrule
    rule remember_fifo_reservation (fifo_reservation_applied || fifo_applied_previous);
        fifo_applied_previous<=fifo_reservation_applied;
    endrule
    rule drive_fifo_demand;
        pmu.fifo_context.reservation_demand(fifo_demand || fifo_pending_count!=0);
    endrule
    // The snapshot precedes the previous cycle core reservation.
    // Include that exact debt and all pending requests, without sacrificing frames.
    UInt#(32) fifo_space_debt=fifo_pending_count+(fifo_applied_previous ? 1 : 0);
    UInt#(32) safe_fifo_space=fifo_space_snapshot>fifo_space_debt
        ? fifo_space_snapshot-fifo_space_debt : 0;

    // Data ports cross this boundary unbuffered: buffering a TILE would change
    // the storage_limit transport allowance. Token output instead has its own
    // bounded lookahead queue below; references do not refund stored capacity.
    // Each exported method only touches a wire and an
    // internal rule talks to the PMU in the same cycle. BSC cannot break a
    // scheduling cycle through an exported method, and a value method that
    // reads PMU state outranks every rule it conflicts with (one such rule
    // could never fire). Between rules it can do both, as it does for these
    // paths when the PMU is inlined.
    RWire#(ChannelMessageBits) w_data_offer <- mkRWire;
    RWire#(ChannelMessageBits) w_token_offer <- mkRWire;
    Wire#(ChannelMessageBits) w_data_presented <- mkDWire(?);
    Wire#(Bool) w_data_accepted <- mkDWire(False);
    Wire#(Bool) w_token_accepted <- mkDWire(False);
    Wire#(Maybe#(ChannelMessageBits)) w_data_out <- mkDWire(tagged Invalid);
    Wire#(Maybe#(ChannelMessageBits)) w_token_out <- mkDWire(tagged Invalid);
    PulseWire pw_data_ack <- mkPulseWire;
    PulseWire pw_token_ack <- mkPulseWire;

    // Own references as soon as the core publishes them, even when the routed
    // token consumer is stalled. This is a per-PMU descriptor budget, not a
    // connection/setup table and not additional data-storage capacity. Use a
    // registered FIFO to keep external ack off the core same-cycle store path.
    // End shares the queue so it cannot overtake any outstanding reference.
    FIFOF#(PMUTokenDescriptor) token_lookahead <- mkSizedFIFOF(valueOf(PMU_TOKEN_LOOKAHEAD_DEPTH));

    // Storage-limit accounting (GH #75). Live stored chunks, including the one
    // being filled. A reference accepted by a reader keeps its reservation until
    // the final deallocating storage read; accepting a reference is not
    // consumption. Admission is per whole stream: a stream reserves on its
    // first stored tile, and once reserved its remainder is never stalled.
    // Retile streams reserve per tile, and start only if a whole unit fits.
    //
    // This must stay inside the synthesis boundary: the PMU final-read and
    // retirement pulses are combinational here, whereas exporting them creates
    // a method -> configuration -> load-rule -> method scheduling cycle, and a
    // registered copy costs a cycle at every stream boundary at limit 2.
    Reg#(SynthPMUCapacityConfig) capacity_cfg <- mkConfigReg(SynthPMUCapacityConfig {
        limit: 0, unit: 1, tiles: False, rank: 0, accum: False,
        exempt: True, refunds: False, pool: False });
    Reg#(UInt#(32)) rank_count <- mkConfigReg(0);
    Reg#(Bool) capacity_filling <- mkConfigReg(False);
    PulseWire pw_rank_inc <- mkPulseWire;
    PulseWire pw_rank_reset <- mkPulseWire;
    Wire#(UInt#(32)) w_rank_dec_amt <- mkDWire(0);
    PulseWire capacity_stalled <- mkPulseWire;
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_rank_count (pw_rank_reset || pw_rank_inc || w_rank_dec_amt != 0
`ifdef STORAGE_CAPACITY_TRACE
                           || capacity_stalled
`endif
                          );
        if (pw_rank_reset)
            rank_count <= 0;
        else begin
            UInt#(32) next_count = rank_count + (pw_rank_inc ? 1 : 0) - w_rank_dec_amt;
            rank_count <= next_count;
`ifdef STORAGE_CAPACITY_TRACE
            let c = capacity_cfg;
            if (pw_rank_inc || w_rank_dec_amt != 0 || capacity_stalled)
                $display("[%0t] STORAGE_CAPACITY[%0d,%0d] reserve=%0d retire=%0d live=%0d limit=%0d stalled=%0d pool=%0d unit=%0d",
                         $time, px, py, pack(pw_rank_inc), w_rank_dec_amt,
                         next_count, c.limit, pack(capacity_stalled), pack(c.pool), c.unit);
            if (w_rank_dec_amt > rank_count + (pw_rank_inc ? 1 : 0)
                || (pw_rank_inc && next_count > c.limit && next_count - c.limit > (c.pool ? 1 : 0)))
                $fatal(1, "STORAGE_CAPACITY invariant failed");
`endif
        end
    endrule

    function Bool isTile(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        if (cm.body matches tagged Tag_Data {.d, .*, .*} &&& d matches tagged Tag_Tile .*)
            return True;
        else
            return False;
    endfunction

    // A tile waiting on capacity is not presented, so it stays in the
    // producer FIFO.
    function Bool capacityAvailable();
        let c = capacity_cfg;
        // The active pool free-slot FIFO is its capacity gate. An extra gate
        // here serializes scalar fill against same-cycle reclaim. If
        // reservation fell back to general storage, retain this gate.
        // A stream already filling holds its reservation to its stop.
        // A final storage read this cycle frees its slot this cycle.
        UInt#(32) live_now = rank_count
            - ((!c.tiles && pmu.capacity_final_read) ? 1 : 0);
        return c.exempt || pmu.capacity_pool_active || capacity_filling
            || live_now + c.unit <= c.limit;
    endfunction

    function Action reserve(ChannelMessageBits bits) = action
        let c = capacity_cfg;
        ChannelMessage cm = unpack(bits);
        if (!c.exempt) begin
            Bool is_tile = isTile(bits);
            if (is_tile && (c.tiles || !capacity_filling))
                pw_rank_inc.send();
            // Accumulation addends belong to the same live result. Its input
            // closes at npDrain(ar), matching the PMU, not at the lower
            // fill/subpiece rank. ET never reserves an empty chunk.
            Bool boundary = !is_tile;
            if (cm.body matches tagged Tag_Data {.*, .st, .*})
                boundary = st >= c.rank;
            capacity_filling <= !boundary;
        end
    endaction;

    // The RMU offers only this unit tiles and End tokens on data_in.
`ifdef USE_CACHE_MEMORY
    rule present_exempt_data (!blocked && capacity_cfg.exempt
                             && isValid(w_data_offer.wget));
        let bits = fromMaybe(0, w_data_offer.wget);
        pmu.data_in.datain(bits);
        w_data_presented <= bits;
    endrule
    rule present_data (!blocked && !capacity_cfg.exempt
                       && isValid(w_data_offer.wget));
        let bits = fromMaybe(0, w_data_offer.wget);
        if (!isTile(bits) || capacityAvailable()) begin
            pmu.data_in.datain(bits);
            w_data_presented <= bits;
        end else
            capacity_stalled.send();
    endrule
`else
    rule present_data (isValid(w_data_offer.wget));
        let bits = fromMaybe(0, w_data_offer.wget);
        ChannelMessage offered = unpack(bits);
        Bool fifo = (pmu.fifo_context.input_owner == tagged Valid offered.id.sid);
        if (fifo || (!pmu.fifo_replay_active && !blocked && (!isTile(bits) || capacityAvailable()))) begin
            pmu.data_in.datain(bits);
            w_data_presented <= bits;
        end else if (!fifo && !pmu.fifo_replay_active && !blocked)
            capacity_stalled.send();
    endrule
`endif
    // The reservation is taken when the PMU accepts the presented tile.
    rule admit_fifo_replay (!blocked &&& pmu.fifo_replay_meta matches tagged Valid {.tile,.st});
        pmu.fifo_replay_allow(!tile || capacityAvailable());
    endrule
    rule reserve_replay (!blocked &&& pmu.fifo_replay_commit matches tagged Valid {.tile,.st});
        // reserve() consumes only tile-kind and stop metadata, not data.
        ChannelMessage accounting=unpack(0);
        accounting.body=tile ? tagged Tag_Data tuple3(tagged Tag_Tile 0,st,0) : tagged Tag_EndToken;
        reserve(pack(accounting));
    endrule
    rule reserve_accepted (!blocked && !pmu.fifo_replay_active && pmu.data_in.accept());
        ChannelMessage offered = unpack(w_data_presented);
        if (!(pmu.fifo_context.input_owner == tagged Valid offered.id.sid))
            reserve(w_data_presented);
    endrule
    rule present_token (!blocked && isValid(w_token_offer.wget));
        pmu.token_in.datain(fromMaybe(0, w_token_offer.wget));
    endrule
    rule sample_data_accept (pmu.data_in.accept());
        w_data_accepted <= True;
    endrule
    rule sample_token_accept (!blocked && pmu.token_in.accept());
        w_token_accepted <= True;
    endrule
    // Sample only when an output is valid. An unconditional sampler conflicts
    // with phase7_accum_drain_rsp over the token-out state and, being enabled
    // every cycle, would starve it.
    Reg#(Bool) rg_shuffle_cfg <- mkConfigReg(False);

    rule sample_data_out (!blocked && isValid(pmu.data_out.dataout()));
        w_data_out <= pmu.data_out.dataout();
    endrule
    rule capture_token_out (!blocked && !rg_shuffle_cfg && isValid(pmu.token_out.dataout()));
        let bits = fromMaybe(0, pmu.token_out.dataout());
        if (compactPMUToken(bits) matches tagged Valid .token) begin
            token_lookahead.enq(token);
            pmu.token_out.ack();
        end
        else
            $fatal(1, "Unsupported PMU token-output message");
    endrule
    rule sample_token_out (!blocked && !rg_shuffle_cfg && token_lookahead.notEmpty);
        w_token_out <= tagged Valid expandPMUToken(token_lookahead.first);
    endrule
    rule sample_shuffle_token_out (!blocked && rg_shuffle_cfg && isValid(pmu.token_out.dataout()));
        w_token_out <= pmu.token_out.dataout();
    endrule
    rule forward_data_ack (!blocked && pw_data_ack);
        pmu.data_out.ack();
    endrule
    rule forward_token_ack (!blocked && pw_token_ack);
        if (rg_shuffle_cfg)
            pmu.token_out.ack();
        else
            token_lookahead.deq;
    endrule
    rule refund_retired_chunks (!blocked && capacity_cfg.refunds
                                && (pmu.capacity_matrix_retired
                                    || pmu.capacity_parallel_tiles_read != 0
                                    || pmu.capacity_chunks_retired != 0));
        // Parallel accumulation may span several stored row groups in one
        // logical result. The PMU admits one such matrix at a time.
        let c = capacity_cfg;
        if (pmu.capacity_matrix_retired && c.accum)
            w_rank_dec_amt <= rank_count;
        else if (c.tiles)
            w_rank_dec_amt <= zeroExtend(pmu.capacity_parallel_tiles_read);
        else if (!c.accum || !pmu.capacity_parallel)
            w_rank_dec_amt <= pmu.capacity_chunks_retired;
    endrule

    Reg#(Bool) waiting_settle <- mkConfigReg(False);

    rule apply_ordinary (transaction_busy && !ordinary_applied && !waiting_settle && !applied.notEmpty);
        let c = pending.first;
        pmu.configure_small_chunk(c.small_enabled, c.small_slots, c.small_repeats, c.small_length);
        pmu.configure_retile_transpose(c.retile_transpose_cfg);
        pmu.reconfigure(c.new_rank, c.new_evict_priority, c.new_accum_rank,
            c.internal_repeat, c.repeat_rank_in, c.repeat_promotes_in, c.parallel_cfg,
            c.accum_reduces_t_st_level, c.token_promotes_t_st_level, c.passthrough_in);
        if (isValid(c.shuffle_setup)) ordinary_applied <= True;
        else waiting_settle <= True;
    endrule
    rule apply_shuffle (transaction_busy && ordinary_applied && !waiting_settle);
        let c = pending.first;
        match {.rank, .buckets, .offset} = fromMaybe(?, c.shuffle_setup);
        pmu.configure_shuffle(rank, buckets, offset);
        ordinary_applied <= False;
        waiting_settle <= True;
    endrule
    rule finish_config_apply (transaction_busy && waiting_settle && !pmu.config_busy());
        pending.deq;
        applied.enq(True);
        waiting_settle <= False;
    endrule

    // A configuration may not discard descriptors owned by the outgoing stream.
    // The enclosing group also waits for both input/output End retirements.
    method Action configure(SynthPMUConfig cfg) if (!transaction_busy && !token_lookahead.notEmpty);
        pending.enq(cfg);
        transaction_busy <= True;
        configuring.send();
        capacity_cfg <= cfg.capacity;
        rg_shuffle_cfg <= isValid(cfg.shuffle_setup);
        pw_rank_reset.send();
        capacity_filling <= False;
    endmethod
    method Action configuration_applied();
        applied.deq;
        transaction_busy <= False;
    endmethod
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits) = w_data_offer.wset(bits);
        method Bool accept() = w_data_accepted;
    endinterface
    interface fifo_data_in = pmu.fifo_data_in;
    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits) = w_token_offer.wset(bits);
        method Bool accept() = w_token_accepted;
    endinterface
    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout() = w_data_out;
        method Action ack() = pw_data_ack.send();
    endinterface
    interface fifo_data_out = pmu.fifo_data_out;
    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout() = w_token_out;
        method Action ack() = pw_token_ack.send();
    endinterface
    interface PMUFifoContextIfc fifo_context;
        method Action enable_reservations() if(!fifo_enable_pending);fifo_enable_pending<=True;endmethod
        method Action reservation_demand(Bool needed);fifo_demand<=needed;endmethod
        method UInt#(32) available=safe_fifo_space;
        method Action reserve() if(safe_fifo_space!=0);
            fifo_reservation_enqueued.send;
        endmethod
        method Action configure_input(GlobalPortID owner);fifo_input_configs.enq(owner);endmethod
        method Bool can_configure_input(StreamID sid)=fifo_input_configs.notFull;
        method Action configure_output(GlobalPortID owner,Bool replay);fifo_output_configs.enq(tuple2(owner,replay));endmethod
        method Bool input_closed=pmu.fifo_context.input_closed && !fifo_input_configs.notEmpty;
        method Bool output_closed=pmu.fifo_context.output_closed && !fifo_output_configs.notEmpty;
        method Maybe#(StreamID) input_owner=pmu.fifo_context.input_owner;
        method UInt#(32) occupied_and_reserved=pmu.fifo_context.occupied_and_reserved+fifo_pending_count;
        method UInt#(32) output_released=pmu.fifo_context.output_released;
        method Action set_ooo_tail_drop(Bool en); pmu.fifo_context.set_ooo_tail_drop(en); endmethod
        method Action in_order_demand(Bool needed); pmu.fifo_context.in_order_demand(needed); endmethod
        method Action set_can_rewind(Bool ok); pmu.fifo_context.set_can_rewind(ok); endmethod
        method Action ooo_victim(Maybe#(StreamID) victim_sid); pmu.fifo_context.ooo_victim(victim_sid); endmethod
        method ActionValue#(Tuple2#(StreamID, UInt#(16))) drop_ooo_tail_page() = pmu.fifo_context.drop_ooo_tail_page();
        method UInt#(32) pages_allocated() = pmu.fifo_context.pages_allocated();
        method Bool ooo_drop_pending() = pmu.fifo_context.ooo_drop_pending();
    endinterface
    interface out_req_space = pmu.out_req_space;
    interface out_rsp_space = pmu.out_rsp_space;
    interface out_dealloc = pmu.out_dealloc;
    interface out_upd = pmu.out_upd;
    interface out_accum_ack = pmu.out_accum_ack;
    interface out_req_data = pmu.out_req_data;
    interface in_req_space = pmu.in_req_space;
    interface in_rsp_space = pmu.in_rsp_space;
    interface in_dealloc = pmu.in_dealloc;
    interface in_upd = pmu.in_upd;
    interface in_accum_ack = pmu.in_accum_ack;
    interface in_req_data = pmu.in_req_data;
    interface noc_out = pmu.noc_out;
    interface noc_in = pmu.noc_in;
    method Bool streams_empty() = !transaction_busy && !token_lookahead.notEmpty;
    method Action print_stats() = pmu.print_stats();
    method Bool has_remote_output() = pmu.has_remote_output();
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu.set_spill_origin(x, y, cross_dirs);
    method Bool offchip_read_credit_wanted() = pmu.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = pmu.offchip_write_credit_wanted();
    method Action offchip_read_credit_grant(Bool g) = pmu.offchip_read_credit_grant(g);
    method Action offchip_write_credit_grant(Bool g) = pmu.offchip_write_credit_grant(g);
`ifdef USE_CACHE_MEMORY
`ifdef CACHE_TEST_LOCAL_L2
    interface toL2 = ?;
`else
    interface toL2 = cache_pmu.toL2;
`endif
`endif
endmodule

endpackage
`endif
