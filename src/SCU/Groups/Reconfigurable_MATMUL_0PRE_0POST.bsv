package Reconfigurable_MATMUL_0PRE_0POST;

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*; import ReconfigurableScalarUnit::*;
import ReconfigurableIOUnit::*; import ReconfigurableMatmulUnit::*; import ReconfigurableMemoryUnit::*;
import ReconfigurationFIFO::*; import Configs::*; import OutputUnit::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
// State typedef moved to Reconfigurable_Any.bsv

instance HasStreamID#(ReconfigurableMATMUL_0PRE_0POST_Config);
    function StreamID getStreamID(ReconfigurableMATMUL_0PRE_0POST_Config x) = x.id;
endinstance

function ReconfigurableMATMUL_0PRE_0POST_Config createEmptyReconfigurableMATMUL_0PRE_0POST_Config(StreamID id);
    return ReconfigurableMATMUL_0PRE_0POST_Config {
        mmu1: tagged Invalid,
        cu1: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction 

function ReconfigurableMATMUL_0PRE_0POST_State createEmptyReconfigurableMATMUL_0PRE_0POST_State();
    return ReconfigurableMATMUL_0PRE_0POST_State {
        mmu1: tagged Invalid,
        cu1: tagged Invalid
    };
endfunction 


typedef 2 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurableMATMUL_0PRE_0POST;
    method ActionValue#(Bool) reconfigure_me(ReconfigurableMATMUL_0PRE_0POST_Config new_config);
    interface Vector#(NUM_PORTS, RecvCommit#(ChannelMessage)) recvs;
    interface Vector#(NUM_PORTS, SendCommit#(Tuple2#(ChannelMessage, Bool))) sends;
    method NodeState get_activity();
    interface Vector#(NUM_PORTS, SendCommit#(StreamID)) unblock_token_out;
    interface Vector#(NUM_PORTS, GetConfiguration) get_configurations;
endinterface 

interface GetConfiguration;
    method ActionValue#(GlobalPortID) get_configuration();
endinterface
(* synthesize *)
module mkReconfigurableMATMUL_0PRE_0POST(ReconfigurableMATMUL_0PRE_0POST);

    Vector#(NUM_PORTS, FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool))) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommit);

    Reg#(NodeState) activity <- mkReg(Idle);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);

    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) configuration_send_fifos <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, FIFOF#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));
    function FIFOF#(Tuple2#(ChannelMessage, Bool)) get_send_fifo(FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool)) x) = x.fifof;
    let send = map(get_send_fifo, fifof_to_send_commit);

    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);

    // Stages (always instantiated)
    let mmu1 <- mkReconfigurableMatmulUnit(input_fifos, internal_fifos[0], id, 0);
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[0], internal_fifos[1], id, 1);

    function isFull(FIFOF#(Tuple2#(ChannelMessage, Bool)) c) = !c.notFull;

    let active = mmu1.active || cu1.active;
    Vector#(NUM_PORTS, Bool) full_units = map(isFull, map(get_send_fifo, fifof_to_send_commit));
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

    function GetConfiguration mkGetConfiguration(FIFOF#(GlobalPortID) f);
        return interface GetConfiguration;
            method ActionValue#(GlobalPortID) get_configuration();
                let v = f.first;
                f.deq;
                return v;
            endmethod
        endinterface;
    endfunction

    // Handle configuration/state messages (port 0 only), separate from data forwarding
    rule use_tag_state if (!reconfiguring);
        if (frominterconnect_fifof[0].fifof.notEmpty &&&
            frominterconnect_fifof[0].fifof.first.body matches tagged Tag_State .st) begin
            frominterconnect_fifof[0].fifof.deq;
            if (st matches tagged Tag_MATMUL_0PRE_0POST .mm_cfg) begin
                mmu1.set_state(mm_cfg.mmu1);
                cu1.set_state(mm_cfg.cu1);
            end
        end
    endrule

    // Input adaptation (non-state messages)
    rule forward if (!reconfiguring);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            if (frominterconnect_fifof[i].fifof.notEmpty) begin 
                if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Divider) begin 
                    frominterconnect_fifof[i].fifof.deq;
                    if (isValid(id)) configuration_send_fifos[i].enq(id.Valid);
                end else if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Unblock .sid) begin 
                    unblock_token_out_fifof[i].fifof.enq(sid);
                    frominterconnect_fifof[i].fifof.deq;
                end else begin 
                    let msg = frominterconnect_fifof[i].fifof.first;
                    frominterconnect_fifof[i].fifof.deq;
                    if (msg.body matches tagged Tag_Data .d) begin
                        msg.body = tagged Tag_Inner tuple3(tpl_1(d), tpl_2(d), 0);
                    end
                    input_fifos[i].enq(msg);
                end 
            end
        end 
    endrule 

    // Output adaptation
    let output_fifo = internal_fifos[1];
    rule send_out if (!reconfiguring && isValid(id)); 
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            if (output_fifo[i].notEmpty &&& output_fifo[i].first.body matches tagged Tag_Divider) begin 
                let el = output_fifo[i].first; output_fifo[i].deq;
                send[i].enq(tuple2(el, True));
            end
            else if (output_fifo[i].notEmpty &&& output_fifo[i].first.id.sid != id.Valid.sid) begin 
                let el = output_fifo[i].first; output_fifo[i].deq;
                send[i].enq(tuple2(el, True));
            end
            else if (output_fifo[i].notEmpty &&& output_fifo[i].first.body matches tagged Tag_Inner .data &&& output_fifo[i].first.id.sid == id.Valid.sid) begin 
                let element = output_fifo[i].first; output_fifo[i].deq;
                if (isValid(targets[i])) begin 
                    element.body = tagged Tag_Data tuple2(tpl_1(data), tpl_2(data));
                    element.id = targets[i].Valid;
                    fifof_to_send_commit[i].fifof.enq(tuple2(element, False));
                end
            end
        end
    endrule

    method ActionValue#(Bool) reconfigure_me(ReconfigurableMATMUL_0PRE_0POST_Config new_config);
        $display("Reconfiguring MATMUL_0PRE_0POST to ", fshow(new_config));
        targets <= new_config.targets;
        let new_id = GlobalPortID { sid: new_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_mmu <- mmu1.set_new_config(new_config.mmu1);
        let s_cu <- cu1.set_new_config(new_config.cu1);
        let st = ReconfigurableMATMUL_0PRE_0POST_State { mmu1: s_mmu, cu1: s_cu };
        let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_MATMUL_0PRE_0POST st, id: new_id, ctr: 0 };
        fifof_to_send_commit[0].fifof.enq(tuple2(cfg_msg, True));
        return False;
    endmethod 
    
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, fifof_to_send_commit);
    interface unblock_token_out = map(get_send, unblock_token_out_fifof);
    interface get_configurations = map(mkGetConfiguration, configuration_send_fifos);

    method NodeState get_activity() = activity;
endmodule

endpackage
