package SynthBSV_PMU;

import Parameters::*;
import PMUTypes::*;
import Types::*;
import Configs::*;
import BSV_PMU::*;
import CommitIfc::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;

// One transaction contains ordinary, small-pool, and optional shuffle setup.
// Configuration remains internal to the PMU's schedule; exporting its separate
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
} SynthPMUConfig deriving (Bits, Eq, FShow);

typedef struct {
    UInt#(32) capacity_chunks_retired;
    Bool capacity_final_read;
    UInt#(2) capacity_parallel_tiles_read;
    Bool capacity_pool_active;
    Bool capacity_matrix_retired;
    Bool capacity_parallel;
} SynthPMUCapacity deriving (Bits, Eq, FShow);

interface SynthBSV_PMU_IFC;
    interface RecvCommit#(ChannelMessageBits) data_in;
    interface RecvCommit#(ChannelMessageBits) token_in;
    interface SendCommit#(Maybe#(ChannelMessageBits)) data_out;
    interface SendCommit#(Maybe#(ChannelMessageBits)) token_out;
    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits)) out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits)) out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits)) out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits)) in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits)) in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits)) in_req_data;
    interface Get#(PMUNocBits) noc_out;
    interface Put#(PMUNocBits) noc_in;
    method Action configure(SynthPMUConfig cfg);
    method Action configuration_applied();
    method SynthPMUCapacity capacity_status();
    method Bool streams_empty();
    method Action print_stats();
    method Bool has_remote_output();
    method Bool offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
endinterface

