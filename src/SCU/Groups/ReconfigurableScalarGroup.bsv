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

function ReconfigurableScalarGroupConfig createEmptyReconfigurableScalarGroupConfig(StreamID id);
    return ReconfigurableScalarGroupConfig {
        cu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        cu4: tagged Invalid,
        mu5: tagged Invalid,
        mu6: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction 


function ReconfigurableScalarGroupState createEmptyReconfigurableScalarGroupState();
    return ReconfigurableScalarGroupState {
        cu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        cu4: tagged Invalid,
        mu5: tagged Invalid,
        mu6: tagged Invalid,
        fifo_state: replicate(replicate(tagged Invalid)),
        input_counters: replicate(0),
        output_counters: replicate(0)
    };
endfunction 

interface CounterInput; 
    method Action counter_input(MessageCtr ctr);
endinterface 

interface CounterConfigure;
    method ActionValue#(Tuple2#(StreamID, MessageCtr)) configure_input;
endinterface 

interface ReconfigurableScalarGroup;
    method ActionValue#(Tuple2#(ReconfigurableScalarGroupState, Bool)) reconfigure(ReconfigurableScalarGroupSnapshot new_state);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) sends;
    method NodeState get_activity();
    interface Vector#(NUM_PORTS, CounterInput) counter_inputs;
    interface Vector#(NUM_PORTS, CounterConfigure) configure_inputs;
endinterface 

(* synthesize *)
module mkReconfigurableScalarGroup(ReconfigurableScalarGroup);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) recv_commit_to_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommitChannelMessage);

    Reg#(NodeState) activity <- mkReg(Idle);

    Wire#(Vector#(NUM_PORTS, Tuple2#(StreamID, MessageCtr))) do_configure_inputs <- mkWire;
    Vector#(NUM_PORTS, Wire#(MessageCtr)) current_counter_inputs <- replicateM(mkWire);

    Wire#(StreamID) set_new_state <- mkWire;

    Vector#(NUM_SCALAR_GROUP_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
    function FIFOF#(ChannelMessage) output_fifof(FIFOFToSendCommit#(ChannelMessage) x) = x.fifof;
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, map(output_fifof, fifof_to_send_commit));

    function FIFOF#(ChannelMessage) input_fifof(RecvCommitToFIFOF#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

    let cu1 <- mkReconfigurableComputeUnit(map(input_fifof, recv_commit_to_fifof), map(reconfigurationFIFOToFIFOF, internal_fifos[0]), 0);
    let mu2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[0]), map(reconfigurationFIFOToFIFOF, internal_fifos[1]), 1);
    let mu3 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[1]), map(reconfigurationFIFOToFIFOF, internal_fifos[2]), 2);
    let cu4 <- mkReconfigurableComputeUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[2]), map(reconfigurationFIFOToFIFOF, internal_fifos[3]), 3);
    let mu5 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[3]), map(reconfigurationFIFOToFIFOF, internal_fifos[4]), 4);
    let mu6 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[4]), map(outputUnitToFIFOF, output_units), 5);

    function get_reconfigure(x) = tpl_1(x).get_reconfigure(tpl_2(x));
    function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

    function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

    let active = cu1.active && mu2.active && mu3.active && cu4.active && mu5.active && mu6.active;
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

    function RecvCommit#(ChannelMessage) get_recv(RecvCommitToFIFOF#(ChannelMessage) x) = x.recv;
    function SendCommit#(ChannelMessage) get_send(FIFOFToSendCommit#(ChannelMessage) x) = x.send;

    // returns (State, Blocked)
    method ActionValue#(Tuple2#(ReconfigurableScalarGroupState, Bool)) reconfigure(ReconfigurableScalarGroupSnapshot new_state);
        $display("[CC: %d] Reconfiguring tile unit: ", cc, fshow(tpl_1(new_state)));
        ReconfigurableScalarGroupState state = unpack(0);
        state.cu1 <- cu1.configure(tuple2(tpl_1(new_state).cu1, tpl_2(new_state).cu1));
        state.mu2 <- mu2.configure(tuple2(tpl_1(new_state).mu2, tpl_2(new_state).mu2));
        state.mu3 <- mu3.configure(tuple2(tpl_1(new_state).mu3, tpl_2(new_state).mu3));
        state.cu4 <- cu4.configure(tuple2(tpl_1(new_state).cu4, tpl_2(new_state).cu4));
        state.mu5 <- mu5.configure(tuple2(tpl_1(new_state).mu5, tpl_2(new_state).mu5));
        state.mu6 <- mu6.configure(tuple2(tpl_1(new_state).mu6, tpl_2(new_state).mu6));

        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_SCALAR_GROUP_STAGES)); i = i + 1) begin // TODO: Rewrite this into a map 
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

function ReconfigurableScalarGroupSnapshot createSnapshot(Integer sid, Integer num_repeats);
    ReconfigurableScalarGroupState state_1;
    ReconfigurableScalarGroupConfig config_1;
    config_1.id = (StreamID {id: fromInteger(sid), compute_type: ComputeType_CU});
    config_1.cu1 = tagged Valid tagged Tag_UnaryMap 
            UnaryMapConfig {
                opc: NEGATE_BF16, 
                input_idx: 0,
                output_idx: 0
            };
    config_1.mu2 = tagged Valid tagged Tag_RepeatStatic 
            RepeatStaticConfig {
                input_idx: 0,
                output_idx: 0,
                num_repeats: fromInteger(num_repeats)
            };
    config_1.mu3 = tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    num_repeats: fromInteger(num_repeats)
            };
    config_1.cu4 = tagged Valid tagged Tag_UnaryMap 
            UnaryMapConfig {
                opc: NEGATE_BF16, 
                input_idx: 0,
                output_idx: 0
        };
    config_1.mu5 = tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    num_repeats: fromInteger(num_repeats)
            };
    config_1.mu6 = tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    num_repeats: fromInteger(num_repeats)
            };
    let nullid = tagged Invalid;
    config_1.targets = cons(nullid, cons(nullid, cons(nullid, cons(nullid, nil))));

    state_1.fifo_state = replicate(replicate(tagged Invalid));
    state_1.input_counters = unpack(0);
    state_1.output_counters = unpack(0);
    state_1.cu1 = tagged Invalid;
    state_1.mu2 = tagged Invalid;
    state_1.mu3 = tagged Invalid;
    state_1.cu4 = tagged Invalid;
    state_1.mu5 = tagged Invalid;
    state_1.mu6 = tagged Invalid;
    
    ReconfigurableScalarGroupSnapshot snap = tuple2(config_1, state_1);

    return snap;
endfunction 

// Test module removed due to interface changes