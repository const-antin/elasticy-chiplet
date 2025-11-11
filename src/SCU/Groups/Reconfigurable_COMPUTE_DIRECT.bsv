package Reconfigurable_COMPUTE_DIRECT;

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

instance HasStreamID#(ReconfigurableCOMPUTE_DIRECT_Config);
    function StreamID getStreamID(ReconfigurableCOMPUTE_DIRECT_Config x) = x.id;
endinstance

function ReconfigurableCOMPUTE_DIRECT_Config createEmptyReconfigurableCOMPUTE_DIRECT_Config(StreamID id);
    return ReconfigurableCOMPUTE_DIRECT_Config {
        cu1: tagged Invalid,
        cu2: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction 

function ReconfigurableCOMPUTE_DIRECT_State createEmptyReconfigurableCOMPUTE_DIRECT_State();
    return ReconfigurableCOMPUTE_DIRECT_State {
        cu1: tagged Invalid,
        cu2: tagged Invalid
    };
endfunction 


typedef 2 NUM_STAGES;

interface ReconfigurableCOMPUTE_DIRECT;
    method ActionValue#(Bool) reconfigure_me(ReconfigurableCOMPUTE_DIRECT_Config new_config);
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
module mkReconfigurableCOMPUTE_DIRECT(ReconfigurableCOMPUTE_DIRECT);

    // For all these three interfaces, we may not use a (* synthesized *) variant because it relies on a RDY attribute that would make our rules starve
    Vector#(NUM_PORTS, FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool))) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommit);
    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkRecvCommitToFIFOF); 
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);

    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) configuration_send_fifos <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF); // TODO: Make it have size of buffer_size
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, FIFOF#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);

    function FIFOF#(Tuple2#(ChannelMessage, Bool)) get_send_fifo(FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool)) x) = x.fifof;
    let output_fifo = internal_fifos[1];
    let send = map(get_send_fifo, fifof_to_send_commit);

    Reg#(NodeState) activity <- mkReg(Idle);
    
    let cu1 <- mkReconfigurableComputeUnit(input_fifos, internal_fifos[0], id, 0);
    let cu2 <- mkReconfigurableComputeUnit(internal_fifos[0], internal_fifos[1], id, 1);

    PulseWire reconfiguring <- mkPulseWire;

    // Input adaptation
    rule peek_me; 
        Integer i = 0;
        // for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            if (frominterconnect_fifof[i].fifof.notEmpty) begin 
                $display("Compute Unit: Peeking me at port %d: ", i, fshow(frominterconnect_fifof[i].fifof.first));
            end
        // end
    endrule 

    rule use_tag_state if (!reconfiguring &&& frominterconnect_fifof[0].fifof.first.body matches tagged Tag_State .st); 
        frominterconnect_fifof[0].fifof.deq;
        if (st matches tagged Tag_COMPUTE_DIRECT .cd_config) begin 
            cu1.set_state(cd_config.cu1);
            cu2.set_state(cd_config.cu2);
        end
    endrule 

    rule forward if (!reconfiguring);
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (frominterconnect_fifof[i].fifof.notEmpty) begin 
                if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Divider) begin 
                    if (configuration_send_fifos[i].notFull) begin 
                        $display("Got divider back: ");
                        frominterconnect_fifof[i].fifof.deq;
                        if (isValid(id)) begin
                            configuration_send_fifos[i].enq(id.Valid);
                        end
                    end else begin 
                        $display("Got divider but configuration send fifo is full");
                    end 

                end else if (unblock_token_out_fifof[i].fifof.notFull &&& frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Unblock .sid) begin 
                    unblock_token_out_fifof[i].fifof.enq(sid);
                    frominterconnect_fifof[i].fifof.deq;
                end else if (input_fifos[i].notFull) begin 
                    let msg = frominterconnect_fifof[i].fifof.first;
                    frominterconnect_fifof[i].fifof.deq;
                    if (msg.body matches tagged Tag_Data .d &&& isValid(id) &&& msg.id.sid == id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        $display("Got data at port %d, put it into input fifo", i);
                        msg.body = tagged Tag_Inner tuple3(tpl_1(d), tpl_2(d), 0);
                    end
                    input_fifos[i].enq(msg);
                end 
            end
        end
    endrule 

    // Output adaptations
    rule send_out if (!reconfiguring && isValid(id)); 
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            Tuple2#(ChannelMessage, Bool) element = ?;

            if (send[i].notFull && output_fifo[i].notEmpty) begin 
                output_fifo[i].deq;

                if (output_fifo[i].first.body matches tagged Tag_Divider) begin 
                    element = tuple2(output_fifo[i].first, True);
                end else if (output_fifo[i].first.id.sid != id.Valid.sid) begin 
                    element = tuple2(output_fifo[i].first, True);
                end else if (output_fifo[i].first.body matches tagged Tag_Inner .data &&& output_fifo[i].first.id.sid == id.Valid.sid) begin 
                    element = tuple2(ChannelMessage { body: tagged Tag_Data tuple2(tpl_1(data), tpl_2(data)), id: targets[i].Valid }, False);
                end else begin 
                    element = tuple2(output_fifo[i].first, True);
                end 
                send[i].enq(element);
            end 
        end
    endrule 

    // Activity rules
    function isFull(FIFOF#(Tuple2#(ChannelMessage, Bool)) c) = !c.notFull;

    let active = cu1.active || cu2.active;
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

    method ActionValue#(Bool) reconfigure_me(ReconfigurableCOMPUTE_DIRECT_Config new_config);
        $display("Reconfiguring COMPUTE_DIRECT to ", fshow(new_config));
        targets <= new_config.targets;
        let new_id = GlobalPortID { sid: new_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s1 <- cu1.set_new_config(new_config.cu1);
        let s2 <- cu2.set_new_config(new_config.cu2);
        let st = ReconfigurableCOMPUTE_DIRECT_State { cu1: s1, cu2: s2 };
        let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_COMPUTE_DIRECT st, id: new_id, ctr: 0 };
        fifof_to_send_commit[0].fifof.enq(tuple2(cfg_msg, True));
        reconfiguring.send();
        return False;
    endmethod 
    
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, fifof_to_send_commit);
    interface unblock_token_out = map(get_send, unblock_token_out_fifof);
    interface get_configurations = map(mkGetConfiguration, configuration_send_fifos);
    method NodeState get_activity() = activity;
endmodule

endpackage
