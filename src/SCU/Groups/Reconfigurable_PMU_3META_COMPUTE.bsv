package Reconfigurable_PMU_3META_COMPUTE;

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

instance HasStreamID#(ReconfigurablePMU_3META_COMPUTE_Config);
    function StreamID getStreamID(ReconfigurablePMU_3META_COMPUTE_Config x) = x.id;
endinstance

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


typedef 5 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurablePMU_3META_COMPUTE;
    method ActionValue#(Bool) reconfigure_me(ReconfigurablePMU_3META_COMPUTE_Config new_config);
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
module mkReconfigurablePMU_3META_COMPUTE#(Int#(32) x, Int#(32) y)(ReconfigurablePMU_3META_COMPUTE);

    Reg#(NodeState) activity <- mkReg(Idle);

    Vector#(NUM_PORTS, RecvCommitToFIFOF#(ChannelMessage)) frominterconnect_fifof <- replicateM(mkFIFOFToRecvCommitChannelMessage);
    Vector#(NUM_PORTS, FIFOFToSendCommit#(StreamID)) unblock_token_out_fifof <- replicateM(mkFIFOFToSendCommit);

    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) configuration_send_fifos <- replicateM(mkPipelineFIFOF);

    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_STAGES, Vector#(NUM_PORTS, FIFOF#(ChannelMessage))) internal_fifos <- replicateM(replicateM(mkPipelineFIFOF));

    Reg#(Vector#(NUM_PORTS, Maybe#(GlobalPortID))) targets <- mkReg(replicate(tagged Invalid));
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
    Reg#(Maybe#(Tuple2#(ChannelMessage, Bool))) pending_config_msg <- mkReg(tagged Invalid);

    Vector#(NUM_PORTS, OutputUnit_IFC) output_units <- replicateM(mkOutputUnit);

    Vector#(NUM_PORTS, Wire#(Bool)) deq <- replicateM(mkDWire(False));

    // Stages (always instantiated)
    let pmu1 <- mkMemoryUnit(input_fifos, internal_fifos[0], x, y, id, 0);
    let mu1 <- mkReconfigurableMetaUnit(internal_fifos[0], internal_fifos[1], id, 1);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 2);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[2], internal_fifos[3], id, 3);
    let cu1 <- mkReconfigurableComputeUnit(internal_fifos[3], internal_fifos[4], id, 4);

    PulseWire reconfiguring <- mkPulseWire;

    function isFull(OutputUnit_IFC c) = c.blocked();

    let active = pmu1.active || mu1.active || mu2.active || mu3.active || cu1.active;
    Vector#(NUM_PORTS, Bool) full_units = map(isFull, output_units);
    Bool blocked = pack(full_units) > 0;
    Wire#(Bool) blocked_wire <- mkDWire(False);

    Reg#(Bool) configured <- mkReg(False);

    (* no_implicit_conditions *)
    rule get_blocked;
        blocked_wire <= blocked;
    endrule     

    (* no_implicit_conditions *)
    rule set_activity;
        activity <= blocked_wire ? Blocked : active ? Active : Idle;
    endrule 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(Tuple2#(ChannelMessage, Bool)) get_send(OutputUnit_IFC x) = x.send;
    function SendCommit#(StreamID) get_unblock_token_out(FIFOFToSendCommit#(StreamID) x) = x.send;

    function GetConfiguration mkGetConfiguration(Integer i);
        return interface GetConfiguration;
            method ActionValue#(GlobalPortID) get_configuration();
                FIFOF#(GlobalPortID) f = configuration_send_fifos[i];
                let v = f.first;
                f.deq;
                v.pid = fromInteger(i);
                return v;
            endmethod
        endinterface;
    endfunction

    // Handle configuration/state messages (port 0 only), separate from data forwarding
    (* preempts = "use_tag_state, forward" *)
    rule use_tag_state if (!reconfiguring &&& frominterconnect_fifof[0].fifof.first.body matches tagged Tag_State .st); 
        frominterconnect_fifof[0].fifof.deq;
        if (st matches tagged Tag_PMU_3META_COMPUTE .pm_cfg) begin
            pmu1.set_state(pm_cfg.pmu1);
            mu1.set_state(pm_cfg.mu1);
            mu2.set_state(pm_cfg.mu2);
            mu3.set_state(pm_cfg.mu3);
            cu1.set_state(pm_cfg.cu1);
            configured <= True;
        end
    endrule

    (*preempts = "use_divider, forward"*)
    rule use_divider if (!reconfiguring &&& frominterconnect_fifof[0].fifof.first.body matches tagged Tag_Divider);
        frominterconnect_fifof[0].fifof.deq;
        if (isValid(id)) begin
            configuration_send_fifos[0].enq(id.Valid);
        end
        if (!configured) begin
            pmu1.set_default_config();
            mu1.set_default_config();
            mu2.set_default_config();
            mu3.set_default_config();
            cu1.set_default_config();
            configured <= True;
        end
    endrule

    // Input adaptation (non-state messages)
    rule forward if (!reconfiguring);
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (frominterconnect_fifof[i].fifof.notEmpty) begin 
                if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Divider) begin 
                    if (configuration_send_fifos[i].notFull) begin 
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
                        msg.body = tagged Tag_Inner tuple3(tpl_1(d), tpl_2(d), 0);
                    end
                    input_fifos[i].enq(msg);
                end 
            end
        end
    endrule 

    // Output adaptation
    let output_fifo = internal_fifos[4];
    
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
                    element = tuple2(ChannelMessage { body: tagged Tag_Data tuple2(tpl_1(data), tpl_2(data)), id: targets[i].Valid }, False);
                end else begin 
                    element = tuple2(output_fifo[i].first, True);
                end 
                output_units[i].recv.datain(element);
            end 
        end
    endrule 

    rule accept_deq;
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (deq[i]) begin 
                if (i == 0 && isValid(pending_config_msg)) begin 
                    pending_config_msg <= tagged Invalid;
                end else begin 
                    output_fifo[i].deq;
                end
            end
        end
    endrule

    method ActionValue#(Bool) reconfigure_me(ReconfigurablePMU_3META_COMPUTE_Config new_config) if (!isValid(pending_config_msg));
        $display("Reconfiguring PMU_3META_COMPUTE to ", fshow(new_config));
        targets <= new_config.targets;
        let new_id = GlobalPortID { sid: new_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_pmu <- pmu1.set_new_config(new_config.pmu1);
        let s_mu1 <- mu1.set_new_config(new_config.mu1);
        let s_mu2 <- mu2.set_new_config(new_config.mu2);
        let s_mu3 <- mu3.set_new_config(new_config.mu3);
        let s_cu <- cu1.set_new_config(new_config.cu1);
        let st = ReconfigurablePMU_3META_COMPUTE_State {
            pmu1: s_pmu, mu1: s_mu1, mu2: s_mu2, mu3: s_mu3, cu1: s_cu
        };
        if (id matches tagged Valid .id) begin 
            let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_PMU_3META_COMPUTE st, id: id, ctr: 0 };
            pending_config_msg <= tagged Valid tuple2(cfg_msg, True);
        end 

        Vector#(NUM_PORTS, Bool) blocked_units = replicate(False);
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
            let not_blocked <- output_units[i].reconfigure(new_id.sid, new_config.targets[i]);
            blocked_units[i] = !not_blocked;
        end

        reconfiguring.send();
        configured <= False;
        return pack(blocked_units) > 0;
    endmethod 
    
    interface recvs = map(get_recv, frominterconnect_fifof);
    interface sends = map(get_send, output_units);
    interface unblock_token_out = map(get_unblock_token_out, unblock_token_out_fifof);
    interface get_configurations = genWith(mkGetConfiguration);

    method NodeState get_activity() = activity;
endmodule


module mkEmptyPMU_3META_COMPUTE(ReconfigurablePMU_3META_COMPUTE);
    let g <- mkReconfigurablePMU_3META_COMPUTE(0, 0);
    return g;
endmodule

endpackage
