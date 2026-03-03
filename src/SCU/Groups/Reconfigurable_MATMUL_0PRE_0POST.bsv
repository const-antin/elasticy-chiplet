package Reconfigurable_MATMUL_0PRE_0POST;

import Types::*; import ActivityTypes::*; import Parameters::*; import ALU::*;
import Vector::*; import List::*;
import ReconfigurableScalarUnit::*;
import ReconfigurableMatmulUnit::*;
import Configs::*; import OutputUnit::*;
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
// State typedef moved to Reconfigurable_Any.bsv

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST
`define DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(args) if (False) $display args
`endif

typedef 2 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface GetPortResponse;
    method ActionValue#(ResponseChannel) get_port_response();
    method Bool has_port_response();
endinterface

interface PublicOutputHandshake;
    method Action put_response(ResponseChannel response);
    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();
endinterface 

interface ReconfigurableMATMUL_0PRE_0POST;
    method ActionValue#(Bit#(NUM_PORTS)) reconfigure_me(ReconfigurableMATMUL_0PRE_0POST_Config new_config, Bit#(NUM_PORTS) blocked);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(DataWithPTarget))) sends_maybe;
    method NodeState get_activity();
    interface Vector#(NUM_PORTS, FIFOF#(StreamID)) unblock_token_out_fifo;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;

    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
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

