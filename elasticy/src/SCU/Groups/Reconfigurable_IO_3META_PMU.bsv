import Types::*; import Parameters::*;
import ConfigReg::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableIOUnit::*;
import AddressStream::*;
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
import MemoryBackendIfc::*;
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

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_RECONFIGURABLE_IO_3META_PMU 1
`define DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(args) (`DEBUG_RECONFIGURABLE_IO_3META_PMU != 0 ? $display args : noAction)

typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

// GetPortResponse and PublicOutputHandshake are defined in HandshakeTypes.

interface ReconfigurableIO_3META_PMU;
    interface PMUSpillEndpoint spill_port;
    // Memory attachment for hardware; define ADDRESS_STREAM_EXTERNAL_MEMORY
    // to use the same external connection in Bluesim. SYNTHESIS selects it.
    interface Get#(AddressRequest) memory_requests;
    interface Put#(Tile) memory_responses;
    method Action set_location(Location new_location);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface Vector#(NUM_PORTS, Put#(RequestChannel)) scheduler_requests;
    method Action transport_idle(Bool idle);
    method Action context_transport_idle(Bool input_idle, Bool output_idle);

    method Action write_config(ReconfigurableIO_3META_PMU_Config cfg, Bool ready);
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
module mkReconfigurableIO_3META_PMU#(Location location, Location memory_location, Bit#(4) neighbor_flags_bits)(ReconfigurableIO_3META_PMU);

    Reg#(Maybe#(Location)) relocated_location <- mkConfigReg(tagged Invalid);
    Reg#(Bool) location_locked <- mkReg(False);
    Location active_location = fromMaybe(location, relocated_location);

    let scheduler <- mkIOPMUScheduler(location);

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

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[5];
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Default True keeps legacy callers unchanged. Hybrid wrappers include
    // bridge staging, remote arrival-close, and allocation cleanup here.
    Wire#(Bool) transport_idle_wire <- mkDWire(True);
    Wire#(Bool) input_transport_idle_wire <- mkDWire(True);
    rule drive_output_transport_idle;
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1)
            output_handshakes[p].transport_idle(transport_idle_wire);
    endrule

    /****** Configuration State ******/
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) output_id <- mkReg(tagged Invalid);
    Reg#(Maybe#(ReconfigurableIO_3META_PMU_Config)) pending_config <- mkReg(tagged Invalid);
    Reg#(Bool) output_active <- mkReg(False);
    Reg#(Bool) backend_input_closed <- mkReg(False);
    PulseWire output_reconfiguring <- mkPulseWire;
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) done_sent <- mkReg(True);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    /****** Internal Units ******/
    let io1 <- mkReconfigurableIOUnit(internal_fifos[0], internal_fifos[1], id, 0);
    // A two-entry request pipeline breaks the synthesized method scheduling
    // dependency between memory request retirement and fabric output ack.
    // Read entries carry addresses, not prefetched data. Write entries retain
    // one ordinary transfer payload; this is fixed pipeline storage, not SRAM.
    FIFOF#(AddressRequest) memory_request_queue <- mkSizedFIFOF(2);
    rule queue_memory_request;
        let req <- io1.request.get;
        memory_request_queue.enq(req);
    endrule
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);

    // IO FIFO contexts share the existing PMU SRAM. Non-FIFO programs keep
    // the original linked PMU and serialize reconfiguration. An instance's
    // storage discipline is fixed by its first configuration (until reset).
    Reg#(Bool) storage_selected <- mkReg(False);
    Reg#(Bool) all_preloaded_fifo <- mkReg(True);
    Reg#(Bool) shared_storage <- mkReg(False);
    Reg#(Bool) shared_input_started <- mkReg(False);
    Reg#(PortID) shared_input_port <- mkReg(0);
    Reg#(PortID) shared_output_port <- mkReg(0);
    Reg#(Bool) shared_output_closed <- mkReg(True);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) pmu_inputs
        <- replicateM(mkPipelineFIFOF);
    let pmu1 <- mkMemoryUnit(pmu_inputs, internal_fifos[5], output_id,
        unpack(zeroExtend(pack(memory_location.x))),
        unpack(zeroExtend(pack(memory_location.y))), 4, unpack(neighbor_flags_bits));

    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        rule shared_store (configured && shared_storage && shared_input_started && !done_sent
                           && shared_input_port == fromInteger(p));
            ChannelMessage cm = unpack(internal_fifos[4][p].first);
            if (cm.id.sid != fromMaybe(?, id).sid)
                $fatal(1, "Shared PMU received a tile from the wrong input context");
            case (cm.body) matches
                tagged Tag_Data {.data, .st, .tst}: begin
                    case (data) matches
                        tagged Tag_Tile .tile: pmu1.shared_stream.put_tile.put(
                            PMUTaggedTile {t: tile, st: st, t_st: tst, et: 0});
                        default: $fatal(1, "Shared IO PMU requires tile input");
                    endcase
                end
                tagged Tag_EndToken: pmu1.shared_stream.close_stream;
                default: $fatal(1, "Unexpected shared PMU input");
            endcase
