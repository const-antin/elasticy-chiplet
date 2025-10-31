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

// This is a reconfigurable compute unit with the content 
// Tile compute unit -> Meta Unit -> Meta Unit -> Tile compute unit -> Meta unit -> Meta unit

// Stages defined in Configs

interface ReconfigurableMetaGroup;
    method ActionValue#(Tuple2#(ReconfigurableMetaGroupState, Bool)) reconfigure(ReconfigurableMetaGroupSnapshot new_state);
endinterface 

module mkReconfigurableMetaGroup#(
    Vector#(NUM_PORTS, InputAdapter_IFC) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs,
    Reg#(NodeState) activity
) (ReconfigurableMetaGroup);

    // Idea: We need to change the inputadapter_ifc.
    // We want pipelinefifos between the nodes, but then 
    // we also want the nodes to switch instead of dequeueing.
    Wire#(StreamID) set_new_state <- mkWire;

    Vector#(NUM_META_GROUP_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, outputs);

    function FIFOF#(ChannelMessage) inputAdapterToFIFOF(InputAdapter_IFC x) = x.fifof;
    function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

    let mu1 <- mkReconfigurableMetaUnit(map(inputAdapterToFIFOF, inputs), map(reconfigurationFIFOToFIFOF, internal_fifos[0]), 0);
    let mu2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[0]), map(reconfigurationFIFOToFIFOF, internal_fifos[1]), 1);
    let mu3 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[1]), map(reconfigurationFIFOToFIFOF, internal_fifos[2]), 2);
    let mu4 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[2]), map(reconfigurationFIFOToFIFOF, internal_fifos[3]), 3);

    function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
    function ActionValue#(MessageCtr) configure_input(StreamID id, Tuple2#(MessageCtr, InputAdapter_IFC) x) = tpl_2(x).configure(id, tpl_1(x));
    function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

    function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

    let active = mu1.active && mu2.active && mu3.active && mu4.active;
    Vector#(NUM_PORTS, Bool) full_units = map(isFull, outputs);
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

    // returns (State, Blocked)
    method ActionValue#(Tuple2#(ReconfigurableMetaGroupState, Bool)) reconfigure(ReconfigurableMetaGroupSnapshot new_state);
        $display("[CC: %d] Reconfiguring tile unit: ", cc, fshow(tpl_1(new_state)));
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

        let in_counters <- mapM(configure_input(tpl_1(new_state).id), zip(tpl_2(new_state).input_counters, inputs));
        let out_counters <- mapM(configure_output(tpl_1(new_state).id), zip3(tpl_2(new_state).output_counters, tpl_1(new_state).targets, output_units));
        state.input_counters = in_counters;
        state.output_counters = map(tpl_1, out_counters);
        return tuple2(state, blocked);
    endmethod 
endmodule