(* synthesize *)
module mkReconfigurableMATMUL_0PRE_0POST#(Location location) (ReconfigurableMATMUL_0PRE_0POST);

    /****** Internal Pipeline ******/
    // Data in internal pipeline
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));


    /****** IO Interfaces ******/
    // Data from interconnect: frominterconnect_fifof -> input_fifos -> input_adapter -> internal_fifos
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessageBits)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessageBits);
    // This data is then put into the input_fifos
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) input_fifos <- replicateM(mkPipelineFIFOF);

    // Input adaptation for opening and closing channels:
    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(frominterconnect_fifof[i].fifof, input_fifos[i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[2];
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- replicateM(mkOutputUnit);
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Unblock token output
    Vector#(NUM_PORTS, FIFOF#(StreamID)) unblock_token_out_fifof <- replicateM(mkPipelineFIFOF);
    
    /****** Configuration State ******/
    // Configuration State
    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(Tuple2#(ChannelMessageBits, Bool))) pending_config_msg <- mkReg(tagged Invalid);    
    Reg#(Maybe#(ChannelMessageBits)) upcoming_configuration <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) draining <- mkConfigReg(False);
    Reg#(UInt#(TLog#(TAdd#(NUM_STAGES, 1)))) drain_counter <- mkConfigReg(0);

    /****** Activity State ******/
    Reg#(NodeState) activity <- mkReg(tagged Tag_Idle);
    Wire#(Bit#(NUM_PORTS)) blocked_wire <- mkDWire(0);

    /****** Internal Units ******/
    // Stages (always instantiated)
    ALU matmul_alu <- mkALU;
    function Tile fake_product(Tile a, Tile b) = matmul_alu.compute_binary(a, b, ID);
    ALU matmul_acc <- mkALU;
    function Tile fake_accumulate(Tile partial, Tile incoming) = matmul_acc.compute_binary(partial, incoming, ID);
    let mmu1 <- mkReconfigurableMatmulUnit(fake_product, fake_accumulate, internal_fifos[0], internal_fifos[1], id, 0);
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[1], internal_fifos[2], id, 1);
    PulseWire dequeueing_any <- mkPulseWireOR;
    

    function isFull(OutputUnit_IFC c) = c.blocked();
    Bit#(NUM_PORTS) blocked_units = pack(map(isFull, output_units));
    
    /****** Unblock Token Output Management ******/
    // If an unblock token from a prior node arrives, enqueue it so the scheduler knows to unblock this node.
    rule enq_unblock_token;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (input_handshakes[i].unblock_token_out.notEmpty &&& unblock_token_out_fifof[i].notFull) begin
                let unblock_token = input_handshakes[i].unblock_token_out.first();
                input_handshakes[i].unblock_token_out.deq;
                unblock_token_out_fifof[i].enq(unblock_token);
            end
        end 
    endrule 

    /****** Activity State Management ******/
    (* no_implicit_conditions *)
    rule get_blocked;
        blocked_wire <= blocked_units;
    endrule     

    (* no_implicit_conditions *)
    rule set_activity;
        let loading_configuration = !configured &&& isValid(id) || draining;
        let active = mmu1.active() || cu1.active() || dequeueing_any || loading_configuration;
        NodeState r = active ? tagged Tag_Active : (blocked_wire != 0 ? tagged Tag_Blocked blocked_wire : tagged Tag_Idle);
        `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("Setting activity to ", r));
        activity <= r;
    endrule 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function SendCommit#(Maybe#(DataWithPTarget)) get_send_maybe(OutputHandshake_IFC x) = x.snd_maybe;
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

    // rule disp_configuration_fifo_first;
    //     $display("First in configuration fifo: ", fshow(configuration_send_fifos[0].first));
    // endrule 

    function Bool do_and(Bool a, Bool b);
        return a && b;
    endfunction

    // The unit is ready for new data if either (a) all previous data that has been sent into the preemption buffer has arrived (indicated by tag_divider)
    // at the input buffer, or when Tag_Data for the unit from the preemption buffer has arrived (then all internal state has also arrived already).
    function Bool is_ready_for_new_data(Tuple2#(InputHandshake_IFC, RecvCommitToFIFOF#(ChannelMessageBits)) x); 
        let input_hs = tpl_1(x);
        let from_ic = tpl_2(x);
        let a = input_hs.ready_for_new_data();
        let b = False;

        // If data for this unit is already there, this means that all Tag_Inner has been sent already and a divider is still incoming.
        // In this case, we can also apply the state change.
        if (from_ic.fifof.notEmpty &&& 
            as_channel_message(from_ic.fifof.first).body matches tagged Tag_Data .data &&& 
            isValid(id) &&& 
            as_channel_message(from_ic.fifof.first).id.sid == id.Valid.sid) begin 
            b = True;
        end 
        return a || b;
    endfunction 

    let all_ready_for_new_data = configured || fold(do_and, map(is_ready_for_new_data, zip(input_handshakes, frominterconnect_fifof)));

    // Input adaptation (non-state messages)
    (* preempts = "apply_state, forward" *)
    rule apply_state if (!reconfiguring &&& all_ready_for_new_data && !configured && !draining);
        if (isValid(upcoming_configuration) &&& as_channel_message(upcoming_configuration.Valid).body matches tagged Tag_State .st &&& st matches tagged Tag_MATMUL_0PRE_0POST .mm_cfg) begin
            `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("Setting state from prior configuration"));
            mmu1.set_state(mm_cfg.mmu1);
            cu1.set_state(mm_cfg.cu1);
            upcoming_configuration <= tagged Invalid;
            draining <= True;
            drain_counter <= fromInteger(valueOf(NUM_STAGES));
        end else if (!isValid(upcoming_configuration)) begin
            `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("Setting default config"));
            mmu1.set_default_config();
            cu1.set_default_config();
            draining <= True;
            drain_counter <= fromInteger(valueOf(NUM_STAGES));
        end
    endrule

    (* no_implicit_conditions *)
    rule drain_pipeline if (draining && !configured && !reconfiguring);
        if (drain_counter > 0)
            drain_counter <= drain_counter - 1;
        else begin
            configured <= True;
            draining <= False;
        end
    endrule

    rule forward if (!reconfiguring);
        if (configured) begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    let raw_msg = input_fifos[i].first;
                    let cm = as_channel_message(raw_msg);
                    ChannelMessageBits enq_msg = raw_msg;
                    if (cm.body matches tagged Tag_Data .d &&& isValid(id) &&& cm.id.sid == id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        enq_msg = pack(ChannelMessage { body: tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), 0, tpl_3(d)), id: cm.id, ctr: cm.ctr });
                    end
                    internal_fifos[0][i].enq(enq_msg);
                    input_fifos[i].deq;
                end 
            end
        end else begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (input_fifos[i].notEmpty &&& internal_fifos[0][i].notFull) begin
                    if (i == 0 &&& as_channel_message(input_fifos[0].first).body matches tagged Tag_State .st) begin 
                        `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("Using Tag_State message to configure"));
                        input_fifos[0].deq;
                        upcoming_configuration <= tagged Valid input_fifos[0].first;
                    end else if (as_channel_message(input_fifos[i].first).body matches tagged Tag_Data .d &&& isValid(id) &&& as_channel_message(input_fifos[i].first).id.sid == id.Valid.sid) begin 
                        `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("Waiting with forwarding data because dividers have not all arrived yet"));
                    end else begin
                        `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("Forwarding data from interconnect into input_fifo: ", fshow(input_fifos[i].first)));
                        internal_fifos[0][i].enq(unpack(input_fifos[i].first));
                        input_fifos[i].deq;
                    end 
                end 
            end
        end 
    endrule
    
    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            Tuple2#(ChannelMessageBits, Bool) element = ?;

            if (i == 0 && isValid(pending_config_msg)) begin 
                output_units[i].recv.datain(pending_config_msg.Valid);
            end else if (output_fifo[i].notEmpty) begin 
                ChannelMessage out_cm = unpack(output_fifo[i].first);
                if (out_cm.body matches tagged Tag_Divider) begin 
                    element = tuple2(output_fifo[i].first, True);
                end else if (out_cm.id.sid != id.Valid.sid) begin 
                    element = tuple2(output_fifo[i].first, True);
                end else if (out_cm.body matches tagged Tag_Inner .data &&& out_cm.id.sid == id.Valid.sid &&& tpl_3(data) == fromInteger(valueOf(NUM_STAGES))) begin 
                    element = tuple2(pack(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(data), tpl_2(data), tpl_4(data)), id: targets[i].Valid, ctr: out_cm.ctr }), False);
                end else begin 
                    element = tuple2(output_fifo[i].first, True);
                end 
                output_units[i].recv.datain(element);
            end 
        end
    endrule 

    // Drop messages once the output unit has acknowledged them (its recv.accept
    // goes high in the same cycle that send.ack is called downstream).
    rule accept_deq;
        Bool dequeued_any = False;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_units[i].recv.accept()) begin
                dequeued_any = True;
                if (i == 0 && isValid(pending_config_msg)) begin
                    pending_config_msg <= tagged Invalid;
                end else begin
                    if (output_fifo[i].notEmpty) begin
                        output_fifo[i].deq;
                    end else begin
                        `DEBUG_RECONFIGURABLE_MATMUL_0PRE_0POST_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
                        // $fatal(-1);
                    end
                end
            end
        end
        if (dequeued_any) begin
            dequeueing_any.send();
        end
    endrule

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        mkConnection(output_units[i].send, output_handshakes[i].rcv);
    end

    // rule display_can_reconfigure;
    //     $display("Can reconfigure: ", !isValid(pending_config_msg) &&& !isValid(upcoming_configuration));
    //     $display("Pending config msg: ", fshow(pending_config_msg));
    //     $display("Upcoming configuration: ", fshow(upcoming_configuration));
    // endrule

    method ActionValue#(Bit#(NUM_PORTS)) reconfigure_me(ReconfigurableMATMUL_0PRE_0POST_Config incoming_config, Bit#(NUM_PORTS) blocked) if (!isValid(pending_config_msg) &&& !isValid(upcoming_configuration));
        targets <= incoming_config.targets;
        let new_id = GlobalPortID { sid: incoming_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_mmu1 <- mmu1.set_new_config(incoming_config.mmu1);
        let s_cu1 <- cu1.set_new_config(incoming_config.cu1);
        let st = ReconfigurableMATMUL_0PRE_0POST_State {
            mmu1: s_mmu1, cu1: s_cu1
        };
        if (id matches tagged Valid .id) begin 
            let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_MATMUL_0PRE_0POST st, id: id, ctr: 0 };
            pending_config_msg <= tagged Valid tuple2(pack(cfg_msg), True);
        end

        Vector#(NUM_PORTS, Bool) blocked_units = replicate(False);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            let not_blocked <- output_units[i].reconfigure(new_id.sid, incoming_config.targets[i], blocked[i]);
            blocked_units[i] = !not_blocked;
            output_handshakes[i].reconfigure(incoming_config.targets[i]);
        end

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            input_handshakes[i].reconfigure(GlobalPortID { sid: new_id.sid, pid: fromInteger(i) });
        end

        reconfiguring.send();
        configured <= False;
        draining <= False;
        drain_counter <= 0;
        return pack(blocked_units);
    endmethod 

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface sends_maybe = map(get_send_maybe, output_handshakes);
    interface unblock_token_out_fifo = unblock_token_out_fifof;
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);

    method NodeState get_activity() = activity;
endmodule

endpackage