`ifdef IO_PMU_TRACE
            let ticks <- $time;
            $display("DB_STORE cycle=%0d config=%0d port=%0d end=%0d occupied=%0d", ticks/10,
                cm.id.sid.id, p, pack(channel_message_inner_stream_end(cm)), pmu1.shared_stream.occupied);
`endif
            internal_fifos[4][p].deq;
        endrule
        // Ordinary configurations have no lookahead payload storage.
        rule feed_pmu (configured && !shared_storage && !output_reconfiguring
                       && !isValid(pending_config) && id == output_id);
            pmu_inputs[p].enq(internal_fifos[4][p].first);
            internal_fifos[4][p].deq;
        endrule
        rule shared_drain (shared_storage && output_active && !output_reconfiguring
                           && !shared_output_closed && shared_output_port == fromInteger(p));
            let tile <- pmu1.shared_stream.get_tile.get;
            internal_fifos[5][p].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile tile.t, tile.st, tile.t_st),
                id: fromMaybe(?, output_id)}));
        endrule
        rule shared_end (shared_storage && output_active && !output_reconfiguring
                         && !shared_output_closed && shared_output_port == fromInteger(p)
                         && pmu1.shared_stream.end_ready);
            pmu1.shared_stream.retire_end;
            internal_fifos[5][p].enq(pack(ChannelMessage {
                body: tagged Tag_EndToken, id: fromMaybe(?, output_id)}));
            shared_output_closed <= True;
        endrule
        // Unselected lanes retain ordinary pass-through semantics, but cannot
        // cross the output context boundary. They carry no lookahead storage.
        rule shared_other_lane (shared_storage && configured && !done_sent
            && shared_input_port != fromInteger(p) && id == output_id && !isValid(pending_config));
            internal_fifos[5][p].enq(internal_fifos[4][p].first);
            internal_fifos[4][p].deq;
        endrule
    end
    Reg#(Bool) spill_completion <- mkReg(True);
    Reg#(Bool) rd_prefer_pmu <- mkReg(False);
    Reg#(Bool) wr_prefer_pmu <- mkReg(False);

    // One shared credit client: each granted beat goes to exactly one consumer.
    rule drive_io1_credit_grants;
        Bool pr = pmu1.offchip_read_credit_wanted() && (rd_prefer_pmu || !io1.offchip_read_credit_wanted());
        Bool pw = pmu1.offchip_write_credit_wanted() && (wr_prefer_pmu || !io1.offchip_write_credit_wanted());
        io1.offchip_read_credit_grant(oc_rd_grant_w && !pr);
        io1.offchip_write_credit_grant(oc_wr_grant_w && !pw);
        pmu1.offchip_read_credit_grant(oc_rd_grant_w && pr);
        pmu1.offchip_write_credit_grant(oc_wr_grant_w && pw);
        if (oc_rd_grant_w) rd_prefer_pmu <= !pr;
        if (oc_wr_grant_w) wr_prefer_pmu <= !pw;
    endrule

    // Snapshot both consumers' credit demand. Expose the previous-cycle
    // CReg port so a caller can read demand and grant credit in one rule
    // without forming a grant -> arbitration -> demand scheduling cycle.
    // The value methods below read ONLY these regs, making them CF with
    // reconfigure_me (which writes io1 state through set_new_config).
    // Without this, BSC sees the value methods' read-set overlapping
    // reconfigure_me's write-set and marks them conflicting — any rule
    // that calls the value method then permanently blocks reconfigure_me.
    Reg#(Bool) rg_oc_rd_want[2] <- mkCReg(2, False);
    Reg#(Bool) rg_oc_wr_want[2] <- mkCReg(2, False);

    rule snapshot_credit_wants;
        rg_oc_rd_want[1] <= io1.offchip_read_credit_wanted() || pmu1.offchip_read_credit_wanted();
        rg_oc_wr_want[1] <= io1.offchip_write_credit_wanted() || pmu1.offchip_write_credit_wanted();
    endrule

