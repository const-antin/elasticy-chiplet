package Reconfigurable_PMU_3META_COMPUTE;

import Types::*; import Parameters::*;
import ConfigReg::*; import ALU::*;
`ifdef PIPELINE_ALUS
import PipelinedReduction::*;
`endif
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;
`endif
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import PMUTypes::*;
import PMUSpillPort::*;
import GetPut::*;
import Scheduler::*;
import SchedulerImport::*;
import FIFONto1::*;
// State typedef moved to Reconfigurable_Any.bsv

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE 1
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) (`DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE != 0 ? $display args : noAction)


function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

function FIFOF#(ChannelMessageBits) as_bits_fifof(FIFOF#(ChannelMessage) f);
    return interface FIFOF#(ChannelMessageBits);
        method Action enq(ChannelMessageBits x) = f.enq(unpack(x));
        method Action deq() = f.deq();
        method ChannelMessageBits first() = pack(f.first());
        method Bool notEmpty() = f.notEmpty();
        method Bool notFull() = f.notFull();
        method Action clear() = f.clear();
    endinterface;
endfunction

// GetPortResponse and PublicOutputHandshake are defined in HandshakeTypes.

`ifdef RTL_FREEZE
typedef 5 NUM_STAGES;
`else
typedef 15 NUM_STAGES;
`endif
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurablePMU_3META_COMPUTE;
    interface PMUSpillEndpoint spill_port;
    method Action set_location(Location new_location);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;

    method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) bfs_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) bfs_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  bfs_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      bfs_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUAccumCompletionBits))      bfs_out_accum_ack;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  bfs_out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) bfs_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) bfs_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  bfs_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      bfs_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUAccumCompletionBits))      bfs_in_accum_ack;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  bfs_in_req_data;
`ifdef USE_CACHE_MEMORY
    // Forwarded straight from this tile's memory unit; ModernHeteroSystem
    // gathers one per PMU tile into the chip-wide mkL2Subsystem.
    interface Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE)) toL2;
`endif
    interface Get#(PMUNocBits) bfs_noc_out;
    interface Put#(PMUNocBits) bfs_noc_in;

    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface Vector#(NUM_PORTS, Put#(RequestChannel)) scheduler_requests;
    method Action transport_idle(Bool idle);
    method Action print_pmu_stats();
    (* always_ready *)
    method Bool offchip_read_credit_wanted();
    (* always_ready *)
    method Bool offchip_write_credit_wanted();
    (* always_ready, always_enabled *)
    method Action offchip_read_credit_grant(Bool g);
    (* always_ready, always_enabled *)
    method Action offchip_write_credit_grant(Bool g);
    (* always_ready *)
    method Bool reconfig_applied();

endinterface

`ifdef USE_CACHE_MEMORY
// Cache builds expose the PMU's spill endpoint only through spill_port. The
// top-level copies below duplicate every method across this synthesized
// boundary, which the cache PMU's single ports cannot serve (G0002); nothing
// connects them, and caches never borrow, so they are inert.
function Get#(t) inertGet();
    return (interface Get;
        method ActionValue#(t) get() if (False);
            return ?;
        endmethod
    endinterface);
endfunction
function Put#(t) inertPut();
    return (interface Put;
        method Action put(t value) = noAction;
    endinterface);
