package Reconfigurable_META_CHAIN_3;

import Types::*; import ActivityTypes::*; import Parameters::*; import Operation::*;
import Vector::*; import List::*;
import ReconfigurableMetaUnit::*;
import ReconfigurationFIFO::*; import Configs::*; import OutputUnit::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Reconfigurable_Any::*;
import StmtFSM::*;
// State typedef moved to Reconfigurable_Any.bsv

/// TODO: Don't allow the thing to resume until the Divider has arrived. There might be old data coming in before.
// This is extremely important.

typedef 3 NUM_STAGES;
typedef TSub#(NUM_STAGES, 1) NUM_PIPE;

interface ReconfigurableMETA_CHAIN_3;
    method ActionValue#(Bool) reconfigure_me(ReconfigurableMETA_CHAIN_3_Config new_config);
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
module mkReconfigurableMETA_CHAIN_3(ReconfigurableMETA_CHAIN_3);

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

    
    Reg#(Maybe#(ChannelMessage)) upcoming_configuration <- mkReg(tagged Invalid);

    // Stages (always instantiated)
    let mu1 <- mkReconfigurableMetaUnit(input_fifos, internal_fifos[0], id, 0);
    let mu2 <- mkReconfigurableMetaUnit(internal_fifos[0], internal_fifos[1], id, 1);
    let mu3 <- mkReconfigurableMetaUnit(internal_fifos[1], internal_fifos[2], id, 2);

    PulseWire reconfiguring <- mkPulseWire;

    function isFull(OutputUnit_IFC c) = c.blocked();

    let active = mu1.active || mu2.active || mu3.active;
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
        let r = blocked_wire ? Blocked : active ? Active : Idle;
        $display("Setting activity to ", fshow(r));
        activity <= r;
    endrule 

    function RecvCommit#(t) get_recv(RecvCommitToFIFOF#(t) x) = x.recv;
    function SendCommit#(Tuple2#(ChannelMessage, Bool)) get_send(OutputUnit_IFC x) = x.send;
    function SendCommit#(StreamID) get_unblock_token_out(FIFOFToSendCommit#(StreamID) x) = x.send;

    function GetConfiguration mkGetConfiguration(Integer i);
        return interface GetConfiguration;
            method ActionValue#(GlobalPortID) get_configuration();
                let f = configuration_send_fifos[i];
                let v = f.first;
                f.deq;
                v.pid = fromInteger(i);
                return v;
            endmethod
        endinterface;
    endfunction

    // Handle configuration/state messages (port 0 only), separate from data forwarding
    rule use_tag_state if (!reconfiguring &&& frominterconnect_fifof[0].fifof.first.body matches tagged Tag_State .st); 
        frominterconnect_fifof[0].fifof.deq;
        upcoming_configuration <= tagged Valid frominterconnect_fifof[0].fifof.first;
    endrule

    rule status;
        $display("Meta Chain Status");
        $display("Current id: ", fshow(id));
        // $display("Element in Configuration fifo: ", fshow(configuration_send_fifos[0].first));
        $display("Can enqueue to configuration fifo: ", fshow(configuration_send_fifos[0].notFull));
        $display("Upcoming configuration: ", fshow(upcoming_configuration));
        $display("Configured: ", fshow(configured));
        $display("Input at [0]: ", fshow(frominterconnect_fifof[0].fifof.first));
        $display("Input at [1]: ", fshow(frominterconnect_fifof[1].fifof.first));
        $display("Input at [2]: ", fshow(frominterconnect_fifof[2].fifof.first));
        $display("Input at [3]: ", fshow(frominterconnect_fifof[3].fifof.first));
    endrule 

    rule disp_configuration_fifo_first;
        $display("First in configuration fifo: ", fshow(configuration_send_fifos[0].first));
    endrule 

    function Bool is_my_divider(RecvCommitToFIFOF#(ChannelMessage) fifo);
        Bool result = False;
        if (fifo.fifof.notEmpty &&& fifo.fifof.first.body matches tagged Tag_Divider &&& id matches tagged Valid .vid &&& fifo.fifof.first.id.sid == vid.sid) begin 
            result = True;
        end
        return result;
    endfunction

    function Bool do_and(Bool a, Bool b);
        return a && b;
    endfunction

    let all_inputs_are_my_divider = fold(do_and, map(is_my_divider, frominterconnect_fifof));

    (*preempts = "use_divider, forward"*)
    rule use_divider if (!reconfiguring &&& all_inputs_are_my_divider);
        $display("All dividers arrived. Using divider");
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            frominterconnect_fifof[i].fifof.deq;
            configuration_send_fifos[i].enq(id.Valid);
        end
        
        if (!configured &&& isValid(upcoming_configuration) &&& upcoming_configuration.Valid.body matches tagged Tag_State .st &&& st matches tagged Tag_META_CHAIN_3 .mc_cfg) begin
            $display("Setting state from prior configuration");
            mu1.set_state(mc_cfg.mu1);
            mu2.set_state(mc_cfg.mu2);
            mu3.set_state(mc_cfg.mu3);
            upcoming_configuration <= tagged Invalid;
            configured <= True;
        end else if (!configured &&& !isValid(upcoming_configuration)) begin
            $display("Setting default config");
            mu1.set_default_config();
            mu2.set_default_config();
            mu3.set_default_config();
            configured <= True;
        end
    endrule

    (* preempts = "use_tag_state, forward" *)
    // Input adaptation (non-state messages)
    rule forward if (!reconfiguring);
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (frominterconnect_fifof[i].fifof.notEmpty) begin 
                if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Divider &&& frominterconnect_fifof[i].fifof.first.id.sid == id.Valid.sid) begin 
                    // Don't put this into the output; use-divider should take care of it.
                end else if (frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Divider &&& frominterconnect_fifof[i].fifof.first.id.sid != id.Valid.sid) begin 
                    $display("Divider id does not match configured id. We'll just drop it.");
                    frominterconnect_fifof[i].fifof.deq;
                end else if (unblock_token_out_fifof[i].fifof.notFull &&& frominterconnect_fifof[i].fifof.first.body matches tagged Tag_Unblock .sid) begin 
                    unblock_token_out_fifof[i].fifof.enq(sid);
                    frominterconnect_fifof[i].fifof.deq;
                end else if (input_fifos[i].notFull) begin 
                    let msg = frominterconnect_fifof[i].fifof.first;
                    frominterconnect_fifof[i].fifof.deq;
                    if (msg.body matches tagged Tag_Data .d &&& isValid(id) &&& msg.id.sid == id.Valid.sid) begin // TODO: This will at some point also have to include Tag_EndToken
                        msg.body = tagged Tag_Inner tuple4(tpl_1(d), tpl_2(d), 0, tpl_3(d));
                    end
                    input_fifos[i].enq(msg);
                end 
            end
        end
    endrule

    // Output adaptation
    let output_fifo = internal_fifos[2];
    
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
                    element = tuple2(ChannelMessage { body: tagged Tag_Data tuple3(tpl_1(data), tpl_2(data), tpl_4(data)), id: targets[i].Valid }, False);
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
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (output_units[i].recv.accept()) begin
                if (i == 0 && isValid(pending_config_msg)) begin
                    pending_config_msg <= tagged Invalid;
                end else begin
                    if (output_fifo[i].notEmpty) begin
                        output_fifo[i].deq;
                    end else begin
                        $display("Output fifo is empty, but it should not be");
                        $fatal(-1);
                    end
                end
            end
        end
    endrule

    rule display_output_first;
        $display("First in output: ", fshow(output_fifo[0].first));
    endrule 

    method ActionValue#(Bool) reconfigure_me(ReconfigurableMETA_CHAIN_3_Config new_config) if (!isValid(pending_config_msg));
        // $display("Reconfiguring META_CHAIN_3 to ", fshow(new_config));
        targets <= new_config.targets;
        let new_id = GlobalPortID { sid: new_config.id, pid: 0 };
        id <= tagged Valid new_id;
        let s_mu1 <- mu1.set_new_config(new_config.mu1);
        let s_mu2 <- mu2.set_new_config(new_config.mu2);
        let s_mu3 <- mu3.set_new_config(new_config.mu3);
        let st = ReconfigurableMETA_CHAIN_3_State {
            mu1: s_mu1, mu2: s_mu2, mu3: s_mu3
        };
        if (id matches tagged Valid .id) begin 
            let cfg_msg = ChannelMessage { body: tagged Tag_State tagged Tag_META_CHAIN_3 st, id: id, ctr: 0 };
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


