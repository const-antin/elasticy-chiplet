package Reconfigurable_PMU_3META_COMPUTE;

import Types::*; import Parameters::*;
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
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import CommitToFIFO_DataPTarget::*;
import PMUTypes::*;
import GetPut::*;
import Scheduler::*;
import SchedulerImport::*;
// State typedef moved to Reconfigurable_Any.bsv

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) if (False) $display args
`endif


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

typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurablePMU_3META_COMPUTE;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface RecvCommit#(ChannelMessageBits) neighbor_in;
    interface SendCommit#(DataWithPTarget) neighbor_out;

    method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    interface Vector#(NUM_DIRS, Get#(PMUReqSpaceBits)) bfs_out_req_space;
    interface Vector#(NUM_DIRS, Get#(PMURspSpaceBits)) bfs_out_rsp_space;
    interface Vector#(NUM_DIRS, Get#(PMUDeallocBits))  bfs_out_dealloc;
    interface Vector#(NUM_DIRS, Get#(PMUUpdBits))      bfs_out_upd;
    interface Vector#(NUM_DIRS, Get#(PMUReqDataBits))  bfs_out_req_data;
    interface Vector#(NUM_DIRS, Put#(PMUReqSpaceBits)) bfs_in_req_space;
    interface Vector#(NUM_DIRS, Put#(PMURspSpaceBits)) bfs_in_rsp_space;
    interface Vector#(NUM_DIRS, Put#(PMUDeallocBits))  bfs_in_dealloc;
    interface Vector#(NUM_DIRS, Put#(PMUUpdBits))      bfs_in_upd;
    interface Vector#(NUM_DIRS, Put#(PMUReqDataBits))  bfs_in_req_data;
    interface Get#(PMUNocBits) bfs_noc_out;
    interface Put#(PMUNocBits) bfs_noc_in;

    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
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

(* synthesize *)
module mkReconfigurablePMU_3META_COMPUTE#(
        Location location,
        Location neighbor_location,
        Bit#(4) neighbor_flags_bits
    ) (ReconfigurablePMU_3META_COMPUTE);

    let scheduler <- mkPMUScheduler(location);

    Vector#(NUM_DIRS, Bool) neighbor_flags = unpack(neighbor_flags_bits);

    /****** Internal Pipeline ******/
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    /****** IO Interfaces ******/
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // Requests merged in from the fabric ingress plus this group's own
    // scheduler-flushed requests, feeding each port's handshake.
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(handshake_input_fifos[i], input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_handshakes
    let output_fifo = internal_fifos[5];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    /****** Configuration State ******/
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    // scheduler.config_ready()/get_next_config() are a one-shot pulse pair
    // (see Scheduler.bsv: config_ready_pulse is a PulseWire set the one
    // cycle schedule_execute dispatches, and get_next_config()'s backing
    // store is a plain Wire, valid only that same cycle). Unlike the other
    // three group files, pmu1 (mkMemoryUnit) has its own multi-hundred-cycle
    // boot-time table-init state machine (init_v2p/init_ec in BSV_PMU.bsv --
    // TOTAL_VP_SPACE + SETS cycles) gating its reconfigure() method's own
    // implicit ready condition (rg_v2p_inited && rg_ec_inited && ...). If the
    // scheduler's one-shot pulse lands before that init completes --
    // entirely possible, since nothing sequences the very first inbound
    // request after reset against pmu1's own warm-up -- a rule gated
    // directly on scheduler.config_ready() would have its implicit guard
    // (from calling pmu1.set_new_config()) false that exact cycle, silently
    // missing the pulse and permanently losing the dispatched config: with
    // nothing else able to re-trigger schedule_execute for the same slot,
    // the group would never reconfigure and Bluesim would spin forever
    // (confirmed directly -- DEBUG_SCHEDULER's "schedule_execute: advancing
    // order level" print fires within the first ~20 cycles here, long before
    // pmu1's ~640-cycle init, and the group never reconfigured without this
    // fix). Caching the dispatched config into a register (mirroring
    // pending_delivery/detect_delivery below) decouples the pulse from
    // pmu1's readiness: cache_scheduler_config below has no dependency on
    // pmu1 at all, so it always catches the one-shot pulse the cycle it
    // fires, and apply_scheduler_config can then wait as long as it needs
    // to for pmu1 (or anything else) to actually be ready.
    Reg#(Maybe#(ReconfigurablePMU_3META_COMPUTE_Config)) pending_config <- mkReg(tagged Invalid);

    // Convenience: convert `Location` coords to BDPI-friendly ints
    Int#(32) x = unpack(zeroExtend(pack(neighbor_location.x)));
    Int#(32) y = unpack(zeroExtend(pack(neighbor_location.y)));

    /****** Internal Units ******/
    // Neighbor adapters bridge RecvCommit/SendCommit (external interconnect) to local FIFOFs (used by mkMemoryUnit).
    // These adapters simply wrap a FIFO with commit-style methods (recv/send) so the fabric can apply
    // backpressure/ack semantics without changing mkMemoryUnit's FIFO-based implementation.
    RecvCommitToFIFOF#(ChannelMessageBits) neighborInAdapter <- mkRecvCommitToFIFOF;
    SendCommitToFIFOF#(DataWithPTarget) neighborOutAdapter <- mkFIFOFToSendCommitDataWithPTarget;

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

    let pmu1 <- mkMemoryUnit(internal_fifos[0], internal_fifos[1], id, x, y, 0, neighborInAdapter.fifof, neighborOutAdapter.fifof, neighbor_flags);

    rule drive_pmu1_credit_grants;
        pmu1.offchip_read_credit_grant(oc_rd_grant_w);
        pmu1.offchip_write_credit_grant(oc_wr_grant_w);
    endrule
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);

    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[4], internal_fifos[5], id, 4);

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
                location.x, location.y,
                pmu1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued(),
                cu1.all_outputs_end_token_dequeued());
    endrule
`endif

    rule detect_done if (configured && !done_sent
        && pmu1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued()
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

    // See pending_config's declaration above for why this group -- unlike
    // the other three -- needs to cache the scheduler's one-shot
    // config_ready()/get_next_config() pulse rather than consuming it
    // directly from apply_scheduler_config: pmu1's own implicit readiness
    // (boot-time table init, among other transient conditions) must never
    // gate whether the pulse itself is caught.
    rule cache_scheduler_config if (scheduler.config_ready() && !isValid(pending_config));
        pending_config <= tagged Valid scheduler.get_next_config();
    endrule

    // Per port, in priority order:
    //  1. a Tag_Request/Tag_Terminate arriving from the fabric on this same
    //     port -- feed it to the embedded scheduler instead of the
    //     handshake (it decides when to (re)configure and, later, feeds
    //     detect_delivery/consume_delivery below once this resource is
    //     configured for the right SID).
    //  2. plain data -- pass through to this port's handshake untouched.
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
                frominterconnect_fifof[i].fifof.deq;
                ChannelMessage cm = unpack(raw);
                case (cm.body) matches
                    tagged Tag_Request .r: scheduler.put_request(tagged Tag_Request RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                    tagged Tag_Terminate .r: scheduler.put_request(tagged Tag_Terminate RequestType {
                        request_id: cm.id, location: r.location, ctr: r.ctr,
                        requester_port: r.requester_port, target_location: r.target_location });
                endcase
            end else if (handshake_input_fifos[i].notFull) begin
                handshake_input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                frominterconnect_fifof[i].fifof.deq;
            end
        endrule
    end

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
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    // A standalone Tag_EndToken needs no rewrite: it carries no payload
                    // and is not in the Tag_Data domain, so enq_msg = raw_msg already
                    // forwards it into the internal pipeline unchanged.
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple3(tpl_1(d), tpl_2(d), tpl_3(d)), id: cm.id });
                    end
                    internal_fifos[0][i].enq(enq_msg);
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
                if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid) begin 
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
                    tagged Tag_Inner .data:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    // attach_out CAN send this one now, so it must not be drained as
                    // stale -- only a foreign-SID end token is.
                    tagged Tag_EndToken:
                        if (out_cm.id.sid != id.Valid.sid)
                            output_fifo[i].deq;
                    // attach_out always processes Tag_EndToken (no sid gate,
                    // unlike Tag_Data) -- it is never "stale/unprocessable",
                    // so don't drain it here. Draining it before the real
                    // output_handshakes[i].rcv.accept() fires would pop it
                    // out of output_fifo after only a single datain() call,
                    // and since output_handshakes[i].rcv's input_wire is a
                    // DWire that must be held/re-presented every cycle until
                    // genuinely accepted, the end token would never be
                    // re-offered and could be silently lost.
                    tagged Tag_EndToken: noAction;
                    default: output_fifo[i].deq;
                endcase
            end
        end
    endrule

    // This group's embedded scheduler applies configuration directly as a
    // wide vector -- no network fragmentation/reassembly, since the
    // scheduler and this pipeline share the same module instance.
    // Consumes pending_config (cached by cache_scheduler_config above)
    // rather than scheduler.config_ready()/get_next_config() directly -- see
    // pending_config's declaration for why: this rule's own implicit guard
    // (from calling pmu1.set_new_config(), among others) can legitimately
    // stay false for hundreds of cycles after the scheduler's one-shot
    // pulse, and pending_config is what keeps that pulse's payload alive
    // until this rule is actually able to fire.
    // (Defined after attach_out/accept_deq: bsc requires rules named in a
    // preempts pragma -- other than the one it annotates -- to already be
    // textually defined at that point.)
    (* descending_urgency = "apply_scheduler_config, dbg_done_status" *)
    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (pending_config matches tagged Valid .cfg);
        pending_config <= tagged Invalid;
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        pmu1.set_new_config(cfg.pmu1);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        mu2.set_new_config(cfg.mu2, new_id.sid);
        mu3.set_new_config(cfg.mu3, new_id.sid);
        cu1.set_new_config(cfg.cu1);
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

    method Action write_config(ReconfigurablePMU_3META_COMPUTE_Config cfg, Bool ready) = scheduler.write_config(cfg, ready);
    method Action start() = scheduler.start();
    method Bool is_finished() = scheduler.is_finished();

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    // Expose neighbor ports for interconnect wiring (commit-style interfaces)
    // The interconnect connects to these; internally we feed mkMemoryUnit with the adapters' FIFOs.
    interface RecvCommit neighbor_in;
        method Action datain(ChannelMessageBits data);
            neighborInAdapter.recv.datain(data);
        endmethod
        method Bool accept() = neighborInAdapter.recv.accept();
    endinterface
    interface neighbor_out = neighborOutAdapter.send;

    interface bfs_out_req_space = pmu1.pmu_out_req_space;
    interface bfs_out_rsp_space = pmu1.pmu_out_rsp_space;
    interface bfs_out_dealloc   = pmu1.pmu_out_dealloc;
    interface bfs_out_upd       = pmu1.pmu_out_upd;
    interface bfs_out_req_data  = pmu1.pmu_out_req_data;
    interface bfs_in_req_space = pmu1.pmu_in_req_space;
    interface bfs_in_rsp_space = pmu1.pmu_in_rsp_space;
    interface bfs_in_dealloc   = pmu1.pmu_in_dealloc;
    interface bfs_in_upd       = pmu1.pmu_in_upd;
    interface bfs_in_req_data  = pmu1.pmu_in_req_data;
    interface bfs_noc_out = pmu1.pmu_noc_out;
    interface bfs_noc_in  = pmu1.pmu_noc_in;

    method Action print_pmu_stats();
        pmu1.print_stats();
    endmethod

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