endfunction
`endif

// Depth-8 pipelined FIFOF with the exact same (first, notEmpty, deq) < (notFull, enq)
// schedule as mkPipelineFIFOF, avoiding mkSizedFIFOF's enq/deq scheduling conflict.
module mkDepth8PipelineFIFOF(FIFOF#(t)) provisos (Bits#(t, sz));
    Vector#(8, Reg#(t)) data <- replicateM(mkRegU);
    Reg#(UInt#(3)) head[2] <- mkCReg(2, 0);
    Reg#(UInt#(3)) tail[2] <- mkCReg(2, 0);
    Reg#(UInt#(4)) count[2] <- mkCReg(2, 0);

    method Bool notEmpty = (count[0] != 0);
    method t first if (count[0] != 0) = data[head[0]];
    method Action deq if (count[0] != 0);
        head[0] <= head[0] + 1;
        count[0] <= count[0] - 1;
    endmethod
    method Bool notFull = (count[1] < 8);
    method Action enq(t x) if (count[1] < 8);
        data[tail[1]] <= x;
        tail[1] <= tail[1] + 1;
        count[1] <= count[1] + 1;
    endmethod
    method Action clear;
        head[1] <= 0;
        tail[1] <= 0;
        count[1] <= 0;
    endmethod
endmodule

(* synthesize *)
module mkReconfigurablePMU_3META_COMPUTE#(
        Location location,
        Location neighbor_location,
        Bit#(4) neighbor_flags_bits
    ) (ReconfigurablePMU_3META_COMPUTE);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    let scheduler <- mkPMUScheduler(location);

    Vector#(NUM_DIRS, Bool) neighbor_flags = unpack(neighbor_flags_bits);

    /****** Internal Pipeline ******/
    // Depth-8 FIFOs ahead of mu3/mu5/mu6/mu7 allow reconvergent lane-swap patterns
    // (e.g. RoPE StepParallelize -> Neg -> StepDeparallelize) to buffer a full
    // half-head chunk without deadlocking on 1-entry pipeline FIFOs.
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos = newVector;
    for (Integer s = 0; s < valueOf(TAdd#(NUM_STAGES, 1)); s = s + 1) begin
        if (s == 4 || s == 8 || s == 10 || s == 13)
            internal_fifos[s] <- replicateM(mkDepth8PipelineFIFOF);
        else
            internal_fifos[s] <- replicateM(mkPipelineFIFOF);
    end

    /****** IO Interfaces ******/
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // Requests merged in from the fabric ingress plus this group's own
    // scheduler-flushed requests, feeding each port's handshake.
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);
    // Keep the four ingress rules independent. Only scheduler control
    // traffic is arbitrated onto the scheduler's single request input.
    FIFO_Nto1_IFC#(NUM_PORTS, RequestChannel) scheduler_request_arbiter <- mkFairFIFO_Nto1;

    // Hybrid control enters the existing per-port arbiter independently of data.
    function Put#(RequestChannel) scheduler_request_port(Integer p);
        return interface Put;
            method Action put(RequestChannel request);
                scheduler_request_arbiter.inputs_fifo[p].enq(request);
            endmethod
        endinterface;
    endfunction

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_handshakes
    let output_fifo = internal_fifos[valueOf(NUM_STAGES)];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Default True keeps legacy callers unchanged. Hybrid wrappers include
    // bridge staging, remote arrival-close, and allocation cleanup here.
    Wire#(Bool) transport_idle_wire <- mkDWire(True);
    rule drive_output_transport_idle;
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1)
            output_handshakes[p].transport_idle(transport_idle_wire);
    endrule

    /****** Configuration State ******/
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;
    Reg#(Bool) spill_completion <- mkReg(True);

    // Convenience: convert `Location` coords to BDPI-friendly ints
    Int#(32) x = unpack(zeroExtend(pack(neighbor_location.x)));
    Int#(32) y = unpack(zeroExtend(pack(neighbor_location.y)));

    /****** Internal Units ******/
    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    let pmu1 <- mkMemoryUnit(internal_fifos[0], internal_fifos[1], id, x, y, 0, neighbor_flags);
    rule drive_pmu1_credit_grants;
        pmu1.offchip_read_credit_grant(oc_rd_grant_w);
        pmu1.offchip_write_credit_grant(oc_wr_grant_w);
    endrule
`ifdef RTL_FREEZE
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1],internal_fifos[2],id,1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2],internal_fifos[3],id,2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3],internal_fifos[4],id,3);
    SharedALU shared_alu <- mkSharedALU;
`ifdef PIPELINE_ALUS
    let reduction <- mkBF16SumSingle;
`endif
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[4],internal_fifos[5],id,4, shared_alu
`ifdef PIPELINE_ALUS
        , reduction
`endif
    );