module mkReconfigurableMETA_CHAIN_3SmokeTest(Empty);
    let g <- mkReconfigurableMETA_CHAIN_3();
    
    rule test;
        $finish(0);
    endrule
endmodule

module mkReconfigurableMETA_CHAIN_CounterTest(Empty);
    let g <- mkReconfigurableMETA_CHAIN_3();
    
    mkAutoFSM(seq
        action
            let x <- g.reconfigure_me(ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 2, max: 10 },
                mu2: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 2 },
                mu3: tagged Valid tagged Tag_Printer PrinterConfig { input_idx: 2 },
                id: StreamID { id: 0, compute_type: ComputeType_MU }
            });
        endaction
        action 
            g.recvs[0].datain(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
        endaction   
        repeat(128) noAction;
    endseq);
endmodule

module mkReconfigurableMETA_CHAIN_CounterReconfigurationTest(Empty);
    let g <- mkReconfigurableMETA_CHAIN_3();

    Reg#(Bit#(8)) res_ctr <- mkReg(0);
    Reg#(Bool) suspended <- mkReg(False);
    FIFOF#(AnyGroupState) old_state <- mkFIFOF;
    FIFOF#(ChannelMessage) inner_data <- mkSizedFIFOF(10);

    Reg#(Bool) got_divider <- mkReg(False);

    let counter_config = ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: 10 },
                mu2: tagged Invalid,
                mu3: tagged Invalid,
                id: StreamID { id: 0, compute_type: ComputeType_MU },
                targets: replicate(tagged Valid GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid: 0 })
            };

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
        rule toss_unblock if (tpl_1(g.sends[i].dataout()).body matches tagged Tag_Unblock .sid);
            $display("Tossing unblock token");
            g.sends[i].ack();
        endrule 
    end

    rule get_state if (tpl_1(g.sends[0].dataout()).body matches tagged Tag_State .state);
        $display("Getting state from old configuration", fshow(state));
        old_state.enq(state);
        g.sends[0].ack();
    endrule 

    rule get_inner if (tpl_1(g.sends[0].dataout()).body matches tagged Tag_Inner .data);
        $display("Getting inner data", fshow(data));
        inner_data.enq(tpl_1(g.sends[0].dataout()));
        g.sends[0].ack();
    endrule 

    rule recv if (!suspended);
        let msg = g.sends[0].dataout();
        if (tpl_1(msg).body matches tagged Tag_Data .data &&& tpl_1(data) matches tagged Tag_Tile .val &&& val == extend(res_ctr)) begin
            res_ctr <= res_ctr + 1;
            $display("Received value: ", fshow(val));
        end else begin
            $display("Fatal: Output does not match expected value. Got output: ", fshow(msg));
            $fatal(1);
        end
        g.sends[0].ack();
    endrule 

    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin 
        rule drain_get_configuration;
            let x <- g.get_configurations[i].get_configuration();
            $display("Drained configuration for port ", i, ": ", fshow(x));
        endrule 
    end

    mkAutoFSM(seq
        action
            let x <- g.reconfigure_me(counter_config);
        endaction
        action 
            g.recvs[0].datain(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
        endaction 
        while (res_ctr < 3) noAction;
        action 
            suspended <= True;
            let _ <- g.reconfigure_me(ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Invalid,
                mu2: tagged Invalid,
                mu3: tagged Invalid
            });
        endaction 
        noAction;
        noAction;
        noAction;
        action 
            let x <- g.reconfigure_me(counter_config);
        endaction 
        repeat (10) noAction;
        par
            action 
                g.recvs[0].datain(ChannelMessage { body: tagged Tag_State old_state.first, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } });
            endaction 
            action 
                if (!g.recvs[0].accept()) begin
                    $display("Fatal: Recv did not accept state. There should not be anything thats blocking the recv.");
                    $fatal(1);
                end
            endaction 
        endpar 
        while (inner_data.notEmpty) 
            par 
            action 
                $display("Piped back message: ", fshow(inner_data.first));
                g.recvs[0].datain(inner_data.first);
            endaction 
            action 
                if (!g.recvs[0].accept()) begin
                    $display("Fatal: Recv did not accept data. There should not be anything thats blocking the recv.");
                    $fatal(1);
                end else begin 
                    inner_data.deq;
                end
            endaction 
            endpar 
        action
            $display("Piped back everything; sending divider");
        endaction 
        while (!got_divider) par
            action 
                g.recvs[0].datain(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } }); 
                $display("Attached divider");
            endaction 
            action 
                if (g.recvs[0].accept()) begin
                    got_divider <= True;
                end else begin 
                    $display("Divider not accepted");
                end     
            endaction 
        endpar 
        action 
            suspended <= False;
            old_state.deq;
        endaction 
        while (res_ctr < 10) noAction;
        $display("SUCCESS: Counter test with reconfiguration passed");
        $finish(0);
    endseq);
