import ReconfigurableScalarUnit::*;
import ReconfigurableMetaUnit::*;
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

interface ReconfigurableMetaGroup;
    method ActionValue#(Tuple2#(ReconfigurableMetaGroupState, Bool)) reconfigure(ReconfigurableMetaGroupSnapshot new_state);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) sends;
    method NodeState get_activity();

    // This is for input configuration: 
    interface Vector#(NUM_PORTS, CounterInput) counter_inputs;
    interface Vector#(NUM_PORTS, CounterConfigure) configure_inputs;
endinterface 

(* synthesize *)
module mkReconfigurableMetaGroup(ReconfigurableMetaGroup);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) recv_commit_to_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommitChannelMessage);

    Vector#(NUM_PORTS, Wire#(ChannelMessage)) outputs_wire <- replicateM(mkWire);
    Vector#(NUM_PORTS, Wire#(Bool)) acknowledged_wire <- replicateM(mkDWire(False));

    Wire#(Vector#(NUM_PORTS, Tuple2#(StreamID, MessageCtr))) do_configure_inputs <- mkWire;
    Vector#(NUM_PORTS, Wire#(MessageCtr)) current_counter_inputs <- replicateM(mkWire);

    Reg#(NodeState) activity <- mkReg(Idle);

    // Idea: We need to change the inputadapter_ifc.
    // We want pipelinefifos between the nodes, but then 
    // we also want the nodes to switch instead of dequeueing.
    Wire#(StreamID) set_new_state <- mkWire;

    function FIFOF#(ChannelMessage) output_fifof(FIFOFToSendCommit#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) input_fifof(RecvCommitToFIFOF#(ChannelMessage) x) = x.fifof;

    Vector#(NUM_META_GROUP_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, map(output_fifof, fifof_to_send_commit));

    function FIFOF#(ChannelMessage) inputAdapterToFIFOF(InputAdapter_IFC x) = x.fifof;
    function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

    let mu1 <- mkReconfigurableMetaUnit(map(input_fifof, recv_commit_to_fifof), map(reconfigurationFIFOToFIFOF, internal_fifos[0]), 0);
    let mu2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[0]), map(reconfigurationFIFOToFIFOF, internal_fifos[1]), 1);
    let mu3 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[1]), map(reconfigurationFIFOToFIFOF, internal_fifos[2]), 2);
    let mu4 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[2]), map(outputUnitToFIFOF, output_units), 3);

    function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
    function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

    function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

    let active = mu1.active && mu2.active && mu3.active && mu4.active;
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

    function RecvCommit#(ChannelMessage) get_recv(RecvCommitToFIFOF#(ChannelMessage) x) = x.recv;
    function SendCommit#(ChannelMessage) get_send(FIFOFToSendCommit#(ChannelMessage) x) = x.send;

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

    // returns (State, Blocked)
    method ActionValue#(Tuple2#(ReconfigurableMetaGroupState, Bool)) reconfigure(ReconfigurableMetaGroupSnapshot new_state);
        $display("[CC: %d] Reconfiguring meta unit: ", cc, fshow(tpl_1(new_state)));
        ReconfigurableMetaGroupState state = unpack(0);
        state.mu1 <- mu1.configure(tuple2(tpl_1(new_state).mu1, tpl_2(new_state).mu1));
        state.mu2 <- mu2.configure(tuple2(tpl_1(new_state).mu2, tpl_2(new_state).mu2));
        state.mu3 <- mu3.configure(tuple2(tpl_1(new_state).mu3, tpl_2(new_state).mu3));
        state.mu4 <- mu4.configure(tuple2(tpl_1(new_state).mu4, tpl_2(new_state).mu4));

        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_META_GROUP_STAGES)); i = i + 1) begin // TODO: Rewrite this into a map 
            for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
                state.fifo_state[i][j] <- internal_fifos[i][j].get_reconfigure(tpl_2(new_state).fifo_state[i][j]);
            end 
        end 

        do_configure_inputs <= map(rewrite_configure_inputs(tpl_1(new_state).id), tpl_2(new_state).input_counters);
        let out_counters <- mapM(configure_output(tpl_1(new_state).id), zip3(tpl_2(new_state).output_counters, tpl_1(new_state).targets, output_units));
        state.input_counters = readVReg(current_counter_inputs);
        state.output_counters = map(tpl_1, out_counters);
        return tuple2(state, blocked);
    endmethod 

    interface recvs = map(get_recv, recv_commit_to_fifof);
    interface sends = map(get_send, fifof_to_send_commit);

    interface counter_inputs = map(set_counter_input, genVector());
    interface configure_inputs = map(set_counter_configure, genVector());

    method NodeState get_activity() = activity;
endmodule