`else
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1],internal_fifos[2],id,1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2],internal_fifos[3],id,2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[4],internal_fifos[5],id,4);
    let mu4 <- mkReconfigurableMetaUnit(internal_fifos[6],internal_fifos[7],id,6);
    let mu5 <- mkReconfigurableMetaUnit(internal_fifos[8],internal_fifos[9],id,8);
    let mu6 <- mkReconfigurableMetaUnit(internal_fifos[10],internal_fifos[11],id,10);
    let mu7 <- mkReconfigurableMetaUnit(internal_fifos[13],internal_fifos[14],id,13);
    let mu8 <- mkReconfigurableMetaUnit(internal_fifos[14],internal_fifos[15],id,14);
`ifdef PIPELINE_ALUS
    let red1 <- mkBF16SumSingle;
    let red2 <- mkBF16SumSingle;
    let red3 <- mkBF16SumSingle;
    let red4 <- mkBF16SumSingle;
    let red5 <- mkBF16SumSingle;
    let red6 <- mkBF16SumSingle;
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[3],internal_fifos[4],id,3, red1);
    let cu2 <- mkReconfigurableComputeUnit(internal_fifos[5],internal_fifos[6],id,5, red2);
    let cu3 <- mkReconfigurableComputeUnit(internal_fifos[7],internal_fifos[8],id,7, red3);
    let cu4 <- mkReconfigurableComputeUnit(internal_fifos[9],internal_fifos[10],id,9, red4);
    let cu5 <- mkReconfigurableComputeUnit(internal_fifos[11],internal_fifos[12],id,11, red5);
    let cu6 <- mkReconfigurableComputeUnit(internal_fifos[12],internal_fifos[13],id,12, red6);
`else
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[3],internal_fifos[4],id,3);
    let cu2 <- mkReconfigurableComputeUnit(internal_fifos[5],internal_fifos[6],id,5);
    let cu3 <- mkReconfigurableComputeUnit(internal_fifos[7],internal_fifos[8],id,7);
    let cu4 <- mkReconfigurableComputeUnit(internal_fifos[9],internal_fifos[10],id,9);
    let cu5 <- mkReconfigurableComputeUnit(internal_fifos[11],internal_fifos[12],id,11);
    let cu6 <- mkReconfigurableComputeUnit(internal_fifos[12],internal_fifos[13],id,12);
`endif
`endif
    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) = interface PublicOutputHandshake;
        method Action put_response(ResponseChannel response) = x.put_response(response);
        method ActionValue#(RequestChannel) get_next_request_to_scheduler() = x.get_next_request_to_scheduler();
        method Bool has_next_request_to_scheduler() = x.has_next_request_to_scheduler();
    endinterface;

    function GetPortResponse mkGetPortResponse(Integer i);
        return interface GetPortResponse;
            method ActionValue#(ResponseChannel) get_port_response();
                let f <- input_handshakes[i].get_response();
                return f;
            endmethod

            method Bool has_port_response() = input_handshakes[i].has_response();
        endinterface;
    endfunction

`ifndef SYNTHESIS
    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
        if (dbg_done_ctr[7:0] == 0)
            $display("DONE_DBG PMC loc=(%0d,%0d) pmu=%0d mu1=%0d mu2=%0d mu3=%0d cu1=%0d",
                active_location.x, active_location.y,
                pmu1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued(),
                cu1.all_outputs_end_token_dequeued());
    endrule
`endif

    // An operator acknowledges End when it enqueues into the next stage.
    // Keep the current SID and targets until those messages leave the entire
    // pipeline, including the output FIFO. Otherwise reconfiguration can drop
    // old-SID data or send its End to the next configuration's destination.
    function Bool pipeline_drained();
        Bool empty = True;
        for (Integer stage = 0; stage < valueOf(TAdd#(NUM_STAGES, 1)); stage = stage + 1)
            for (Integer port = 0; port < valueOf(NUM_PORTS); port = port + 1)
                empty = empty && !internal_fifos[stage][port].notEmpty;
        return empty;
    endfunction

    rule detect_done if (transport_idle_wire && configured && !done_sent
        && pipeline_drained()
        && pmu1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued()
`ifndef RTL_FREEZE
        && mu4.all_outputs_end_token_dequeued()
        && mu5.all_outputs_end_token_dequeued()
        && mu6.all_outputs_end_token_dequeued()
        && mu7.all_outputs_end_token_dequeued()
        && mu8.all_outputs_end_token_dequeued()
        && cu2.all_outputs_end_token_dequeued()
        && cu3.all_outputs_end_token_dequeued()
        && cu4.all_outputs_end_token_dequeued()
        && cu5.all_outputs_end_token_dequeued()
        && cu6.all_outputs_end_token_dequeued()
