package Reconfigurable_EGRESS;

// Lean cross-chip *egress* node. It is a schedulable resource (so a source can target it via
// the normal handshake), but physically it is far smaller than a PMU: a single meta node
// forwards received data straight to its configured target. Placed on a chip's border ring,
// its target is the ingress passthrough bufferize on the neighbor chip, so its output simply
// drains onto the credit-less cross-chip link. No PMU storage, no neighbor mesh, no off-chip.
//
// It deliberately implements the SAME interface as Reconfigurable_PMU_3META_COMPUTE so it can
// share the existing PMU scheduler pool without any new scheduler/compute-type infrastructure.
// It parses the same ReconfigurablePMU_3META_COMPUTE_Config, using only `targets`/`id` and the
// mu1 meta config; pmu1/mu2/mu3/cu1 are ignored. All PMU-specific interfaces (bfs_*, neighbor,
// NoC, off-chip credit) are tied off since a forwarder never uses them.

import Types::*; import Parameters::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import Configs::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import ConfigReg::*;
import Connectable::*;
import CommitToFIFO_DataPTarget::*;
import PMUTypes::*;
import GetPut::*;

`include "DebugFlags.bsv"

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

// Dummy Get/Put for the unused PMU-storage interfaces (never fire / discard).
function Get#(t) dummyGet() = interface Get;
        method ActionValue#(t) get() if (False); return ?; endmethod
    endinterface;
function Put#(t) dummyPut() = interface Put;
        method Action put(t x); endmethod
    endinterface;

(* synthesize *)
module mkReconfigurableEgressForwarder#(
        Location location,
        Location neighbor_location,
        Bit#(4) neighbor_flags_bits
    ) (ReconfigurablePMU_3META_COMPUTE);

    // Single-stage internal pipeline: [0] -> meta -> [1] (= output_fifo).
    Vector#(2, Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    // Data from interconnect: frominterconnect_fifof -> input_fifos -> input_adapter -> internal_fifos[0]
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) filtered_port0_fifo <- mkPipelineFIFOF;

    function mkHandshakeTest(Integer i) = actionvalue
        let src = (i == 0) ? filtered_port0_fifo : frominterconnect_fifof[i].fifof;
        let x <- mkInputHandshake(src, input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    let output_fifo = internal_fifos[1];
    // Static-forward output: no readiness handshake. Each port drains its meta-node
    // output straight to the interconnect, addressed to the configured target's static
    // physical location (the fixed ingress on the neighbor chip). No scheduler request,
    // no waiting on a response -- that response would otherwise be head-of-line blocked
    // behind the very data it is meant to unblock, deadlocking the cross-chip stream.
    Vector#(NUM_PORTS, FIFOF#(DataWithPTarget)) out_ptarget <- replicateM(mkPipelineFIFOF);
    // Deferred dequeue so the SendCommit `ack` method stays always-ready (it only pulses).
    Vector#(NUM_PORTS, PulseWire) out_ack_pulse <- replicateM(mkPulseWireOR);

    // Inert output handshakes: NOT used for data forwarding (that goes through the static
    // path above). They exist solely to provide the `public_output_handshakes` interface,
    // whose `put_response` is called by all four per-port fabric bridges -- the synthesized
    // mkOutputHandshake supports that multi-caller port, an inline stub does not. They are
    // never fed data (rcv.datain is never called), so they stay Idle and issue no requests.
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Configuration state
    Reg#(Vector#(NUM_PORTS, Maybe#(TargetLoc))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    FIFOF#(Bool) done_fifo <- mkFIFOF;
    Reg#(Bool) done_sent <- mkReg(True);
    // True once the current config's stream end token has been acked off the static-forward
    // path. mu1.all_outputs_end_token_dequeued() vacuously succeeds with Invalid mu1 config.
    Reg#(Bool) rg_stream_end_token_acked <- mkReg(True);
    Vector#(NUM_PORTS, Reg#(Bool)) out_enqueued_is_end <- replicateM(mkReg(False));

    Reg#(Vector#(MaxReconfigFragments, Bit#(ReconfigFragmentBits))) reasm_vec <- mkReg(replicate(0));
    Reg#(UInt#(8)) frags_received <- mkReg(0);
    Reg#(UInt#(8)) frags_expected <- mkReg(0);
    PulseWire reconfig_applied_pulse <- mkPulseWire;

    // Single meta node forwards data through: internal_fifos[0] -> internal_fifos[1].
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[0], internal_fifos[1], id, 1);

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;

    // Static (handshake-free) output: present the port's DataWithPTarget straight to the fabric.
    function SendCommit#(DataWithPTarget) mkStaticSend(Integer i);
        return interface SendCommit;
            method DataWithPTarget dataout() if (out_ptarget[i].notEmpty);
                return out_ptarget[i].first;
            endmethod
            method Action ack();
                if (out_ptarget[i].notEmpty) out_ack_pulse[i].send();
            endmethod
        endinterface;
    endfunction

    rule do_out_deq;
        Bool saw_end_ack = False;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (out_ack_pulse[i]) begin
                if (out_enqueued_is_end[i])
                    saw_end_ack = True;
                out_enqueued_is_end[i] <= False;
                out_ptarget[i].deq;
            end
        end
        if (saw_end_ack)
            rg_stream_end_token_acked <= True;
    endrule

    function Bool egress_forward_path_empty();
        function Bool port_empty(Integer i);
            return !internal_fifos[0][i].notEmpty && !internal_fifos[1][i].notEmpty
                && !output_fifo[i].notEmpty && !out_ptarget[i].notEmpty;
        endfunction
        Bool empty = True;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
            empty = empty && port_empty(i);
        return empty;
    endfunction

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

    rule detect_done if (configured && !done_sent
        && rg_stream_end_token_acked
        && egress_forward_path_empty());
        done_fifo.enq(True);
        done_sent <= True;
    endrule

    function Bool is_configuration(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Reconfig_Fragment ._: return True;
            default: return False;
        endcase
    endfunction

    (* preempts = "intercept_config_port0, static_forward" *)
    rule intercept_config_port0 (is_configuration(frominterconnect_fifof[0].fifof.first));
        let raw = frominterconnect_fifof[0].fifof.first;
        frominterconnect_fifof[0].fifof.deq;
        ChannelMessage cm = unpack(raw);

        Vector#(MaxReconfigFragments, Bit#(ReconfigFragmentBits)) next_vec = reasm_vec;
        UInt#(8) next_received = frags_received;
        UInt#(8) next_expected = frags_expected;
        Bool do_apply = False;

        if (cm.body matches tagged Tag_Reconfig_Fragment .frag) begin
            Bool idx_ok = frag.idx < fromInteger(valueOf(MaxReconfigFragments));
            let restart = idx_ok && (frag.idx == 0);
            next_vec = restart ? replicate(0) : reasm_vec;
            if (idx_ok)
                next_vec[frag.idx] = frag.payload;
            next_received = !idx_ok ? frags_received :
                            restart ? 1 : (frags_received + 1);
            next_expected = !idx_ok ? frags_expected :
                            restart ? frag.total : frags_expected;
            Bool apply_now_frag = idx_ok && (next_received == next_expected) && (next_expected != 0);
            if (apply_now_frag) begin
                do_apply = True;
                Reconfigurable_Any_Config any_cfg = unpack(truncate(pack(next_vec)));
                if (any_cfg matches tagged Tag_PMU_3META_COMPUTE .cfg) begin
                    targets <= cfg.targets;
                    let new_id = GlobalPortID { sid: cfg.id, pid: 0 };
                    id <= tagged Valid new_id;
                    mu1.set_new_config(cfg.mu1, new_id.sid);
                    // No output handshake: the egress forwards statically to targets[].location.
                    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                        input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
                    reconfiguring.send();
                    configured <= True;
                    done_sent <= False;
                    rg_stream_end_token_acked <= False;
                    reconfig_applied_pulse.send();
                end
            end
        end

        reasm_vec      <= next_vec;
        frags_received <= do_apply ? 0 : next_received;
        frags_expected <= do_apply ? 0 : next_expected;
    endrule

    rule forward_port_0 (!is_configuration(frominterconnect_fifof[0].fifof.first) && !reconfiguring);
        let raw = frominterconnect_fifof[0].fifof.first;
        frominterconnect_fifof[0].fifof.deq;
        filtered_port0_fifo.enq(raw);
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

    // Handshake-free forwarding: convert each pipeline output (Tag_Inner) back to Tag_Data
    // re-addressed to the target's stream id, and enqueue it toward the target's STATIC
    // location. Ports with no target (or stale/mismatched messages) are drained.
    rule static_forward if (!reconfiguring && isValid(id));
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_fifo[i].notEmpty) begin
                if (targets[i] matches tagged Valid .tgt &&& out_ptarget[i].notFull) begin
                    ChannelMessage out_cm = unpack(output_fifo[i].first);
                    if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid) begin
                        let element = pack(ChannelMessage { body: tagged Tag_Data tuple4(tpl_1(data), tpl_2(data), tpl_3(data), tpl_4(data)), id: tgt.gpid });
                        out_ptarget[i].enq(DataWithPTarget { data: element, x: tgt.location.x, y: tgt.location.y });
                        out_enqueued_is_end[i] <= channel_message_inner_stream_end(out_cm);
                        output_fifo[i].deq;
                    end else begin
                        output_fifo[i].deq; // drop stale / wrong-sid message
                    end
                end else if (!isValid(targets[i])) begin
                    output_fifo[i].deq; // no downstream consumer
                end
            end
        end
    endrule

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = genWith(mkStaticSend);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);

    // Tie-offs: a forwarder has no neighbor mesh, BFS, NoC, or off-chip storage.
    interface RecvCommit neighbor_in;
        method Action datain(ChannelMessageBits data); endmethod
        method Bool accept() = False;
    endinterface
    interface SendCommit neighbor_out;
        method DataWithPTarget dataout() if (False) = ?;
        method Action ack(); endmethod
    endinterface

    interface bfs_out_req_space = replicate(dummyGet());
    interface bfs_out_rsp_space = replicate(dummyGet());
    interface bfs_out_dealloc   = replicate(dummyGet());
    interface bfs_out_upd       = replicate(dummyGet());
    interface bfs_out_req_data  = replicate(dummyGet());
    interface bfs_in_req_space = replicate(dummyPut());
    interface bfs_in_rsp_space = replicate(dummyPut());
    interface bfs_in_dealloc   = replicate(dummyPut());
    interface bfs_in_upd       = replicate(dummyPut());
    interface bfs_in_req_data  = replicate(dummyPut());
    interface bfs_noc_out = dummyGet();
    interface bfs_noc_in  = dummyPut();

    interface done = done_fifo;

    method Action print_pmu_stats(); endmethod
    method Bool offchip_read_credit_wanted() = False;
    method Bool offchip_write_credit_wanted() = False;
    method Action offchip_read_credit_grant(Bool g); endmethod
    method Action offchip_write_credit_grant(Bool g); endmethod
    method Bool reconfig_applied() = reconfig_applied_pulse;
endmodule
endpackage