`ifndef SYNTHESIS
    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);
    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
        if (dbg_done_ctr[7:0] == 0)
            $display("DONE_DBG IO loc=(%0d,%0d) io1=%0d mu1=%0d mu2=%0d mu3=%0d",
                active_location.x, active_location.y,
                io1.all_outputs_end_token_dequeued(),
                mu1.all_outputs_end_token_dequeued(),
                mu2.all_outputs_end_token_dequeued(),
                mu3.all_outputs_end_token_dequeued());
    endrule
`endif

    // Separate input ownership from output retirement. The PMU has accepted
    // every external End before the scheduler is allowed to reuse the front
    // end. Its SID/targets/replay state remain live on output_id meanwhile.
    function Bool input_pipeline_drained();
        Bool empty = True;
        for (Integer stage = 0; stage < valueOf(NUM_STAGES); stage = stage + 1)
            for (Integer port = 0; port < valueOf(NUM_PORTS); port = port + 1)
                empty = empty && !internal_fifos[stage][port].notEmpty;
        for (Integer port = 0; port < valueOf(NUM_PORTS); port = port + 1)
            empty = empty && !pmu_inputs[port].notEmpty && !input_fifos[port].notEmpty
                && input_handshakes[port].ready_for_new_data()
                && !input_handshakes[port].has_response();
        return empty;
    endfunction

    function Bool output_pipeline_drained();
        Bool empty = True;
        for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1)
            empty = empty && !output_fifo[p].notEmpty;
        return empty;
    endfunction

    rule detect_input_done if (configured && !done_sent && output_active
        && input_transport_idle_wire
        && !isValid(pending_config) && id == output_id
        && input_pipeline_drained()
        && io1.all_outputs_end_token_dequeued()
        && mu1.all_outputs_end_token_dequeued()
        && mu2.all_outputs_end_token_dequeued()
        && mu3.all_outputs_end_token_dequeued()
        && (shared_storage ? pmu1.shared_stream.input_closed : pmu1.external_inputs_closed())
        && (shared_storage || spill_completion)
`ifdef IO_PMU_SERIAL_RECONFIG
        && transport_idle_wire && output_pipeline_drained()
        && spill_completion
`endif
        );
        scheduler.put_done();
`ifdef IO_PMU_TRACE
        let ticks <- $time;
        $display("DB_STATE cycle=%0d config=%0d event=input_closed", ticks/10, fromMaybe(?, id).sid.id);
`endif
        done_sent <= True;
        backend_input_closed <= True;
        `DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(("IO_CONTEXT input_closed sid=%0d", fromMaybe(?, id).sid.id));
    endrule

    rule retire_output (output_active && backend_input_closed
                       && transport_idle_wire && output_pipeline_drained()
                       && spill_completion);
        output_active <= False;
`ifdef IO_PMU_TRACE
        let ticks <- $time;
        $display("DB_STATE cycle=%0d config=%0d event=output_retired", ticks/10, fromMaybe(?, output_id).sid.id);
