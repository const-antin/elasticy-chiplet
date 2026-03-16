package Reconfigurable_PMU_3META_COMPUTE;

import Types::*; import ActivityTypes::*; import Parameters::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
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
import CommitToFIFO_DataPTarget::*;
import PMUTypes::*;
import GetPut::*;
// State typedef moved to Reconfigurable_Any.bsv

`include "DebugFlags.bsv"
`ifdef DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) $display args
`else
`define DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(args) if (False) $display args
`endif

function ReconfigurablePMU_3META_COMPUTE_Config createEmptyReconfigurablePMU_3META_COMPUTE_Config(StreamID id);
    return ReconfigurablePMU_3META_COMPUTE_Config {
        pmu1: tagged Invalid,
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        cu1: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction 

function ReconfigurablePMU_3META_COMPUTE_State createEmptyReconfigurablePMU_3META_COMPUTE_State();
    return ReconfigurablePMU_3META_COMPUTE_State {
        pmu1: tagged Invalid,
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        cu1: tagged Invalid
    };
endfunction 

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

interface GetPortResponse;
    method ActionValue#(ResponseChannel) get_port_response();
    method Bool has_port_response();
endinterface

interface PublicOutputHandshake;
    method Action put_response(ResponseChannel response);
    method ActionValue#(RequestChannel) get_next_request_to_scheduler();
    method Bool has_next_request_to_scheduler();
endinterface 

typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurablePMU_3META_COMPUTE;
    method ActionValue#(Bit#(NUM_PORTS)) reconfigure_me(ReconfigurablePMU_3META_COMPUTE_Config new_config, Bit#(NUM_PORTS) blocked);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessageBits)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(DataWithPTarget)) sends;
    interface Vector#(NUM_PORTS, SendCommit#(Maybe#(DataWithPTarget))) sends_maybe;
    method NodeState get_activity();
    interface Vector#(NUM_PORTS, FIFOF#(StreamID)) unblock_token_out_fifo;
    interface Vector#(NUM_PORTS, GetPortResponse) get_port_responses;
    interface RecvCommit#(ChannelMessageBits) neighbor_in;
    interface SendCommit#(DataWithPTarget) neighbor_out;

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
endinterface 

(* synthesize *)
module mkReconfigurablePMU_3META_COMPUTE#(Location location, Location neighbor_location, Bit#(4) neighbor_flags_bits) (ReconfigurablePMU_3META_COMPUTE);

    Vector#(NUM_DIRS, Bool) neighbor_flags = unpack(neighbor_flags_bits);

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
    let output_fifo = internal_fifos[5];
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- replicateM(mkOutputUnit);
    Vector#(NUM_PORTS, OutputHandshake_IFC) output_handshakes <- replicateM(mkOutputHandshake(location));

    // Unblock token output
    Vector#(NUM_PORTS, FIFOF#(StreamID)) unblock_token_out_fifof <- replicateM(mkPipelineFIFOF);
    
    /****** Configuration State ******/
    // Configuration State
    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(Tuple2#(ChannelMessageBits, Bool))) pending_config_msg <- mkReg(tagged Invalid);    
    Reg#(Maybe#(ChannelMessageBits)) upcoming_configuration <- mkReg(tagged Invalid);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Bool) configured <- mkConfigReg(False);
    Reg#(Bool) draining <- mkConfigReg(False);
    Reg#(UInt#(TLog#(TAdd#(NUM_STAGES, 1)))) drain_counter <- mkConfigReg(0);

    /****** Activity State ******/
    Reg#(NodeState) activity <- mkReg(tagged Tag_Idle);
    Wire#(Bit#(NUM_PORTS)) blocked_wire <- mkDWire(0);

    // Convenience: convert `Location` coords to BDPI-friendly ints
    Int#(32) x = unpack(zeroExtend(pack(neighbor_location.x)));
    Int#(32) y = unpack(zeroExtend(pack(neighbor_location.y)));

    /****** Internal Units ******/
    // Neighbor adapters bridge RecvCommit/SendCommit (external interconnect) to local FIFOFs (used by mkMemoryUnit).
    // These adapters simply wrap a FIFO with commit-style methods (recv/send) so the fabric can apply
    // backpressure/ack semantics without changing mkMemoryUnit’s FIFO-based implementation.
    RecvCommitToFIFOF#(ChannelMessageBits) neighborInAdapter <- mkRecvCommitToFIFOF;
    SendCommitToFIFOF#(DataWithPTarget) neighborOutAdapter <- mkFIFOFToSendCommitDataWithPTarget;

    // Stages (always instantiated)
    let pmu1 <- mkMemoryUnit(internal_fifos[0], internal_fifos[1], id, x, y, 0, neighborInAdapter.fifof, neighborOutAdapter.fifof, neighbor_flags);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[3], internal_fifos[4], id, 3);
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[4], internal_fifos[5], id, 4);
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
        let loading_configuration = isValid(id) && !configured || draining;
        let active = mu1.active || mu2.active || mu3.active || dequeueing_any || loading_configuration;
        NodeState r = active ? tagged Tag_Active : (blocked_wire != 0 ? tagged Tag_Blocked blocked_wire : tagged Tag_Idle);
        // `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("Setting activity to ", r));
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
        if (isValid(upcoming_configuration) &&& as_channel_message(upcoming_configuration.Valid).body matches tagged Tag_State .st &&& st matches tagged Tag_PMU_3META_COMPUTE .pm_cfg) begin
            `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("Setting state from prior configuration"));
            pmu1.set_state(pm_cfg.pmu1);
            mu1.set_state(pm_cfg.mu1);
            mu2.set_state(pm_cfg.mu2);
            mu3.set_state(pm_cfg.mu3);
            cu1.set_state(pm_cfg.cu1);
            upcoming_configuration <= tagged Invalid;
            draining <= True;
            drain_counter <= fromInteger(valueOf(NUM_STAGES));
        end else if (!isValid(upcoming_configuration)) begin
            `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("Setting default config"));
            pmu1.set_default_config();
            mu1.set_default_config();
            mu2.set_default_config();
            mu3.set_default_config();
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
                        `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("Using Tag_State message to configure"));
                        input_fifos[0].deq;
                        upcoming_configuration <= tagged Valid input_fifos[0].first;
                    end else if (as_channel_message(input_fifos[i].first).body matches tagged Tag_Data .d &&& isValid(id) &&& as_channel_message(input_fifos[i].first).id.sid == id.Valid.sid) begin 
                        `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("Waiting with forwarding data because dividers have not all arrived yet"));
                    end else begin
                        `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("Forwarding data from interconnect into input_fifo: ", fshow(input_fifos[i].first)));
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
                        `DEBUG_RECONFIGURABLE_PMU_3META_COMPUTE_DISPLAY(("FATAL: Output fifo is empty, but it should not be"));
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

    method ActionValue#(Bit#(NUM_PORTS)) reconfigure_me(ReconfigurablePMU_3META_COMPUTE_Config incoming_config, Bit#(NUM_PORTS) blocked) if (!isValid(pending_config_msg) &&& !isValid(upcoming_configuration));
        // $display("Reconfiguring PMU_3META_COMPUTE to ", fshow(incoming_config));
        targets <= incoming_config.targets;
        let new_id = GlobalPortID { sid: incoming_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_pmu1 <- pmu1.set_new_config(incoming_config.pmu1);
        let s_mu1 <- mu1.set_new_config(incoming_config.mu1, new_id.sid);
        let s_mu2 <- mu2.set_new_config(incoming_config.mu2, new_id.sid);
        let s_mu3 <- mu3.set_new_config(incoming_config.mu3, new_id.sid);
        let s_cu1 <- cu1.set_new_config(incoming_config.cu1);
        let st = ReconfigurablePMU_3META_COMPUTE_State {
            pmu1: s_pmu1, mu1: s_mu1, mu2: s_mu2, mu3: s_mu3, cu1: s_cu1
        };
        if (id matches tagged Valid .id) begin 
            let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_PMU_3META_COMPUTE st, id: id, ctr: 0 };
            pending_config_msg <= tagged Valid tuple2(pack(cfg_msg), True);
        end

        Vector#(NUM_PORTS, Bool) blocked_units = replicate(False);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            let was_blocked <- output_units[i].reconfigure(new_id.sid, incoming_config.targets[i], blocked[i]);
            blocked_units[i] = was_blocked;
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
    // Expose neighbor ports for interconnect wiring (commit-style interfaces)
    // The interconnect connects to these; internally we feed mkMemoryUnit with the adapters’ FIFOs.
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

    method NodeState get_activity() = activity;

    method Action print_pmu_stats();
        pmu1.print_stats();
    endmethod

endmodule
endpackage