`endif
        && cu1.all_outputs_end_token_dequeued());
        scheduler.put_done();
        done_sent <= True;
    endrule

    function Bool is_scheduler_request(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Request ._: return True;
            tagged Tag_Terminate ._: return True;
            default: return False;
        endcase
    endfunction

    // Delivering a scheduler-flushed request to its port is split into two
    // rules (detect, then consume) rather than one: bsc's synthesis boundary
    // for the embedded scheduler marks delivery_port() (a peek) and
    // get_delivery() (the matching pop) as conflicting when both are called
    // from a single rule -- even though the call to get_delivery() is
    // guarded exactly on delivery_port() having matched, bsc's method-level
    // conflict check for a submodule instance does not treat that as proof
    // of safety. Caching the peeked port in a register and consuming it from
    // a separate rule one (or more) cycles later avoids ever calling both
    // methods in the same atomic action; delivery_port()'s value is stable
    // across cycles because the scheduler doesn't move its delivery_fifo
    // head until get_delivery() actually pops it.
    Reg#(Maybe#(PortID)) pending_delivery <- mkReg(tagged Invalid);

    rule detect_delivery if (!isValid(pending_delivery));
`ifndef SYNTHESIS
        // consume_delivery/consume_delivery_1/2/3 below hardcode ports
        // 0/1/2/3 literally (required so descending_urgency can name each
        // sibling rule statically) -- if NUM_PORTS ever grew past 4, ports
        // 4+ would silently never receive scheduler deliveries. This has no
        // real compile-time BSV static-assertion equivalent in use anywhere
        // in this repo (grepped for staticAssert/similar -- none), so this
        // is the earliest runtime check available: it fires on the very
        // first detect_delivery invocation in simulation, well before any
        // traffic could be lost to it.
        if (valueOf(NUM_PORTS) != 4)
            $display("FATAL: consume_delivery_0..3 hardcode NUM_PORTS==4, but NUM_PORTS=%0d", valueOf(NUM_PORTS));
`endif
        if (scheduler.delivery_port() matches tagged Valid .p)
            pending_delivery <= tagged Valid p;
    endrule

    // Per port:
    //  1. a Tag_Request/Tag_Terminate arriving from the fabric on this same
    //     port -- feed it to the embedded scheduler instead of the
    //     handshake (it decides when to (re)configure and, later, feeds
    //     detect_delivery/consume_delivery below once this resource is
    //     configured for the right SID).
    //  2. plain data -- pass through to this port's handshake untouched.
    // Requests first enter a port-private arbiter FIFO. Calling the shared
    // scheduler.put_request method directly from these generated rules would
    // make BSC serialize the complete rules, starving higher-numbered data
    // ports whenever a lower-numbered port stays active.
    // Tag_Request/Tag_Terminate ride the ordinary per-port fabric ingress
    // (same as data) rather than a privileged VC (see vc_data_is_privileged
    // in VCInterconnect.bsv) -- HandshakeFabricBridge addresses them
    // directly to this group's own location, see Task 6. This is about
    // *routing*, not backpressure isolation: a request is only ever
    // reachable after every data flit ahead of it on the same port has been
    // forwarded. Under a well-formed handshake a request always precedes
    // its own data, but there is no structural defense against a
    // stuck/unmatched data flit blocking a request behind it. See
    // docs/superpowers/plans/2026-08-11-decentralized-group-scheduler-phase1.md's
    // "Known limitations, accepted for now" section (limitation 3) for the
    // planned follow-up.
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        // Explicitly guarded on notEmpty (rather than an unconditional rule
        // whose body no-ops when empty): an unconditional rule's CAN_FIRE is
        // always True, and since it shares handshake_input_fifos[i] with
        // consume_delivery, bsc's static conflict resolution picks it as the
        // "blocking" rule every cycle -- starving consume_delivery forever
        // even when this rule has nothing to do. Gating on notEmpty lets bsc
        // see this rule genuinely cannot fire when idle, freeing the cycle
        // for consume_delivery.
        rule merge_port_input if (frominterconnect_fifof[i].fifof.notEmpty);
            if (is_scheduler_request(frominterconnect_fifof[i].fifof.first)) begin
                let raw = frominterconnect_fifof[i].fifof.first;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler_request_arbiter.inputs_fifo[i].enq(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler_request_arbiter.inputs_fifo[i].enq(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
                frominterconnect_fifof[i].fifof.deq;
            end else if (handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

    rule forward_scheduler_request if (scheduler_request_arbiter.out.notEmpty);
        scheduler.put_request(scheduler_request_arbiter.out.first);
        scheduler_request_arbiter.out.deq;
    endrule

    // Consuming a scheduler-flushed delivery is done via one rule *per
    // port*, each gated on a statically-known port index (mirroring
    // merge_port_input's own per-port structure) -- NOT a single rule that
    // dynamically selects among handshake_input_fifos[0..3] at runtime based
    // on the delivered port. See Reconfigurable_IO_3META.bsv for the full
    // history of why a single dynamically-indexed rule silently starves the
    // whole mechanism (bsc derives a firing condition requiring *every*
    // port's handshake_input_fifos to be simultaneously not-full, not just
    // the delivery's own target, when the dispatch index is chosen at
    // runtime rather than being statically known per generated rule
    // instance).
    //
    // Each rule's dispatch loop only ever touches its own port's
    // handshake_input_fifos[i], so it only genuinely conflicts with that
    // same port's merge_port_input instance -- not the other three ports'.
    // Force the intended priority explicitly: a scheduler hand-off (a rare,
    // one-shot event per dispatched slot) must always beat plain data
    // passthrough on the same port. This is safe -- delaying that port's
    // data by a cycle when both want to fire the same cycle is harmless
    // (FIFOF backpressure, no data loss).
    // (Defined after the merge_port_input loop: like preempts, bsc requires
    // rules named in a descending_urgency pragma -- other than the one it
    // annotates -- to already be textually defined.)
    function Action consume_delivery_action(Integer i) = action
        let d <- scheduler.get_delivery();
`ifndef SYNTHESIS
        if (tpl_1(d) != fromInteger(i))
            $display("FATAL: consume_delivery_action port mismatch: expected %0d, got delivery for port %0d", i, tpl_1(d));