`endif
        `DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(("IO_CONTEXT output_retired sid=%0d", fromMaybe(?, output_id).sid.id));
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
    // on the delivered port. A single dynamically-indexed rule was tried
    // first (using a `case` on the runtime port value for both the notFull
    // check and the dispatch enq) and both compiled -- per the generated
    // .sched file -- to a condition requiring *all four* ports'
    // handshake_input_fifos to be simultaneously not-full, not just the
    // delivery's own target: bsc's derivation of a single rule's overall
    // firing condition, when it contains a call to an action method with an
    // implicit guard (enq requires notFull) selected by a *runtime* index,
    // does not derive the "only the selected index's guard matters"
    // implication the way it does for a call gated by a *static* (per
    // generated rule instance) index. That silently starved the whole
    // mechanism whenever any single one of the *other* three ports'
    // handshake_input_fifos happened to be full for any legitimate reason
    // (confirmed with a dedicated test driving sustained plain-data traffic
    // into a non-target port, which fills that port's FIFO and leaves it
    // full since nothing ever drains data delivered to a port with no open
    // channel) -- every earlier test scenario left the other three ports'
    // FIFOs trivially empty, which is what masked the bug until now.
    //
    // Splitting into one rule per statically-known port index, exactly like
    // merge_port_input, sidesteps the issue entirely: each generated rule
    // only ever references its own fixed handshake_input_fifos[i], so there
    // is no dynamic index for bsc to (mis)handle.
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
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Data d, id: cm.id });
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
    rule attach_out if (!output_reconfiguring && output_active && isValid(output_id));
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_fifo[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Data .data &&& out_cm.id.sid == output_id.Valid.sid) begin
                    let element = pack(ChannelMessage { body: tagged Tag_Data data, id: tgt.gpid });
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
    // Also drain stale messages that attach_out cannot process (wrong SID, wrong
    // message type, wrong pipeline stage) to prevent permanent pipeline blockage.
    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifo[i].notEmpty) begin
                    output_fifo[i].deq;
                end else begin
                    `DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                end
            end else if (!isValid(targets[i]) && output_fifo[i].notEmpty) begin
                output_fifo[i].deq;
            end else if (output_fifo[i].notEmpty &&& isValid(output_id)) begin
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                case (out_cm.body) matches
                    tagged Tag_Data .data:
                        if (out_cm.id.sid != output_id.Valid.sid)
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
    // (Defined after attach_out/accept_deq: bsc requires rules named in a
    // preempts pragma -- other than the one it annotates -- to already be
    // textually defined at that point.)
    (* descending_urgency = "apply_scheduler_config, dbg_done_status" *)
    // The always-enabled credit snapshot reads the address engine's config.
    // Configuration must win their conflict or the snapshot starves it forever.
    (* preempts = "apply_scheduler_config, snapshot_credit_wants" *)
    rule apply_scheduler_config if (!isValid(pending_config) && done_sent);
        let cfg <- scheduler.next_config.get();
        Bool fifo_mode = False;
        PortID in_port = 0;
        if (cfg.pmu1 matches tagged Valid .pc &&& pc matches tagged Tag_Bufferize .b) begin
            fifo_mode = b.passthrough && (b.storage_limit >> 16) != 32'h8000;
            in_port = b.data_input_idx;
        end
`ifdef USE_CACHE_MEMORY
        fifo_mode = False;
`endif
        fifo_mode = fifo_mode && all_preloaded_fifo;
        if (storage_selected && shared_storage != fifo_mode)
            $fatal(1, "IO PMU cannot mix shared FIFO and linked configurations within one reset lifetime");
        storage_selected <= True;
        shared_storage <= fifo_mode;
        shared_input_port <= in_port;
        shared_input_started <= False;
        pending_config <= tagged Valid cfg;
`ifdef IO_PMU_TRACE
        let ticks <- $time;
        $display("DB_STATE cycle=%0d config=%0d event=input_config", ticks/10, cfg.id.id);
