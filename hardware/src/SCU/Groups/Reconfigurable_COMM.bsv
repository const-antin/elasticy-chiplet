package Reconfigurable_COMM;

import Types::*;
import Parameters::*;
import ConfigReg::*;
import Vector::*;
import List::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableMetaUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import ConfigReg::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import Connectable::*;
import GetPut::*;
import Scheduler::*;
import SchedulerImport::*;
import FIFONto1::*;
import CommPSGDatapath::*;

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLE_COMM 1
`define DEBUG_RECONFIGURABLE_COMM_DISPLAY(args) (`DEBUG_RECONFIGURABLE_COMM != 0 ? $display args : noAction)


interface ReconfigurableCOMM;
    method Action set_location(Location new_location);
    interface Vector#(COMM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(COMM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(COMM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(COMM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface Vector#(COMM_PORTS, Put#(RequestChannel)) scheduler_requests;
    method Action transport_idle(Bool idle);

    method Action write_config(ReconfigurableCOMM_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    (* always_ready *)
    method Bool reconfig_applied();
endinterface

(* synthesize *)
module mkReconfigurableCOMM#(Location location) (ReconfigurableCOMM);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    let scheduler <- mkCOMMScheduler(location);



    /****** IO Interfaces ******/
    Vector#(COMM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // Requests merged in from the fabric ingress plus this group's own
    // scheduler-flushed requests, feeding each port's handshake.
    Vector#(COMM_PORTS, FIFOF#(ChannelMessageBits)) handshake_input_fifos <- replicateM(mkSizedFIFOF(2));
    Vector#(COMM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkCommPortFIFO);
    // Keep the twelve ingress rules independent. Only scheduler control
    // traffic is arbitrated onto the scheduler's single request input.
    FIFO_Nto1_IFC#(COMM_PORTS, RequestChannel) scheduler_request_arbiter <- mkFairFIFO_Nto1;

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
    Vector#(COMM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_units -> output_handshakes
    Vector#(COMM_PORTS,FIFOF#(ChannelMessageBits)) output_fifo <- replicateM(mkCommPortFIFO);
    Vector#(COMM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Default True keeps legacy callers unchanged. Hybrid wrappers include
    // bridge staging, remote arrival-close, and allocation cleanup here.
    Wire#(Bool) transport_idle_wire <- mkDWire(True);
    rule drive_output_transport_idle;
        for (Integer p = 0; p < valueOf(COMM_PORTS); p = p + 1)
            output_handshakes[p].transport_idle(transport_idle_wire);
    endrule

    /****** Configuration State ******/
    Reg#(Vector#(COMM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkConfigReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    let datapath <- mkCommPSGDatapath(input_fifos,output_fifo,id);

    rule detect_done if (transport_idle_wire && configured && !done_sent && datapath.finished);
        scheduler.put_done();
        done_sent <= True;
    endrule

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

        if (scheduler.delivery_port() matches tagged Valid .p)
            pending_delivery <= tagged Valid p;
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
    for (Integer i = 0; i < valueOf(COMM_PORTS); i = i + 1) begin
        // Explicitly guarded on notEmpty (rather than an unconditional rule
        // whose body no-ops when empty): an unconditional rule's CAN_FIRE is
        // always True, and since it shares handshake_input_fifos[i] with
        // consume_delivery, bsc's static conflict resolution picks it as the
        // "blocking" rule every cycle -- starving consume_delivery forever
        // even when this rule has nothing to do. Gating on notEmpty lets bsc
        // see this rule genuinely cannot fire when idle, freeing the cycle
        // for consume_delivery.
        // A full handshake FIFO must disable this producer rule. Otherwise
        // its no-op branch wins priority over handle_request, preventing the
        // consumer from freeing space and permanently blocking this ingress.
        rule merge_port_input if (frominterconnect_fifof[i].fifof.notEmpty &&
            (is_scheduler_request(frominterconnect_fifof[i].fifof.first) ||
             handshake_input_fifos[i].notFull));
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
    rule consume_delivery if (pending_delivery matches tagged Valid .p &&& p==0 &&& handshake_input_fifos[0].notFull);
        consume_delivery_action(0);
    endrule

    (* descending_urgency = "consume_delivery_1, merge_port_input_1" *)
    rule consume_delivery_1 if (pending_delivery matches tagged Valid .p &&& p==1 &&& handshake_input_fifos[1].notFull);
        consume_delivery_action(1);
    endrule

    (* descending_urgency = "consume_delivery_2, merge_port_input_2" *)
    rule consume_delivery_2 if (pending_delivery matches tagged Valid .p &&& p==2 &&& handshake_input_fifos[2].notFull);
        consume_delivery_action(2);
    endrule

    (* descending_urgency = "consume_delivery_3, merge_port_input_3" *)
    rule consume_delivery_3 if (pending_delivery matches tagged Valid .p &&& p==3 &&& handshake_input_fifos[3].notFull);
        consume_delivery_action(3);
    endrule

    (* descending_urgency = "consume_delivery_4, merge_port_input_4" *)
    rule consume_delivery_4 if (pending_delivery matches tagged Valid .p &&& p==4 &&& handshake_input_fifos[4].notFull);
        consume_delivery_action(4);
    endrule

    (* descending_urgency = "consume_delivery_5, merge_port_input_5" *)
    rule consume_delivery_5 if (pending_delivery matches tagged Valid .p &&& p==5 &&& handshake_input_fifos[5].notFull);
        consume_delivery_action(5);
    endrule

    (* descending_urgency = "consume_delivery_6, merge_port_input_6" *)
    rule consume_delivery_6 if (pending_delivery matches tagged Valid .p &&& p==6 &&& handshake_input_fifos[6].notFull);
        consume_delivery_action(6);
    endrule

    (* descending_urgency = "consume_delivery_7, merge_port_input_7" *)
    rule consume_delivery_7 if (pending_delivery matches tagged Valid .p &&& p==7 &&& handshake_input_fifos[7].notFull);
        consume_delivery_action(7);
    endrule

    (* descending_urgency = "consume_delivery_8, merge_port_input_8" *)
    rule consume_delivery_8 if (pending_delivery matches tagged Valid .p &&& p==8 &&& handshake_input_fifos[8].notFull);
        consume_delivery_action(8);
    endrule

    (* descending_urgency = "consume_delivery_9, merge_port_input_9" *)
    rule consume_delivery_9 if (pending_delivery matches tagged Valid .p &&& p==9 &&& handshake_input_fifos[9].notFull);
        consume_delivery_action(9);
    endrule

    (* descending_urgency = "consume_delivery_10, merge_port_input_10" *)
    rule consume_delivery_10 if (pending_delivery matches tagged Valid .p &&& p==10 &&& handshake_input_fifos[10].notFull);
        consume_delivery_action(10);
    endrule

    (* descending_urgency = "consume_delivery_11, merge_port_input_11" *)
    rule consume_delivery_11 if (pending_delivery matches tagged Valid .p &&& p==11 &&& handshake_input_fifos[11].notFull);
        consume_delivery_action(11);
    endrule
    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!reconfiguring && isValid(id));
        for (Int#(32) i = 0; i < fromInteger(valueOf(COMM_PORTS)); i = i + 1) begin
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Data .data &&& out_cm.id.sid == id.Valid.sid) begin
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(data), tpl_2(data), tpl_3(data)), id: tgt.gpid });
                    output_handshakes[i].rcv.datain(element);
                end else if (out_cm.body matches tagged Tag_EndToken) begin
                    output_handshakes[i].rcv.datain(pack(ChannelMessage { body: tagged Tag_EndToken, id: tgt.gpid }));
                end
            end
        end
    endrule

    // Drop messages once the output unit has acknowledged them (its recv.accept
    // goes high in the same cycle that send.ack is called downstream).
    // Also drain output FIFOs for ports whose target is Invalid (no downstream consumer).
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(COMM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_COMM_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
`ifndef SYNTHESIS
                $display("WARN COMM loc=(%0d,%0d) port=%0d: draining output to Invalid target", active_location.x, active_location.y, i);
`endif
                output_fifo[i].deq;
            end
        end
    endrule

    // This group's embedded scheduler applies configuration directly as a
    // wide vector -- no network fragmentation/reassembly, since the
    // scheduler and this pipeline share the same module instance.
    // (Defined after attach_out/accept_deq: bsc requires rules named in a
    // preempts pragma -- other than the one it annotates -- to already be
    // textually defined at that point.)
    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (transport_idle_wire);
        let cfg <- scheduler.next_config.get();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        datapath.configure(cfg);
        for (Integer i = 0; i < valueOf(COMM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(COMM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        reconfig_applied_pulse.send();
    endrule

    method Action set_location(Location new_location)
        if (!location_locked && !isValid(relocated_location));
        location_locked <= True;
        relocated_location <= tagged Valid new_location;
        scheduler.set_location(new_location);
        for (Integer p = 0; p < valueOf(COMM_PORTS); p = p + 1) begin
            input_handshakes[p].set_location(new_location);
            output_handshakes[p].set_location(new_location);
        end
    endmethod

    method Action write_config(ReconfigurableCOMM_Config cfg, Bool ready);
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
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod
endmodule

endpackage
