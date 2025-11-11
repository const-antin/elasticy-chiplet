package Reconfigurable_IO_3META;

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

instance HasStreamID#(ReconfigurableIO_3META_Config);
    function StreamID getStreamID(ReconfigurableIO_3META_Config x) = x.id;
endinstance

function ReconfigurableIO_3META_Config createEmptyReconfigurableIO_3META_Config(StreamID id);
    return ReconfigurableIO_3META_Config {
        io1: tagged Invalid,
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid,
        id: id,
        ready: False,
        targets: replicate(tagged Invalid)
    };
endfunction 

function ReconfigurableIO_3META_State createEmptyReconfigurableIO_3META_State();
    return ReconfigurableIO_3META_State {
        io1: tagged Invalid,
        mu1: tagged Invalid,
        mu2: tagged Invalid,
        mu3: tagged Invalid
    };
endfunction 


typedef 4 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurableIO_3META;
    method ActionValue#(Bool) reconfigure_me(ReconfigurableIO_3META_Config new_config);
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
module mkReconfigurableIO_3META(ReconfigurableIO_3META);

    Vector#(NUM_PORTS, FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool))) fifof_to_send_commit <- replicateM(mkFIFOFToSendCommit);

    Reg#(NodeState) activity <- mkReg(Idle);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);

    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) configuration_send_fifos <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, FIFOF#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));
    function FIFOF#(Tuple2#(ChannelMessage, Bool)) get_send_fifo(FIFOFToSendCommit#(Tuple2#(ChannelMessage, Bool)) x) = x.fifof;

    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);

    // Stages (always instantiated)
    let io1 <- mkReconfigurableIOUnit(input_fifos, internal_fifos[0], id, 0);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[0], internal_fifos[1], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 3);

    function isFull(FIFOF#(Tuple2#(ChannelMessage, Bool)) c) = !c.notFull;

    Wire#(Bool) blocked_wire <- mkDWire(False);
    Wire#(Bool) active_wire <- mkDWire(False);

    (* no_implicit_conditions *)
    rule get_blocked;
        let send_fifos = map(get_send_fifo, fifof_to_send_commit);
        let full_units = map(isFull, send_fifos);
        let blocked = pack(full_units) > 0;
        blocked_wire <= blocked;
        active_wire <= io1.active() || mu1.active() || mu2.active() || mu3.active();
    endrule     

    (* no_implicit_conditions *)
    rule set_activity;
        activity <= blocked_wire ? Blocked : active_wire ? Active : Idle;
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
            if (st matches tagged Tag_IO_3META .io_cfg) begin
                io1.set_state(io_cfg.io1);
                mu1.set_state(io_cfg.mu1);
                mu2.set_state(io_cfg.mu2);
                mu3.set_state(io_cfg.mu3);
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
    let output_fifo = internal_fifos[3];
    rule send_out if (!reconfiguring && isValid(id)); 
        let send = map(get_send_fifo, fifof_to_send_commit);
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

    method ActionValue#(Bool) reconfigure_me(ReconfigurableIO_3META_Config new_config);
        $display("Reconfiguring IO_3META to ", fshow(new_config));
        targets <= new_config.targets;
        let new_id = GlobalPortID { sid: new_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_io <- io1.set_new_config(new_config.io1);
        let s_mu1 <- mu1.set_new_config(new_config.mu1);
        let s_mu2 <- mu2.set_new_config(new_config.mu2);
        let s_mu3 <- mu3.set_new_config(new_config.mu3);
        let st = ReconfigurableIO_3META_State {
            io1: s_io, mu1: s_mu1, mu2: s_mu2, mu3: s_mu3
        };
        let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_IO_3META st, id: new_id, ctr: 0 };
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