`endif
        let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
        id <= tagged Valid new_id;
        io1.set_new_config(cfg.io1, new_id.sid);
        mu1.set_new_config(cfg.mu1, new_id.sid);
        mu2.set_new_config(cfg.mu2, new_id.sid);
        mu3.set_new_config(cfg.mu3, new_id.sid);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        reconfiguring.send();
        configured <= True;
        done_sent <= False;
        rg_oc_rd_want[0] <= False;
        rg_oc_wr_want[0] <= False;
        reconfig_applied_pulse.send();
        `DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(("IO_CONTEXT input_config sid=%0d", new_id.sid.id));
    endrule

    // Keep begin_stream readiness out of the scheduler's ActionValue rule.
    // Its returned config cannot condition an implicit ready guard reliably;
    // legacy configurations must never wait for shared-stream admission.
    rule start_shared_input (isValid(pending_config) && shared_storage && !shared_input_started);
        pmu1.shared_stream.begin_stream;
        shared_input_started <= True;
    endrule

    (* preempts = "activate_output_context, (sample_spill_completion, snapshot_credit_wants, attach_out, accept_deq)" *)
    rule activate_output_context (!output_active && transport_idle_wire
                                 && (!shared_storage || shared_input_started)
                                 &&& pending_config matches tagged Valid .cfg);
        output_id <= tagged Valid GlobalPortID { sid: cfg.id, pid: 0 };
`ifdef IO_PMU_TRACE
        let ticks <- $time;
        $display("DB_STATE cycle=%0d config=%0d event=output_config", ticks/10, cfg.id.id);
`endif
        targets <= cfg.targets;
        if (shared_storage) begin
            if (cfg.pmu1 matches tagged Valid .pc &&& pc matches tagged Tag_Bufferize .b)
                shared_output_port <= b.data_output_idx;
            shared_output_closed <= False;
        end else pmu1.set_new_config(cfg.pmu1);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            output_handshakes[i].reconfigure(cfg.targets[i]);
        pending_config <= tagged Invalid;
        output_active <= True;
        backend_input_closed <= False;
        spill_completion <= False;
        output_reconfiguring.send();
        `DEBUG_RECONFIGURABLE_IO_3META_PMU_DISPLAY(("IO_CONTEXT output_config sid=%0d", cfg.id.id));
    endrule

    rule sample_spill_completion;
        spill_completion <= shared_storage ? shared_output_closed : pmu1.all_outputs_end_token_dequeued();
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

    method Action write_config(ReconfigurableIO_3META_PMU_Config cfg, Bool ready);
        location_locked <= True;
        Bool eligible = False;
        if (cfg.pmu1 matches tagged Valid .pc &&& pc matches tagged Tag_Bufferize .b)
            eligible = b.passthrough && (b.storage_limit >> 16) != 32'h8000;
        if (storage_selected && shared_storage && !eligible)
            $fatal(1, "Non-FIFO configuration appended to an active shared IO PMU");
        all_preloaded_fifo <= all_preloaded_fifo && eligible;
        scheduler.write_config(cfg, ready);
    endmethod
    method Action start();
        location_locked <= True;
        scheduler.start();
    endmethod
    method Bool is_finished() = transport_idle_wire && scheduler.is_finished()
        && input_transport_idle_wire && done_sent && !output_active && !isValid(pending_config)
        && !memory_request_queue.notEmpty;

    method Action transport_idle(Bool idle);
        transport_idle_wire <= idle;
        input_transport_idle_wire <= idle;
    endmethod

    method Action context_transport_idle(Bool input_idle, Bool output_idle);
        input_transport_idle_wire <= input_idle;
        transport_idle_wire <= output_idle;
    endmethod

    interface scheduler_requests = genWith(scheduler_request_port);

    method Bool offchip_read_credit_wanted();
        return rg_oc_rd_want[0];
    endmethod
    method Bool offchip_write_credit_wanted();
        return rg_oc_wr_want[0];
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

    interface PMUSpillEndpoint spill_port;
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
            method Action offchip_read_credit_grant(Bool g); noAction; endmethod
            method Action offchip_write_credit_grant(Bool g); noAction; endmethod
            method Bool has_remote_output() = pmu1.has_remote_output();
            method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(NUM_DIRS) cross_dirs) = pmu1.set_spill_origin(x, y, cross_dirs);
`ifdef USE_CACHE_MEMORY
            interface toL2 = pmu1.toL2;
`endif
            method Bool all_outputs_end_token_dequeued() = spill_completion;
    endinterface

    interface memory_requests = toGet(memory_request_queue);
    interface memory_responses = io1.response;
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
endmodule
