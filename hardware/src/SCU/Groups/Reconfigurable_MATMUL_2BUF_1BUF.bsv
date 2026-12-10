package Reconfigurable_MATMUL_2BUF_1BUF;

import Types::*; import Parameters::*;
import ConfigReg::*; import ALU::*;
`ifdef PIPELINE_ALUS
import PipelinedReduction::*;
`endif
import Vector::*; import List::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableMatmulUnit::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import PMUSpillPort::*;
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;
`endif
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
import GetPut::*;
import Scheduler::*;
import SchedulerImport::*;
import FIFONto1::*;
// State typedef moved to Reconfigurable_Any.bsv

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLE_MATMUL_2BUF_1BUF 1
`define DEBUG_RECONFIGURABLE_MATMUL_2BUF_1BUF_DISPLAY(args) (`DEBUG_RECONFIGURABLE_MATMUL_2BUF_1BUF != 0 ? $display args : noAction)

typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurableMATMUL_2BUF_1BUF;
    interface Vector#(3, PMUSpillEndpoint) spill_ports;
    method Action set_location(Location new_location);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface Vector#(NUM_PORTS, Put#(RequestChannel)) scheduler_requests;
    method Action transport_idle(Bool idle);

    method Action write_config(ReconfigurableMATMUL_2BUF_1BUF_Config cfg, Bool ready);
    method Action start();
    method Bool is_finished();

    (* always_ready *)
    method Bool reconfig_applied();
endinterface

// Avoid `CommitIfc`'s `fire_when_enabled` mkConnection assertions by using an
// explicit link module (one instance per connection).
module mkCommitLink#(SendCommit#(t) s, RecvCommit#(t) r)(Empty) provisos (Bits#(t, a__));
    rule connectData;
        r.datain(s.dataout());
    endrule

    rule connectAck (r.accept());
        s.ack();
    endrule
endmodule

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

module mkReconfigurableMATMUL_2BUF_1BUF_Impl#(Location location,
    Vector#(3, Location) neighbor_locations, Vector#(3, Bit#(4)) neighbor_flags_bits, Bool spill_enabled)
    (ReconfigurableMATMUL_2BUF_1BUF);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    let scheduler <- mkMMUScheduler(location);

    /****** Internal Pipeline ******/
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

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
    Reg#(Maybe#(GlobalPortID)) id <- mkConfigReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    /****** Internal Units ******/
    // Existing PMUs retain their storage/synthesis boundaries; endpoint wiring
    // joins the system's existing neighbor fabric and shared off-chip credits.
    Vector#(3, Wire#(Bool)) read_grants <- replicateM(mkDWire(False));
    Vector#(3, Wire#(Bool)) write_grants <- replicateM(mkDWire(False));
    function Int#(32) coord_x(Integer b) = unpack(zeroExtend(pack(neighbor_locations[b].x)));
    function Int#(32) coord_y(Integer b) = unpack(zeroExtend(pack(neighbor_locations[b].y)));
    let pmu1 <- mkMemoryUnit(internal_fifos[0], internal_fifos[1], id, coord_x(0), coord_y(0), 0, unpack(neighbor_flags_bits[0]));
    let pmu2 <- mkMemoryUnit(internal_fifos[1], internal_fifos[2], id, coord_x(1), coord_y(1), 1, unpack(neighbor_flags_bits[1]));
    let mmu1 <- mkReconfigurableMatmulUnit(internal_fifos[2], internal_fifos[3], id, 2);
`ifdef RTL_FREEZE
    SharedALU shared_alu <- mkSharedALU;
`endif
`ifdef PIPELINE_ALUS
    let reduction <- mkBF16SumSingle;
`endif
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[3], internal_fifos[4], id, 3
`ifdef RTL_FREEZE
        , shared_alu
`endif
`ifdef PIPELINE_ALUS
        , reduction
`endif
    );
    let pmu3 <- mkMemoryUnit(internal_fifos[4], internal_fifos[5], id, coord_x(2), coord_y(2), 4, unpack(neighbor_flags_bits[2]));
    Vector#(3, Reg#(Bool)) spill_completion <- replicateM(mkReg(True));
    Vector#(3, MemoryUnit) buffers = newVector;
    buffers[0] = pmu1;
    buffers[1] = pmu2;
    buffers[2] = pmu3;
    for (Integer b = 0; b < 3; b = b + 1) begin
        // No off-chip bandwidth is added for embedded buffer stages.
        rule drive_buffer_credits;
            buffers[b].offchip_read_credit_grant(read_grants[b]);
            buffers[b].offchip_write_credit_grant(write_grants[b]);
        endrule
`ifndef SYNTHESIS
        rule reject_spill (!spill_enabled && (buffers[b].offchip_read_credit_wanted() || buffers[b].offchip_write_credit_wanted()));
            $fatal(1, "MMU buffer %0d exceeded its local on-chip capacity", b);
        endrule
        // Observe queue occupancy without dequeuing: even a failing monitor
        // must not add scheduling dependencies to the memory datapath.
        rule reject_remote_output (!spill_enabled && buffers[b].has_remote_output());
            $fatal(1, "MMU buffer %0d emitted unsupported remote memory traffic", b);
        endrule
`endif
    end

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
            $display("DONE_DBG MMU loc=(%0d,%0d) pmu1=%0d pmu2=%0d mmu1=%0d cu1=%0d pmu3=%0d",
                active_location.x, active_location.y,
                pmu1.all_outputs_end_token_dequeued(),
                pmu2.all_outputs_end_token_dequeued(),
                mmu1.all_outputs_end_token_dequeued(),
                cu1.all_outputs_end_token_dequeued(),
                pmu3.all_outputs_end_token_dequeued());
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
        && pmu2.all_outputs_end_token_dequeued()
        && pmu3.all_outputs_end_token_dequeued()
        && mmu1.all_outputs_end_token_dequeued()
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
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(d), tpl_2(d), tpl_3(d)), id: cm.id });
                    end else if (cm.body matches tagged Tag_EndToken) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_EndToken, id: cm.id });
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
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_MATMUL_2BUF_1BUF_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
`ifndef SYNTHESIS
                $display("WARN MMU loc=(%0d,%0d) port=%0d: draining output to Invalid target", active_location.x, active_location.y, i);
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
        pmu2.set_new_config(cfg.pmu2);
        pmu3.set_new_config(cfg.pmu3);
        mmu1.set_new_config(cfg.mmu1);
        cu1.set_new_config(cfg.cu1);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        reconfig_applied_pulse.send();
    endrule

    // Public value methods must not directly observe RMU CRegs: those reads
    // conflict in both directions with configuration and can starve it.
    (* preempts = "apply_scheduler_config, sample_spill_completion" *)
    rule sample_spill_completion;
        for (Integer b = 0; b < 3; b = b + 1)
            spill_completion[b] <= buffers[b].all_outputs_end_token_dequeued();
    endrule

    function PMUSpillEndpoint spill_endpoint(Integer b);
        return interface PMUSpillEndpoint;
`ifdef RTL_FREEZE
            interface memory_masters = buffers[b].memory_masters;
            method Bool memory_pending = buffers[b].memory_pending;
            method Bool memory_error = buffers[b].memory_error;
`endif
            interface bfs_out_req_space = buffers[b].pmu_out_req_space;
            interface bfs_out_rsp_space = buffers[b].pmu_out_rsp_space;
            interface bfs_out_dealloc = buffers[b].pmu_out_dealloc;
            interface bfs_out_upd = buffers[b].pmu_out_upd;
            interface bfs_out_accum_ack = buffers[b].pmu_out_accum_ack;
            interface bfs_out_req_data = buffers[b].pmu_out_req_data;
            interface bfs_in_req_space = buffers[b].pmu_in_req_space;
            interface bfs_in_rsp_space = buffers[b].pmu_in_rsp_space;
            interface bfs_in_dealloc = buffers[b].pmu_in_dealloc;
            interface bfs_in_upd = buffers[b].pmu_in_upd;
            interface bfs_in_accum_ack = buffers[b].pmu_in_accum_ack;
            interface bfs_in_req_data = buffers[b].pmu_in_req_data;
            interface bfs_noc_out = buffers[b].pmu_noc_out;
            interface bfs_noc_in = buffers[b].pmu_noc_in;
            method Action print_pmu_stats() = buffers[b].print_stats();
            method Bool offchip_read_credit_wanted() = buffers[b].offchip_read_credit_wanted();
            method Bool offchip_write_credit_wanted() = buffers[b].offchip_write_credit_wanted();
            method Action offchip_read_credit_grant(Bool g); read_grants[b] <= g; endmethod
            method Action offchip_write_credit_grant(Bool g); write_grants[b] <= g; endmethod
            method Bool has_remote_output() = buffers[b].has_remote_output();
            method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = buffers[b].set_spill_origin(x, y, cross_dirs);
`ifdef USE_CACHE_MEMORY
            interface toL2 = buffers[b].toL2;
`endif
            method Bool all_outputs_end_token_dequeued() = spill_completion[b];
        endinterface;
    endfunction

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

    method Action write_config(ReconfigurableMATMUL_2BUF_1BUF_Config cfg, Bool ready);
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

    interface spill_ports = genWith(spill_endpoint);

    interface scheduler_requests = genWith(scheduler_request_port);

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    method Bool reconfig_applied();
        return reconfig_applied_pulse;
    endmethod
endmodule

// Both public constructors retain the MMU synthesis boundary. Neighbor presence
// and spill enable are independent: endpoints with no neighbors can use HBM.
(* synthesize *)
module mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors#(Location location,
    Vector#(3, Location) neighbor_locations, Vector#(3, Bit#(4)) neighbor_flags_bits)
    (ReconfigurableMATMUL_2BUF_1BUF);
    let group <- mkReconfigurableMATMUL_2BUF_1BUF_Impl(location, neighbor_locations, neighbor_flags_bits, True);
    return group;
endmodule

// Compatibility constructor: disabled spill endpoints preserve legacy tests.
(* synthesize *)
module mkReconfigurableMATMUL_2BUF_1BUF#(Location location)(ReconfigurableMATMUL_2BUF_1BUF);
    let group <- mkReconfigurableMATMUL_2BUF_1BUF_Impl(location, replicate(location), replicate(0), False);
    return group;
endmodule
endpackage
