import ReconfigurableScalarUnit::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableMemoryUnit::*;
import Vector::*;
import GetPut::*;
import FIFOF::*;
import Types::*;
import FIFO::*;
import InputAdapter::*;
import ReconfigurationFIFO::*;
import StmtFSM::*;
import PreemptionTable::*;
import OutputUnit::*;
import Parameters::*;
import ActivityTypes::*;
import Configs::*;
import CommitToFIFO::*;
import CommitIfc::*;

// This is a reconfigurable compute unit with the content 
// Tile compute unit -> Meta Unit -> Meta Unit -> Tile compute unit -> Meta unit -> Meta unit

// Stages defined in Configs

interface CounterInput; 
    method Action counter_input(MessageCtr ctr);
endinterface 

interface CounterConfigure;
    method ActionValue#(Tuple2#(StreamID, MessageCtr)) configure_input;
endinterface 

interface ReconfigurableMemoryGroup;
    method ActionValue#(Tuple2#(ReconfigurableMemoryGroupState, Bool)) reconfigure(ReconfigurableMemoryGroupSnapshot new_state);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs; // from interconnect
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) sends; // to interconnect
    method NodeState get_activity();

    // External preemption wiring
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) topreempt;
    interface Vector#(NUM_PORTS, SendCommit#(GlobalPortID)) preempt_request;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) frompreempt;
    interface Vector#(NUM_PORTS, SendCommit#(StreamID)) unblock_token_out;
endinterface 

(* synthesize *)
module mkReconfigurableMemoryGroup(ReconfigurableMemoryGroup);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) recv_commit_to_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommitChannelMessage);

    Reg#(NodeState) activity <- mkReg(Idle);

    // Wrap commit interfaces for internal InputAdapters
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(GlobalPortID)) preempt_request_fifof <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frompreempt_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) topreempt_fifof <- replicateM(mkFIFOFToSendCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);

    Vector#(NUM_PORTS, InputAdapter_IFC) input_adapters = newVector;
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        input_adapters[i] <- mkInputAdapter(
            frominterconnect_fifof[i].fifof,
            preempt_request_fifof[i].fifof,
            frompreempt_fifof[i].fifof,
            topreempt_fifof[i].fifof,
            unblock_token_out_fifof[i].fifof,
            fromInteger(i),
            "InputAdapter"
        );
    end

    Wire#(Vector#(NUM_PORTS, Tuple2#(StreamID, MessageCtr))) do_configure_inputs <- mkWire;
    Vector#(NUM_PORTS, Wire#(MessageCtr)) current_counter_inputs <- replicateM(mkWire);

    Wire#(StreamID) set_new_state <- mkWire;

    Vector#(NUM_MEMORY_GROUP_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
    function FIFOF#(ChannelMessage) output_fifof(FIFOFToSendCommit#(ChannelMessage) x) = x.fifof;
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, map(output_fifof, fifof_to_send_commit));

    function FIFOF#(ChannelMessage) input_fifof(RecvCommitToFIFOF#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

    let memu1 <- mkReconfigurableMemoryUnit(map(input_fifof, recv_commit_to_fifof), map(reconfigurationFIFOToFIFOF, internal_fifos[0]), 0, 0, 0);
    let metau2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[0]), map(reconfigurationFIFOToFIFOF, internal_fifos[1]), 1);
    let metau3 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[1]), map(outputUnitToFIFOF, output_units), 2);

    function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
    function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

    function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

    let active = memu1.active && metau2.active && metau3.active;
    Vector#(NUM_PORTS, Bool) full_units = map(isFull, map(output_fifof, fifof_to_send_commit));
    Bool blocked = pack(full_units) > 0;
    Wire#(Bool) blocked_wire <- mkDWire(False);

    Reg#(UInt#(64)) cc <- mkReg(0);
    rule ccplus; 
        cc <= cc + 1;
    endrule     

    (* no_implicit_conditions *)
    rule get_blocked;
        blocked_wire <= blocked;
    endrule     

    (* no_implicit_conditions *)
    rule set_activity;
        activity <= blocked_wire ? Blocked : active ? Active : Idle;
    endrule 

    function Tuple2#(StreamID, MessageCtr) rewrite_configure_inputs(StreamID id, MessageCtr ctr) = tuple2(id, ctr);

    function set_counter_input(Integer i);
        return interface CounterInput;
            method Action counter_input(MessageCtr ctr);
                current_counter_inputs[i] <= ctr;
            endmethod
        endinterface;
    endfunction 

    function set_counter_configure(Integer i);
        return interface CounterConfigure;
            method ActionValue#(Tuple2#(StreamID, MessageCtr)) configure_input();
                return do_configure_inputs[i];
            endmethod
        endinterface;
    endfunction 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(t) get_send(FIFOFToSendCommit#(t) x) = x.send;

    // returns (State, Blocked)
    method ActionValue#(Tuple2#(ReconfigurableMemoryGroupState, Bool)) reconfigure(ReconfigurableMemoryGroupSnapshot new_state);
        $display("[CC: %d] Reconfiguring memory group: ", cc, fshow(tpl_1(new_state)));
        ReconfigurableMemoryGroupState state = unpack(0);
        state.memu1 <- memu1.configure(tuple2(tpl_1(new_state).memu1, tpl_2(new_state).memu1));
        state.metau2 <- metau2.configure(tuple2(tpl_1(new_state).metau2, tpl_2(new_state).metau2));
        state.metau3 <- metau3.configure(tuple2(tpl_1(new_state).metau3, tpl_2(new_state).metau3));

        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_MEMORY_GROUP_STAGES)); i = i + 1) begin // TODO: Rewrite this into a map 
            for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
                state.fifo_state[i][j] <- internal_fifos[i][j].get_reconfigure(tpl_2(new_state).fifo_state[i][j]);
            end 
        end 

        // Configure input adapters with prior counters
        let sid = tpl_1(new_state).id;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            input_adapters[i].configure(tuple2(sid, tpl_2(new_state).input_counters[i]));
            state.input_counters[i] = input_adapters[i].get_ctr();
        end
        let out_counters <- mapM(configure_output(tpl_1(new_state).id), zip3(tpl_2(new_state).output_counters, tpl_1(new_state).targets, output_units));
        state.output_counters = map(tpl_1, out_counters);
        return tuple2(state, blocked);
    endmethod 
    
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, fifof_to_send_commit);
    interface topreempt = map(get_send, topreempt_fifof);
    interface preempt_request = map(get_send, preempt_request_fifof);
    interface frompreempt = map(get_recv, frompreempt_fifof);
    interface unblock_token_out = map(get_send, unblock_token_out_fifof);

    method NodeState get_activity() = activity;
endmodule 
