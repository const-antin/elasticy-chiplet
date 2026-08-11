import Types::*; import Parameters::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableIOUnit::*;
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
import Scheduler::*;
import SchedulerImport::*;
// State typedef moved to Reconfigurable_Any.bsv

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_IO_3META
`define DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(args) if (False) $display args
`endif

typedef 4 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

// GetPortResponse and PublicOutputHandshake are defined in HandshakeTypes.

interface ReconfigurableIO_3META;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;

    method Action write_config(ReconfigurableIO_3META_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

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
module mkReconfigurableIO_3META#(Location location)(ReconfigurableIO_3META);

    let scheduler <- mkIOScheduler(location);

    Wire#(Bool) oc_rd_grant_w <- mkDWire(False);
    Wire#(Bool) oc_wr_grant_w <- mkDWire(False);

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

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[4];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    /****** Configuration State ******/
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    /****** Internal Units ******/
    let io1 <- mkReconfigurableIOUnit(internal_fifos[0], internal_fifos[1], id, 0);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);

    rule drive_io1_credit_grants;
        io1.offchip_read_credit_grant(oc_rd_grant_w);
        io1.offchip_write_credit_grant(oc_wr_grant_w);
    endrule

    // Snapshot io1's credit-wanted signals into ConfigRegs each cycle.
    // The value methods below read ONLY these regs, making them CF with
    // reconfigure_me (which writes io1 state through set_new_config).
    // Without this, BSC sees the value methods' read-set overlapping
    // reconfigure_me's write-set and marks them conflicting — any rule
    // that calls the value method then permanently blocks reconfigure_me.
    Reg#(Bool) rg_oc_rd_want[2] <- mkCReg(2, False);
    Reg#(Bool) rg_oc_wr_want[2] <- mkCReg(2, False);

    rule snapshot_credit_wants;
        rg_oc_rd_want[1] <= io1.offchip_read_credit_wanted();
        rg_oc_wr_want[1] <= io1.offchip_write_credit_wanted();
    endrule

    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
`ifndef SYNTHESIS
        if (dbg_done_ctr[7:0] == 0)
            $display("DONE_DBG IO loc=(%0d,%0d) io1=%0d mu1=%0d mu2=%0d mu3=%0d",
                location.x, location.y,
                io1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued());
`endif
    endrule

    rule detect_done if (configured && !done_sent
        && io1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued());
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

    function Bool port_target_not_full(PortID p);
        Bool result = False;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            if (p == fromInteger(i))
                result = handshake_input_fifos[i].notFull;
        return result;
    endfunction

    // Per port, in priority order:
    //  1. a Tag_Request/Tag_Terminate arriving from the fabric on this same
    //     port -- feed it to the embedded scheduler instead of the
    //     handshake (it decides when to (re)configure and, later, feeds
    //     detect_delivery/consume_delivery above once this resource is
    //     configured for the right SID).
    //  2. plain data -- pass through to this port's handshake untouched.
    // Tag_Request/Tag_Terminate ride the ordinary per-port fabric ingress
    // (same as data): they are not a "privileged" VC in the interconnect
    // (see vc_data_is_privileged in VCInterconnect.bsv), and HandshakeFabricBridge
    // addresses them directly to this group's own location -- see Task 6.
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

    // consume_delivery's dispatch loop below touches every
    // handshake_input_fifos[i] (conditionally, but bsc's static conflict
    // analysis can't see that only the matching i actually fires at
    // runtime), so bsc conservatively treats it as conflicting with *every*
    // port's merge_port_input instance -- not just the target port's. Left
    // unresolved, bsc's default priority subordinates consume_delivery to
    // all four merge_port_input rules, so sustained fabric traffic on *any*
    // port (not just the delivery's target) can starve a pending delivery
    // indefinitely. Force the intended priority explicitly: a scheduler
    // hand-off (a rare, one-shot event per dispatched slot) must always beat
    // plain data passthrough. This is safe -- delaying an unrelated port's
    // data by a cycle when both want to fire the same cycle is harmless
    // (FIFOF backpressure, no data loss).
    // (Defined after the merge_port_input loop: like preempts, bsc requires
    // rules named in a descending_urgency pragma -- other than the one it
    // annotates -- to already be textually defined.)
    (* descending_urgency = "consume_delivery, merge_port_input" *)
    (* descending_urgency = "consume_delivery, merge_port_input_1" *)
    (* descending_urgency = "consume_delivery, merge_port_input_2" *)
    (* descending_urgency = "consume_delivery, merge_port_input_3" *)
    rule consume_delivery if (pending_delivery matches tagged Valid .p &&& port_target_not_full(p));
        let d <- scheduler.get_delivery();
        PortID deliver_port = tpl_1(d);
        RequestType rq = tpl_2(d);
        ChannelMessage cm = ChannelMessage {
            body: tagged Tag_Request ChannelMessageRequestType {
                location: rq.location, ctr: rq.ctr,
                requester_port: rq.requester_port, target_location: rq.target_location },
            id: rq.request_id };
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            if (deliver_port == fromInteger(i))
                handshake_input_fifos[i].enq(pack(cm));
        pending_delivery <= tagged Invalid;
    endrule

    rule forward if (!reconfiguring);
        if (configured) begin
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), tpl_3(d), tpl_4(d)), id: cm.id });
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
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple4(tpl_1(data), tpl_2(data), tpl_3(data), tpl_4(data)), id: tgt.gpid });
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
                    `DEBUG_RECONFIGURABLE_IO_3META_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Inner .data:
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
    // (Defined after attach_out/accept_deq: bsc requires rules named in a
    // preempts pragma -- other than the one it annotates -- to already be
    // textually defined at that point.)
    (* preempts = "apply_scheduler_config, (attach_out, accept_deq)" *)
    rule apply_scheduler_config if (scheduler.config_ready());
        let cfg = scheduler.get_next_config();
        targets <= cfg.targets;
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        io1.set_new_config(cfg.io1, new_id.sid);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        mu2.set_new_config(cfg.mu2, new_id.sid);
        mu3.set_new_config(cfg.mu3, new_id.sid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        rg_oc_rd_want[0] <= False;
        rg_oc_wr_want[0] <= False;
        reconfig_applied_pulse.send();
    endrule

    method Action write_config(ReconfigurableIO_3META_Config cfg, Bool ready) = scheduler.write_config(cfg, ready);
    method Action start() = scheduler.start();
    method Bool is_finished() = scheduler.is_finished();

    method Bool offchip_read_credit_wanted();
        return rg_oc_rd_want[1];
    endmethod
    method Bool offchip_write_credit_wanted();
        return rg_oc_wr_want[1];
    endmethod
    method Action offchip_read_credit_grant(Bool g);
        oc_rd_grant_w <= g;
    endmethod
    method Action offchip_write_credit_grant(Bool g);
        oc_wr_grant_w <= g;
    endmethod
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
endmodule