// SizedFIFOF's explicit notEmpty/notFull methods impose opposite ordering
// edges on enq/deq at an exported Commit boundary. Keep its storage unguarded
// and derive both flags from one registered occupancy snapshot instead. The
// pulse update permits concurrent enqueue/dequeue without changing occupancy.
module mkBoundaryFIFOF2(FIFOF#(t)) provisos(Bits#(t, tw));
    FIFOF#(t) storage <- mkUGSizedFIFOF(2);
    Reg#(UInt#(2)) occupancy <- mkReg(0);
    PulseWire enqueued <- mkPulseWire;
    PulseWire dequeued <- mkPulseWire;
    PulseWire cleared <- mkPulseWire;
    rule update_occupancy;
`ifndef SYNTHESIS
        if (occupancy > 2 || (enqueued && occupancy == 2)
            || (dequeued && occupancy == 0))
            $fatal(1, "PMU boundary FIFO occupancy invariant violated");
`endif
        if (cleared) occupancy <= 0;
        else if (enqueued && !dequeued) occupancy <= occupancy + 1;
        else if (dequeued && !enqueued) occupancy <= occupancy - 1;
    endrule
    method Action enq(t value) if (occupancy < 2);
        storage.enq(value);
        enqueued.send();
    endmethod
    method Action deq() if (occupancy != 0);
        storage.deq;
        dequeued.send();
    endmethod
    method t first() if (occupancy != 0);
        return storage.first;
    endmethod
    method Bool notEmpty() = occupancy != 0;
    method Bool notFull() = occupancy < 2;
    method Action clear();
        storage.clear;
        cleared.send();
    endmethod
endmodule

// Fixed-width runtime ports permit one generated PMU implementation to serve
// independent instances, each retaining all existing memory banks/features.
(* synthesize *)
module mkSynthBSV_PMU#(
        PMUCoord px,
        PMUCoord py,
        Bit#(NUM_DIRS) neighbor_bits,
        Bit#(4) stage_position)(SynthBSV_PMU_IFC);
    let pmu <- mkBSV_PMU(px, py, unpack(neighbor_bits), stage_position);
    FIFOF#(SynthPMUConfig) pending <- mkSizedFIFOF(1);
    FIFOF#(Bool) applied <- mkSizedFIFOF(1);
    Reg#(Bool) ordinary_applied <- mkReg(False);
    PulseWire configuring <- mkPulseWire;
    // Do not derive exported stream gating from FIFO occupancy: applying a
    // request changes that occupancy and would order accept() before the same
    // config rule that must precede the PMU's internal datapath rules.
    Reg#(Bool) transaction_busy <- mkReg(False);
    Bool blocked = transaction_busy || configuring;
    // Retirement pulses are sampled inside the synthesis boundary. Exporting
    // them combinationally creates a method -> configuration -> load-rule ->
    // method scheduling cycle. The RMU refunds each sampled event once on the
    // next cycle; rank_count has not yet consumed that refund when it credits
    // capacity_final_read during admission.
    Reg#(SynthPMUCapacity) capacity_snapshot <- mkReg(unpack(0));
    rule snapshot_capacity (!blocked);
        capacity_snapshot <= SynthPMUCapacity {
            capacity_chunks_retired: pmu.capacity_chunks_retired(),
            capacity_final_read: pmu.capacity_final_read(),
            capacity_parallel_tiles_read: pmu.capacity_parallel_tiles_read(),
            capacity_pool_active: pmu.capacity_pool_active(),
            capacity_matrix_retired: pmu.capacity_matrix_retired(),
            capacity_parallel: pmu.capacity_parallel()
        };
    endrule

    // Two entries permit concurrent producer/consumer activity at occupancy one.
    // Commit methods remain always-ready; accept pulses report actual admission.
    FIFOF#(ChannelMessageBits) data_ingress <- mkBoundaryFIFOF2;
    FIFOF#(ChannelMessageBits) token_ingress <- mkBoundaryFIFOF2;
    FIFOF#(ChannelMessageBits) data_egress <- mkBoundaryFIFOF2;
    FIFOF#(ChannelMessageBits) token_egress <- mkBoundaryFIFOF2;
    PulseWire data_admitted <- mkPulseWire;
    PulseWire token_admitted <- mkPulseWire;

    rule present_data (!blocked && data_ingress.notEmpty);
        pmu.data_in.datain(data_ingress.first);
    endrule
    rule retire_data (!blocked && pmu.data_in.accept());
        data_ingress.deq;
    endrule
    rule present_token (!blocked && token_ingress.notEmpty);
        pmu.token_in.datain(token_ingress.first);
    endrule
    rule retire_token (!blocked && pmu.token_in.accept());
        token_ingress.deq;
    endrule
    rule capture_data (!blocked && data_egress.notFull
                       && isValid(pmu.data_out.dataout()));
        data_egress.enq(fromMaybe(?, pmu.data_out.dataout()));
        pmu.data_out.ack();
    endrule
    rule capture_token (!blocked && token_egress.notFull
                       && isValid(pmu.token_out.dataout()));
        token_egress.enq(fromMaybe(?, pmu.token_out.dataout()));
        pmu.token_out.ack();
    endrule


    rule apply_ordinary (transaction_busy && !ordinary_applied);
        let c = pending.first;
        pmu.configure_small_chunk(c.small_enabled, c.small_slots, c.small_repeats, c.small_length);
        pmu.reconfigure(c.new_rank, c.new_evict_priority, c.new_accum_rank,
            c.internal_repeat, c.repeat_rank_in, c.repeat_promotes_in, c.parallel_cfg,
            c.accum_reduces_t_st_level, c.token_promotes_t_st_level, c.passthrough_in);
        if (isValid(c.shuffle_setup)) ordinary_applied <= True;
        else begin
            pending.deq;
            applied.enq(True);
        end
    endrule
    rule apply_shuffle (transaction_busy && ordinary_applied);
        let c = pending.first;
        match {.rank, .buckets, .offset} = fromMaybe(?, c.shuffle_setup);
        pmu.configure_shuffle(rank, buckets, offset);
        pending.deq;
        applied.enq(True);
        ordinary_applied <= False;
    endrule

    method Action configure(SynthPMUConfig cfg) if (!transaction_busy
        && !data_ingress.notEmpty && !token_ingress.notEmpty
        && !data_egress.notEmpty && !token_egress.notEmpty);
        pending.enq(cfg);
        transaction_busy <= True;
        configuring.send();
        capacity_snapshot <= unpack(0);
    endmethod
    method Action configuration_applied();
        applied.deq;
        transaction_busy <= False;
    endmethod
    interface RecvCommit data_in;
        method Action datain(ChannelMessageBits bits);
            if (!blocked && data_ingress.notFull) begin
                data_ingress.enq(bits);
                data_admitted.send();
            end
        endmethod
        method Bool accept() = data_admitted;
    endinterface
    interface RecvCommit token_in;
        method Action datain(ChannelMessageBits bits);
            if (!blocked && token_ingress.notFull) begin
                token_ingress.enq(bits);
                token_admitted.send();
            end
        endmethod
        method Bool accept() = token_admitted;
    endinterface
    interface SendCommit data_out;
        method Maybe#(ChannelMessageBits) dataout();
            return !blocked && data_egress.notEmpty ? tagged Valid data_egress.first : tagged Invalid;
        endmethod
        method Action ack();
            if (!blocked && data_egress.notEmpty) data_egress.deq;
        endmethod
    endinterface
    interface SendCommit token_out;
        method Maybe#(ChannelMessageBits) dataout();
            return !blocked && token_egress.notEmpty ? tagged Valid token_egress.first : tagged Invalid;
        endmethod
        method Action ack();
            if (!blocked && token_egress.notEmpty) token_egress.deq;
        endmethod
    endinterface
    interface out_req_space = pmu.out_req_space;
    interface out_rsp_space = pmu.out_rsp_space;
    interface out_dealloc = pmu.out_dealloc;
    interface out_upd = pmu.out_upd;
    interface out_req_data = pmu.out_req_data;
    interface in_req_space = pmu.in_req_space;
    interface in_rsp_space = pmu.in_rsp_space;
    interface in_dealloc = pmu.in_dealloc;
    interface in_upd = pmu.in_upd;
    interface in_req_data = pmu.in_req_data;
    interface noc_out = pmu.noc_out;
    interface noc_in = pmu.noc_in;
    method Bool streams_empty() = !transaction_busy && !data_ingress.notEmpty
        && !token_ingress.notEmpty && !data_egress.notEmpty && !token_egress.notEmpty;
    method SynthPMUCapacity capacity_status() = capacity_snapshot;
    method Action print_stats() = pmu.print_stats();
    method Bool has_remote_output() = pmu.has_remote_output();
    method Bool offchip_read_credit_wanted() = pmu.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = pmu.offchip_write_credit_wanted();
    method Action offchip_read_credit_grant(Bool g) = pmu.offchip_read_credit_grant(g);
    method Action offchip_write_credit_grant(Bool g) = pmu.offchip_write_credit_grant(g);
endmodule

endpackage
