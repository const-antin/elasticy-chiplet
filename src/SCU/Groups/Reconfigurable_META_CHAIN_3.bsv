package Reconfigurable_META_CHAIN_3;

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import Configs::*; import OutputUnit::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import StmtFSM::*;
import HandshakeTypes::*;
import HandshakeInput::*;
import Connectable::*;
import GetPut::*;
import HandshakeOutput::*;

typedef 3 NUM_STAGES;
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

interface ReconfigurableMETA_CHAIN_3;
    method ActionValue#(Bit#(NUM_PORTS)) reconfigure_me(ReconfigurableMETA_CHAIN_3_Config new_config, Bit#(NUM_PORTS) blocked);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    method NodeState get_activity();
    interface Vector#(NUM_PORTS, SendCommit#(StreamID)) unblock_token_out;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;

    interface Vector#(NUM_PORTS, PublicOutputHandshake) public_output_handshakes;
endinterface 

(* synthesize *)
module mkReconfigurableMETA_CHAIN_3#(Location location) (ReconfigurableMETA_CHAIN_3);

    /****** Internal Pipeline ******/
    // Data in internal pipeline
    Vector#(TAdd#(NUM_STAGES, 1), Vector#(NUM_PORTS, FIFOF#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));


    /****** IO Interfaces ******/
    // Data from interconnect: frominterconnect_fifof -> input_fifos -> input_adapter -> internal_fifos
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    // This data is then put into the input_fifos
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);

    // Input adaptation for opening and closing channels:
    function mkHandshakeTest(Integer i) = actionvalue
        let x <- mkInputHandshake(input_fifos[i], internal_fifos[0][i], location);
        return x;
    endactionvalue;
    Vector#(NUM_PORTS, InputHandshake_IFC) input_handshakes <- genWithM(mkHandshakeTest);

    // Data into output: output_fifo -> output_units -> output_handshakes
    let output_fifo = internal_fifos[3];
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- replicateM(mkOutputUnit);
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Unblock token output
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);
    
    /****** Configuration State ******/
    // Configuration State
    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(Tuple2#(ChannelMessage, Bool))) pending_config_msg <- mkReg(tagged Invalid);    
    Reg#(Maybe#(ChannelMessage)) upcoming_configuration <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkReg(False);

    /****** Activity State ******/
    Reg#(NodeState) activity <- mkReg(tagged Tag_Idle);
    Wire#(Bit#(NUM_PORTS)) blocked_wire <- mkDWire(0);

    /****** Internal Units ******/
    // Stages (always instantiated)
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[0], internal_fifos[1], id, 0);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);

    function isActive(OutputUnit_IFC c) = c.active();
    PulseWire dequeueing_any <- mkPulseWireOR;
    let active = mu1.active || mu2.active || mu3.active || dequeueing_any;

    function isFull(OutputUnit_IFC c) = c.blocked();
    Bit#(NUM_PORTS) blocked_units = pack(map(isFull, output_units));
    
    /****** Unblock Token Output Management ******/
    // If an unblock token from a prior node arrives, enqueue it so the scheduler knows to unblock this node.
    rule enq_unblock_token;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (input_handshakes[i].unblock_token_out.notEmpty &&& unblock_token_out_fifof[i].fifof.notFull) begin
                let unblock_token = input_handshakes[i].unblock_token_out.first();
                input_handshakes[i].unblock_token_out.deq;
                unblock_token_out_fifof[i].fifof.enq(unblock_token);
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
        NodeState r = active ? tagged Tag_Active : (blocked_wire != 0 ? tagged Tag_Blocked blocked_wire : tagged Tag_Idle);
        $display("Setting activity to ", fshow(r));
        activity <= r;
    endrule 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(DataWithPTarget) get_send(OutputHandshake_IFC x) = x.snd;
    function SendCommit#(StreamID) get_unblock_token_out(FIFOFToSendCommit#(StreamID) x) = x.send;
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

    // rule status;
    //     $display("Meta Chain Status");
    //     $display("Current id: ", fshow(id));
    //     // $display("Element in Configuration fifo: ", fshow(configuration_send_fifos[0].first));
    //     $display("Can enqueue to configuration fifo: ", fshow(configuration_send_fifos[0].notFull));
    //     $display("Upcoming configuration: ", fshow(upcoming_configuration));
    //     $display("Configured: ", fshow(configured));
    //     $display("Input at [0]: ", fshow(frominterconnect_fifof[0].fifof.first));
    //     $display("Input at [1]: ", fshow(frominterconnect_fifof[1].fifof.first));
    //     $display("Input at [2]: ", fshow(frominterconnect_fifof[2].fifof.first));
    //     $display("Input at [3]: ", fshow(frominterconnect_fifof[3].fifof.first));
    // endrule 

    // rule disp_configuration_fifo_first;
    //     $display("First in configuration fifo: ", fshow(configuration_send_fifos[0].first));
    // endrule 

    function Bool do_and(Bool a, Bool b);
        return a && b;
    endfunction

    // The unit is ready for new data if either (a) all previous data that has been sent into the preemption buffer has arrived (indicated by tag_divider)
    // at the input buffer, or when Tag_Data for the unit from the preemption buffer has arrived (then all internal state has also arrived already).
    function Bool is_ready_for_new_data(Tuple2#(InputHandshake_IFC, RecvCommitToFIFOF#(ChannelMessage)) x); 
        let input_hs = tpl_1(x);
        let from_ic = tpl_2(x);
        let a = input_hs.ready_for_new_data();
        let b = False;

        // If data for this unit is already there, this means that all Tag_Inner has been sent already and a divider is still incoming.
        // In this case, we can also apply the state change.
        if (from_ic.fifof.notEmpty &&& 
            from_ic.fifof.first.body matches tagged Tag_Data .data &&& 
            isValid(id) &&& 
            from_ic.fifof.first.id.sid == id.Valid.sid) begin 
            b = True;
        end 
        return a || b;
    endfunction 

    let all_ready_for_new_data = configured || fold(do_and, map(is_ready_for_new_data, zip(input_handshakes, frominterconnect_fifof)));

    // Input adaptation (non-state messages)
    (* preempts = "apply_state, forward" *)
    rule apply_state if (!reconfiguring &&& all_ready_for_new_data && !configured);
        if (isValid(upcoming_configuration) &&& upcoming_configuration.Valid.body matches tagged Tag_State .st &&& st matches tagged Tag_META_CHAIN_3 .mc_cfg) begin
            $display("Setting state from prior configuration");
            mu1.set_state(mc_cfg.mu1);
            mu2.set_state(mc_cfg.mu2);
            mu3.set_state(mc_cfg.mu3);
            upcoming_configuration <= tagged Invalid;
            configured <= True;
        end else if (!isValid(upcoming_configuration)) begin
            $display("Setting default config");
            mu1.set_default_config();
            mu2.set_default_config();
            mu3.set_default_config();
            configured <= True;
        end
    endrule

    rule forward if (!reconfiguring);
        if (configured) begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (frominterconnect_fifof[i].fifof.notEmpty &&& input_fifos[i].notFull) begin
                    let msg = frominterconnect_fifof[i].fifof.first;
                    if (msg.body matches tagged Tag_Data .d &&& isValid(id) &&& msg.id.sid == id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        msg.body = tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), 0, tpl_3(d));
                    end
                    input_fifos[i].enq(msg);
                    frominterconnect_fifof[i].fifof.deq;
                end 
            end
        end else begin 
            for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
                if (frominterconnect_fifof[i].fifof.notEmpty &&& input_fifos[i].notFull) begin
                    if (i == 0 &&& frominterconnect_fifof[0].fifof.first.body matches tagged Tag_State .st) begin 
                        $display("Using Tag_State message to configure");
                        frominterconnect_fifof[0].fifof.deq;
                        upcoming_configuration <= tagged Valid frominterconnect_fifof[0].fifof.first;
                    end else if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Data .d &&& isValid(id) &&& frominterconnect_fifof[i].fifof.first.id.sid == id.Valid.sid) begin 
                        $display("Waiting with forwarding data because dividers have not all arrived yet");
                    end else begin
                        $display("Forwarding data from interconnect into input_fifo: ", fshow(frominterconnect_fifof[i].fifof.first));
                        input_fifos[i].enq(frominterconnect_fifof[i].fifof.first);
                        frominterconnect_fifof[i].fifof.deq;
                    end 
                end 
            end
        end 
    endrule
    
    // Ensure block tokens have priority over regular data messages
    rule attach_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            Tuple2#(ChannelMessage, Bool) element = ?;

            if (i == 0 && isValid(pending_config_msg)) begin 
                output_units[i].recv.datain(pending_config_msg.Valid);
            end else if (output_fifo[i].notEmpty) begin 
                if (output_fifo[i].first.body matches tagged Tag_Divider) begin 
                    element = tuple2(output_fifo[i].first, True);
                end else if (output_fifo[i].first.id.sid != id.Valid.sid) begin 
                    element = tuple2(output_fifo[i].first, True);
                end else if (output_fifo[i].first.body matches tagged Tag_Inner .data &&& output_fifo[i].first.id.sid == id.Valid.sid &&& tpl_3(data) == fromInteger(valueOf(NUM_STAGES))) begin 
                    element = tuple2(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(data), tpl_2(data), tpl_4(data)), id: targets[i].Valid }, False);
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
                        $display("FATAL: Output fifo is empty, but it should not be");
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

    method ActionValue#(Bit#(NUM_PORTS)) reconfigure_me(ReconfigurableMETA_CHAIN_3_Config incoming_config, Bit#(NUM_PORTS) blocked) if (!isValid(pending_config_msg) &&& !isValid(upcoming_configuration));
        // $display("Reconfiguring META_CHAIN_3 to ", fshow(incoming_config));
        // $display("Reconfiguring META_CHAIN_3 to ", fshow(incoming_config));
        targets <= incoming_config.targets;
        let new_id = GlobalPortID { sid: incoming_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_mu1 <- mu1.set_new_config(incoming_config.mu1);
        let s_mu2 <- mu2.set_new_config(incoming_config.mu2);
        let s_mu3 <- mu3.set_new_config(incoming_config.mu3);
        let st = ReconfigurableMETA_CHAIN_3_State {
            mu1: s_mu1, mu2: s_mu2, mu3: s_mu3
        };
        if (id matches tagged Valid .id) begin 
            let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_META_CHAIN_3 st, id: id, ctr: 0 };
            pending_config_msg <= tagged Valid tuple2(cfg_msg, True);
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
        return pack(blocked_units);
    endmethod 

    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_handshakes);
    interface unblock_token_out = map(get_unblock_token_out, unblock_token_out_fifof);
    interface get_port_responses = genWith(mkGetPortResponse);
    interface public_output_handshakes = map(get_public_output_handshake, output_handshakes);

    method NodeState get_activity() = activity;
endmodule

endpackage