`endif
        RequestType rq = tpl_2(d);
        ChannelMessage cm = ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq.location, ctr: rq.ctr,
                requester_port: rq.requester_port, target_location: rq.target_location },
            id: rq.request_id };
        handshake_input_fifos[i].enq(pack(cm));
        pending_delivery <= tagged Invalid;
    endaction;

    (* descending_urgency = "consume_delivery, merge_port_input" *)
    rule consume_delivery if (pending_delivery matches tagged Valid .p &&& p == 0
            &&& handshake_input_fifos[0].notFull);
        consume_delivery_action(0);
    endrule

    (* descending_urgency = "consume_delivery_1, merge_port_input_1" *)
    rule consume_delivery_1 if (pending_delivery matches tagged Valid .p &&& p == 1
            &&& handshake_input_fifos[1].notFull);
        consume_delivery_action(1);
    endrule

    (* descending_urgency = "consume_delivery_2, merge_port_input_2" *)
    rule consume_delivery_2 if (pending_delivery matches tagged Valid .p &&& p == 2
            &&& handshake_input_fifos[2].notFull);
        consume_delivery_action(2);
    endrule

    (* descending_urgency = "consume_delivery_3, merge_port_input_3" *)
    rule consume_delivery_3 if (pending_delivery matches tagged Valid .p &&& p == 3
            &&& handshake_input_fifos[3].notFull);
        consume_delivery_action(3);
    endrule

    rule forward if (!reconfiguring);
        if (configured) begin
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    internal_fifos[0][i].enq(raw_msg);
                    input_fifos[i].deq;
                end
            end
        end
    endrule

    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!reconfiguring && isValid(id));
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Data .data &&& out_cm.id.sid == id.Valid.sid) begin
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(data), tpl_2(data), tpl_3(data)), id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end else if (out_cm.body matches tagged Tag_EndToken &&& out_cm.id.sid == id.Valid.sid) begin
                    // The trailing end token has to be re-addressed to the target too,
                    // otherwise it can never leave the tile.
                    let element = pack(ChannelMessage { body: tagged Tag_EndToken, id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end
            end
        end
    endrule

    // Drop messages once the output unit has acknowledged them (its recv.accept
    // goes high in the same cycle that send.ack is called downstream).
    // Also drain output FIFOs for ports whose target is Invalid (no downstream consumer).
    // Also drain stale messages that attach_out cannot process (wrong SID, wrong
    // message type, wrong pipeline stage) to prevent permanent pipeline blockage.
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Data .data:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    // attach_out CAN send this one now, so it must not be drained as
                    // stale -- only a foreign-SID end token is.
                    tagged Tag_EndToken:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    default: output_fifo[i].deq;
                endcase
            end
        end
    endrule

    // This group's embedded scheduler applies configuration directly as a
    // wide vector -- no network fragmentation/reassembly, since the
    // scheduler and this pipeline share the same module instance.
    // The scheduler's transactional Get remains pending until every method
    // called by this rule is ready.  This includes pmu1's boot-time table
    // initialization and all input/output handshake reconfiguration guards.
    // (Defined after attach_out/accept_deq: bsc requires rules named in a
    // preempts pragma -- other than the one it annotates -- to already be
    // textually defined at that point.)
`ifndef SYNTHESIS
    (* descending_urgency = "apply_scheduler_config, dbg_done_status" *)
