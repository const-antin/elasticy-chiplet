package Reconfigurable_COMPUTE_2META;

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
import ReconfigurationFIFO::*; import Configs::*; import OutputUnit::*;
import FIFOF::*;
import CommitToFIFO::*;
import CommitIfc::*;
import InputAdapter::*;

// Configuration for COMPUTE_2META
typedef struct {
    Maybe#(ReconfigurableComputeUnitConfig) cu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu1;
    Maybe#(ReconfigurableMetaUnitConfig) mu2;
    Maybe#(ReconfigurableComputeUnitConfig) cu2;
    StreamID id;
    Bool ready;
    Vector#(NUM_PORTS, Maybe#(GlobalPortID)) targets;
} ReconfigurableCOMPUTE_2META_Config deriving (Bits, FShow);

typedef struct {
    Maybe#(ReconfigurableComputeUnitState) cu1;
    Maybe#(ReconfigurableMetaUnitState) mu1;
    Maybe#(ReconfigurableMetaUnitState) mu2;
    Maybe#(ReconfigurableComputeUnitState) cu2;
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, Maybe#(ChannelMessage))) fifo_state;
    Vector#(NUM_PORTS, MessageCtr) input_counters;
    Vector#(NUM_PORTS, MessageCtr) output_counters;
} ReconfigurableCOMPUTE_2META_State deriving (Bits, FShow);

typedef Tuple2#(ReconfigurableCOMPUTE_2META_Config, ReconfigurableCOMPUTE_2META_State) ReconfigurableCOMPUTE_2META_Snapshot;

instance HasStreamID#(ReconfigurableCOMPUTE_2META_Config);
    function StreamID getStreamID(ReconfigurableCOMPUTE_2META_Config x) = x.id;
endinstance

function ReconfigurableCOMPUTE_2META_Config createEmptyReconfigurableCOMPUTE_2META_Config(StreamID id);
    return ReconfigurableCOMPUTE_2META_Config {
        cu1: tagged Invalid,
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        cu2: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction 

function ReconfigurableCOMPUTE_2META_State createEmptyReconfigurableCOMPUTE_2META_State();
    return ReconfigurableCOMPUTE_2META_State {
        cu1: tagged Invalid,
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        cu2: tagged Invalid,
        fifo_state: replicate(replicate(tagged Invalid)),
        input_counters: replicate(0),
        output_counters: replicate(0)
    };
endfunction 


typedef 4 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurableCOMPUTE_2META;
    method ActionValue#(Tuple2#(ReconfigurableCOMPUTE_2META_State, Bool)) reconfigure(ReconfigurableCOMPUTE_2META_Snapshot new_state);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) sends;
    method NodeState get_activity();

    interface Vector#(NUM_PORTS, SendCommit#(ChannelMessage)) topreempt;
    interface Vector#(NUM_PORTS, SendCommit#(GlobalPortID)) preempt_request;
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) frompreempt;
    interface Vector#(NUM_PORTS, SendCommit#(StreamID)) unblock_token_out;
endinterface 

(* synthesize *)
module mkReconfigurableCOMPUTE_2META(ReconfigurableCOMPUTE_2META);

    Vector#(NUM_PORTS, FIFOFToSendCommit#(ChannelMessage)) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommitChannelMessage);

    Reg#(NodeState) activity <- mkReg(Idle);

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

    Vector#(NUM_STAGES, Vector#(NUM_PORTS, ReconfigurationFIFO#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkReconfigurationFIFO));
    function FIFOF#(ChannelMessage) output_fifof(FIFOFToSendCommit#(ChannelMessage) x) = x.fifof;
    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- mapM(mkOutputUnit, map(output_fifof, fifof_to_send_commit));

    function FIFOF#(ChannelMessage) inputAdapterToFIFOF(InputAdapter_IFC x) = x.fifof;
    function FIFOF#(ChannelMessage) reconfigurationFIFOToFIFOF(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;
    function FIFOF#(ChannelMessage) outputUnitToFIFOF(OutputUnit_IFC x) = x.put();

    // Stages (always instantiated)
        let cu1 <- mkReconfigurableComputeUnit(map(inputAdapterToFIFOF, input_adapters), map(reconfigurationFIFOToFIFOF, internal_fifos[0]), 0);
    let mu1 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[0]), map(reconfigurationFIFOToFIFOF, internal_fifos[1]), 1);
    let mu2 <- mkReconfigurableMetaUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[1]), map(reconfigurationFIFOToFIFOF, internal_fifos[2]), 2);
    let cu2 <- mkReconfigurableComputeUnit(map(reconfigurationFIFOToFIFOF, internal_fifos[2]), map(outputUnitToFIFOF, output_units), 3);

    function ActionValue#(Tuple2#(MessageCtr, Bool)) configure_output(StreamID id, Tuple3#(MessageCtr, Maybe#(GlobalPortID), OutputUnit_IFC) x) = tpl_3(x).configure(id, tpl_1(x), tpl_2(x));

    function isFull(FIFOF#(ChannelMessage) c) = !c.notFull;

    let active = cu1.active && mu1.active && mu2.active && cu2.active;
    Vector#(NUM_PORTS, Bool) full_units = map(isFull, map(output_fifof, fifof_to_send_commit));
    Bool blocked = pack(full_units) > 0;
    Wire#(Bool) blocked_wire <- mkDWire(False);

    (* no_implicit_conditions *)
    rule get_blocked;
        blocked_wire <= blocked;
    endrule     

    (* no_implicit_conditions *)
    rule set_activity;
        activity <= blocked_wire ? Blocked : active ? Active : Idle;
    endrule 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(t) get_send(FIFOFToSendCommit#(t) x) = x.send;

    // returns (State, Blocked)
    method ActionValue#(Tuple2#(ReconfigurableCOMPUTE_2META_State, Bool)) reconfigure(ReconfigurableCOMPUTE_2META_Snapshot new_state);
        ReconfigurableCOMPUTE_2META_State state = unpack(0);

        // configure stages (state + cfg)
        state.cu1 <- cu1.configure(tuple2(tpl_1(new_state).cu1, tpl_2(new_state).cu1));
        state.mu1 <- mu1.configure(tuple2(tpl_1(new_state).mu1, tpl_2(new_state).mu1));
        state.mu2 <- mu2.configure(tuple2(tpl_1(new_state).mu2, tpl_2(new_state).mu2));
        state.cu2 <- cu2.configure(tuple2(tpl_1(new_state).cu2, tpl_2(new_state).cu2));

        // snapshot main inter-stage banks (pipe)
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_STAGES)); i = i + 1) begin
            for (Int#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
                state.fifo_state[i][j] <- internal_fifos[i][j].get_reconfigure(tpl_2(new_state).fifo_state[i][j]);
            end 
        end 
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

endpackage
