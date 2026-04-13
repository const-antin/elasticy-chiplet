package SynthGroupShell;

// Generic group shell with all internal functional units stripped out
// and no inter-stage pipeline FIFOs (those are in each unit's synth wrapper).
//
// This shell is the same for ALL group types (PMU_3META_COMPUTE, MATMUL,
// COMPUTE_DIRECT, META_CHAIN_3, IO_3META) — the config interception
// extracts id + targets generically from any AnyGroupConfig variant.
//
//   area(full group) ≈ area(shell) + Σ area(units)

import Types::*; import Parameters::*;
import Vector::*;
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
import GetPut::*;

`include "DebugFlags.bsv"

function ChannelMessage as_channel_message(ChannelMessageBits data);
    return unpack(data);
endfunction

function Vector#(NUM_PORTS, Maybe#(GlobalPortID)) getTargets(Reconfigurable_Any_Config cfg);
    case (cfg) matches
        tagged Tag_IO_3META .c:            return c.targets;
        tagged Tag_META_CHAIN_3 .c:        return c.targets;
        tagged Tag_PMU_3META_COMPUTE .c:   return c.targets;
        tagged Tag_MATMUL_0PRE_0POST .c:   return c.targets;
        tagged Tag_COMPUTE_DIRECT .c:      return c.targets;
    endcase
endfunction

interface GetPortResponse;
    method ActionValue#(ResponseChannel) get_port_response();
    method Bool has_port_response();
endinterface

interface PublicOutputHandshake;
    method Action put_response(ResponseChannel response);
    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();
endinterface

interface SynthGroupShell_IFC;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
    interface FIFOF#(Bool) done;
endinterface

(* synthesize *)
module mkSynthGroupShell#(Location location) (SynthGroupShell_IFC);

    // ================================================================
    // IO Interfaces
    // ================================================================
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits))
        frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))
        input_fifos <- replicateM(mkPipelineFIFOF);

    FIFOF#(ChannelMessageBits) filtered_port0_fifo <- mkPipelineFIFOF;

    function mkHandshakeTest(Integer i) = actionvalue
        let src = (i == 0) ? filtered_port0_fifo : frominterconnect_fifof[i].fifof;
        let x <- mkInputHandshake(src, input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))
        output_fifos <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, OutputHandshake_IFC)
        output_handshakes <- replicateM(mkOutputHandshake(location));

    // ================================================================
    // Configuration State
    // ================================================================
    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    FIFOF#(Bool) done_fifo <- mkFIFOF;
    Reg#(Bool) done_sent <- mkReg(True);

    // ================================================================
    // Helper functions
    // ================================================================
    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;

    function PublicOutputHandshake get_public_output_handshake(OutputHandshake_IFC x) =
        interface PublicOutputHandshake;
            method Action put_response(ResponseChannel response) = x.put_response(response);
            method ActionValue#(RequestChannel) get_next_request_to_scheduler() =
                x.get_next_request_to_scheduler();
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

    // ================================================================
    // Done detection
    // ================================================================
    Reg#(Bit#(32)) dbg_done_ctr <- mkReg(0);

    rule dbg_done_status if (configured && !done_sent);
        dbg_done_ctr <= dbg_done_ctr + 1;
    endrule

    rule detect_done if (configured && !done_sent);
        done_fifo.enq(True);
        done_sent <= True;
    endrule

    // ================================================================
    // Configuration interception — generic across all group types.
    // Every config variant has .id and .targets; we use getStreamID
    // and getTargets to extract them without knowing the specific tag.
    // ================================================================
    function Bool is_configuration(ChannelMessageBits raw);
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Reconfigurable_Any_Config ._: return True;
            default: return False;
        endcase
    endfunction

    (* preempts = "intercept_config_port0, (attach_out, accept_deq)" *)
    rule intercept_config_port0 (is_configuration(frominterconnect_fifof[0].fifof.first));
        let raw = frominterconnect_fifof[0].fifof.first;
        frominterconnect_fifof[0].fifof.deq;
        ChannelMessage cm = unpack(raw);
        if (cm.body matches tagged Tag_Reconfigurable_Any_Config .cfg_bits) begin
            Reconfigurable_Any_Config any_cfg = unpack(cfg_bits);
            let cfg_targets = getTargets(any_cfg);
            let cfg_sid     = getStreamID(any_cfg);
            targets <= cfg_targets;
            let new_id = GlobalPortID { sid: cfg_sid, pid: 0 };
            id <= tagged Valid new_id;
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                output_handshakes[i].reconfigure(cfg_targets[i]);
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1)
                input_handshakes[i].reconfigure(GlobalPortID { sid: cfg_sid, pid: fromInteger(i) });
            reconfiguring.send();
            configured <= True;
            done_sent <= False;
        end
    endrule

    // ================================================================
    // Data routing rules
    // ================================================================
    rule forward_port_0 (!is_configuration(frominterconnect_fifof[0].fifof.first) && !reconfiguring);
        let raw = frominterconnect_fifof[0].fifof.first;
        frominterconnect_fifof[0].fifof.deq;
        filtered_port0_fifo.enq(raw);
    endrule

    rule forward if (!reconfiguring);
        if (configured) begin
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
                if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), 1, tpl_3(d)), id: cm.id, ctr: cm.ctr });
                    end
                    output_fifos[i].enq(enq_msg);
                    input_fifos[i].deq;
                end
            end
        end
    endrule

    rule attach_out if (!reconfiguring && isValid(id));
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_fifos[i].notEmpty &&& targets[i] matches tagged Valid .tgt) begin
                ChannelMessage out_cm = unpack(output_fifos[i].first);
                if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid &&& tpl_3(data) == 1) begin
                    let element = pack(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(data), tpl_2(data), tpl_4(data)), id: tgt, ctr: out_cm.ctr });
                    output_handshakes[i].rcv.datain(element);
                end
            end
        end
    endrule

    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_handshakes[i].rcv.accept()) begin
                if (output_fifos[i].notEmpty)
                    output_fifos[i].deq;
            end else if (!isValid(targets[i]) && output_fifos[i].notEmpty) begin
                output_fifos[i].deq;
            end else if (output_fifos[i].notEmpty &&& isValid(id)) begin
                ChannelMessage out_cm = unpack(output_fifos[i].first);
                case (out_cm.body) matches
                    tagged Tag_Inner .data:
                        if (out_cm.id.sid != id.Valid.sid || tpl_3(data) != 1)
                            output_fifos[i].deq;
                    default: output_fifos[i].deq;
                endcase
            end
        end
    endrule

    // ================================================================
    // Interface wiring
    // ================================================================
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);
    interface done = done_fifo;

endmodule

endpackage