`endif
    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (transport_idle_wire);
        let cfg <- scheduler.next_config.get();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        pmu1.set_new_config(cfg.pmu1);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        mu2.set_new_config(cfg.mu2, new_id.sid);
        mu3.set_new_config(cfg.mu3, new_id.sid);
`ifdef RTL_FREEZE
        cu1.set_new_config(cfg.cu1);
`else
        if (cfg.scan matches tagged Valid .sc) begin
            cu1.set_new_config(cfg.cu1);
            mu4.set_new_config(sc.mu4,new_id.sid);
            mu5.set_new_config(sc.mu5,new_id.sid);
            mu6.set_new_config(sc.mu6,new_id.sid);
            mu7.set_new_config(sc.mu7,new_id.sid);
            mu8.set_new_config(sc.mu8,new_id.sid);
            cu2.set_new_config(sc.cu2);
            cu3.set_new_config(sc.cu3);
            cu4.set_new_config(sc.cu4);
            cu5.set_new_config(sc.cu5);
            cu6.set_new_config(sc.cu6);
        end else begin
            cu1.set_new_config(tagged Invalid);
            cu2.set_new_config(cfg.cu1);
            mu4.set_new_config(tagged Invalid,new_id.sid);
            mu5.set_new_config(tagged Invalid,new_id.sid);
            mu6.set_new_config(tagged Invalid,new_id.sid);
            mu7.set_new_config(tagged Invalid,new_id.sid);
            mu8.set_new_config(tagged Invalid,new_id.sid);
            cu3.set_new_config(tagged Invalid);
            cu4.set_new_config(tagged Invalid);
            cu5.set_new_config(tagged Invalid);
            cu6.set_new_config(tagged Invalid);
        end
`endif
        // A passthrough bufferize is a fixed "ingress" absorber for a
        // credit-less cross-chip stream: its producer (the source-side egress)
        // forwards data to this static location with no request/response, so the
        // input ports must accept unsolicited data (always-active, no handshake).
        Bool ingress_always_active = False;
        if (cfg.pmu1 matches tagged Valid (tagged Tag_Bufferize .bcfg) &&& bcfg.passthrough)
            ingress_always_active = True;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
            input_handshakes[i].set_always_active(ingress_always_active);
        end
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        reconfig_applied_pulse.send();
    endrule

    (* preempts = "apply_scheduler_config, sample_spill_completion" *)
    rule sample_spill_completion;
        spill_completion <= pmu1.all_outputs_end_token_dequeued();
    endrule

    method Action set_location(Location new_location)
        if (!location_locked && !isValid(relocated_location));
        location_locked <= True;
        relocated_location <= tagged Valid new_location;
        scheduler.set_location(new_location);
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
            input_handshakes[p].set_location(new_location);
            output_handshakes[p].set_location(new_location);
        end
    endmethod

    method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready);
        location_locked <= True;
        scheduler.write_config(cfg, ready);
    endmethod
    method Action start();
        location_locked <= True;
        scheduler.start();
    endmethod
    method Bool is_finished() = transport_idle_wire && scheduler.is_finished();

    method Action transport_idle(Bool idle);
        transport_idle_wire <= idle;
    endmethod

    interface scheduler_requests = genWith(scheduler_request_port);

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    interface PMUSpillEndpoint spill_port;
`ifdef RTL_FREEZE
            interface memory_masters = pmu1.memory_masters;
            method Bool memory_pending = pmu1.memory_pending;
            method Bool memory_error = pmu1.memory_error;
`endif
            interface bfs_out_req_space = pmu1.pmu_out_req_space;
            interface bfs_out_rsp_space = pmu1.pmu_out_rsp_space;
            interface bfs_out_dealloc = pmu1.pmu_out_dealloc;
            interface bfs_out_upd = pmu1.pmu_out_upd;
            interface bfs_out_accum_ack = pmu1.pmu_out_accum_ack;
            interface bfs_out_req_data = pmu1.pmu_out_req_data;
            interface bfs_in_req_space = pmu1.pmu_in_req_space;
            interface bfs_in_rsp_space = pmu1.pmu_in_rsp_space;
            interface bfs_in_dealloc = pmu1.pmu_in_dealloc;
            interface bfs_in_upd = pmu1.pmu_in_upd;
            interface bfs_in_accum_ack = pmu1.pmu_in_accum_ack;
            interface bfs_in_req_data = pmu1.pmu_in_req_data;
            interface bfs_noc_out = pmu1.pmu_noc_out;
            interface bfs_noc_in = pmu1.pmu_noc_in;
            method Action print_pmu_stats() = pmu1.print_stats();
            method Bool offchip_read_credit_wanted() = pmu1.offchip_read_credit_wanted();
            method Bool offchip_write_credit_wanted() = pmu1.offchip_write_credit_wanted();
            method Action offchip_read_credit_grant(Bool g); oc_rd_grant_w <= g; endmethod
            method Action offchip_write_credit_grant(Bool g); oc_wr_grant_w <= g; endmethod
            method Bool has_remote_output() = pmu1.has_remote_output();
            method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu1.set_spill_origin(x, y, cross_dirs);