endmodule 

// Counter -> Broadcast (outputs 0 and 1) and dequeue just the outputs.
module mkReconfigurableMETA_CHAIN_CounterBroadcastTest(Empty);
    let g <- mkReconfigurableMETA_CHAIN_3();

    // Track what each broadcast leg produced.
    Reg#(Bit#(8)) res0 <- mkReg(0);
    Reg#(Bit#(8)) res1 <- mkReg(0);
    Reg#(Bool) done0 <- mkReg(False);
    Reg#(Bool) done1 <- mkReg(False);

    Integer max_value = 32;

    Reg#(UInt#(32)) cc <- mkReg(0);

    rule increment_cc;
        cc <= cc + 1;
    endrule

    // Drop unblock tokens so they don't clog send side.
    for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
        rule drop_unblock if (tpl_1(g.sends[i].dataout()).body matches tagged Tag_Unblock ._);
            g.sends[i].ack();
        endrule
    end

    // Consume data from output 0.
    rule recv0 if (!done0 &&& cc % 3 == 0 &&& tpl_1(g.sends[0].dataout()).body matches tagged Tag_Data .d);
        if (tpl_1(d) matches tagged Tag_Tile .val &&& val == extend(res0)) begin
            res0 <= res0 + 1;
            if (res0 + 1 == fromInteger(max_value)) done0 <= True;
            $display("Received value0: ", fshow(val));
        end else begin
            $display("Fatal: output0 mismatch: ", fshow(d));
            $fatal(1);
        end
        g.sends[0].ack();
    endrule

    // Consume data from output 1.
    rule recv1 if (!done1 &&& cc % 4 == 0 &&& tpl_1(g.sends[1].dataout()).body matches tagged Tag_Data .d);
        if (tpl_1(d) matches tagged Tag_Tile .val &&& val == extend(res1)) begin
            res1 <= res1 + 1;
            if (res1 + 1 == fromInteger(max_value)) done1 <= True;
            $display("Received value: ", fshow(val));
        end else begin
            $display("Fatal: output1 mismatch: ", fshow(d));
            $fatal(1);
        end
        g.sends[1].ack();
    endrule

    mkAutoFSM(seq
        // Configure: Counter in stage 1, Broadcast in stage 2.
        action
            let _ <- g.reconfigure_me(ReconfigurableMETA_CHAIN_3_Config {
                mu1: tagged Valid tagged Tag_Counter CounterConfig { output_idx: 0, max: fromInteger(max_value) },
                mu2: tagged Valid tagged Tag_Broadcast BroadcastConfig {
                    input_idx: 0,
                    output_idx: cons(tagged Valid 0,
                              cons(tagged Valid 1,
                              cons(tagged Invalid,
                              cons(tagged Invalid, nil)))) // Overwritten below
                },
                mu3: tagged Invalid,
                id: StreamID { id: 0, compute_type: ComputeType_MU },
                targets: replicate(tagged Invalid),
                ready: False
            });
        endaction
        
        // Send divider to finalize configuration and allow counter to emit.
        action
            g.recvs[0].datain(ChannelMessage { body: tagged Tag_Divider, id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }, ctr: 0 });
        endaction
        while (!g.recvs[0].accept()) noAction;

        // Wait until both outputs observed expected sequence 0..3.
        while (!(done0 && done1)) noAction;

        action
            $display("SUCCESS: Counter->Broadcast produced mirrored outputs 0..3 on ports 0 and 1");
            $finish(0);
        endaction
    endseq);
endmodule

endpackage