`ifdef USE_CACHE_MEMORY
            interface toL2 = pmu1.toL2;
`endif
            method Bool all_outputs_end_token_dequeued() = spill_completion;
    endinterface

`ifdef USE_CACHE_MEMORY
    // Inert duplicates of spill_port (see inertGet above).
    interface bfs_out_req_space = replicate(inertGet);
    interface bfs_out_rsp_space = replicate(inertGet);
    interface bfs_out_dealloc   = replicate(inertGet);
    interface bfs_out_upd       = replicate(inertGet);
    interface bfs_out_accum_ack       = replicate(inertGet);
    interface bfs_out_req_data  = replicate(inertGet);
    interface bfs_in_req_space = replicate(inertPut);
    interface bfs_in_rsp_space = replicate(inertPut);
    interface bfs_in_dealloc   = replicate(inertPut);
    interface bfs_in_upd       = replicate(inertPut);
    interface bfs_in_accum_ack       = replicate(inertPut);
    interface bfs_in_req_data  = replicate(inertPut);
    interface Client toL2;
        interface request = inertGet;
        interface response = inertPut;
    endinterface
    interface bfs_noc_out = inertGet;
    interface bfs_noc_in  = inertPut;
    method Action print_pmu_stats() = noAction;
`else
    interface bfs_out_req_space = pmu1.pmu_out_req_space;
    interface bfs_out_rsp_space = pmu1.pmu_out_rsp_space;
    interface bfs_out_dealloc   = pmu1.pmu_out_dealloc;
    interface bfs_out_upd       = pmu1.pmu_out_upd;
    interface bfs_out_accum_ack       = pmu1.pmu_out_accum_ack;
    interface bfs_out_req_data  = pmu1.pmu_out_req_data;
    interface bfs_in_req_space = pmu1.pmu_in_req_space;
    interface bfs_in_rsp_space = pmu1.pmu_in_rsp_space;
    interface bfs_in_dealloc   = pmu1.pmu_in_dealloc;
    interface bfs_in_upd       = pmu1.pmu_in_upd;
    interface bfs_in_accum_ack       = pmu1.pmu_in_accum_ack;
    interface bfs_in_req_data  = pmu1.pmu_in_req_data;
    interface bfs_noc_out = pmu1.pmu_noc_out;
    interface bfs_noc_in  = pmu1.pmu_noc_in;

    method Action print_pmu_stats();
        pmu1.print_stats();
    endmethod
`endif

    method Bool offchip_read_credit_wanted() = pmu1.offchip_read_credit_wanted();
    method Bool offchip_write_credit_wanted() = pmu1.offchip_write_credit_wanted();

    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod

endmodule
endpackage
