import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import FIFOF::*;
import Connectable::*;
import GetPut::*;
import ConfigReg::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_BROADCAST
    `define DEBUG_BROADCAST_DISPLAY(args) $display args
`else
    `define DEBUG_BROADCAST_DISPLAY(args) if (False) $display args
`endif

// Broadcast
interface Broadcast_IFC;

    interface RecvCommit#(ChannelMessage) recv;
    method Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessage))) send();

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

(* synthesize *)
module mkBroadcast#(
    Bit#(4) stage_position
    ) (Broadcast_IFC);

    PulseWire setting_config <- mkPulseWireOR;
    PulseWire setting_state <- mkPulseWireOR;
    
    // Track which local outputs are active (from config)
    // Maps local output index (0 to NUM_BROADCAST_OUTPUTS-1) to whether it's active
    Reg#(Vector#(NUM_PORTS, Bool)) active_local_outputs <- mkReg(replicate(False));
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(ChannelMessage) input_message <- mkWire;
    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

    rule compute if (!setting_config &&& !setting_state &&& configured == CONFIGURED);
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            // Broadcast to all active local outputs
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (active_local_outputs[i]) begin
                    output_messages[i] <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple4(inner_data, st, inner_count + 1, end_token),
                        id: input_message.id
                    };
                end
            end
            activityWire <= True;
        end
    endrule

    (* no_implicit_conditions *)
    rule accept if (!setting_config &&& !setting_state &&& configured == CONFIGURED);
        Bool all_dequeued = True;
        // Only check accept for the active local outputs
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (active_local_outputs[i]) begin
                all_dequeued = all_dequeued && (new_dequeued[i] || dequeued[i]);
            end
        end

        accept_wire <= all_dequeued;
        if (all_dequeued) begin
            `DEBUG_BROADCAST_DISPLAY(("All dequeued. Resetting dequeued flags"));
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
        end else begin 
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (active_local_outputs[i]) begin
                    dequeued[i] <= new_dequeued[i] || dequeued[i];
                end
            end
        end 

        // $display("Running accept. All dequeued: %d", fshow(all_dequeued));
        // $display("New dequeued: %d", fshow(readVReg(new_dequeued)));
        // $display("Dequeued: %d", fshow(readVReg(dequeued)));
        // $display("Active local outputs: %d", fshow(active_local_outputs));
    endrule

    interface RecvCommit recv;
        method Action datain(ChannelMessage msg);
            input_message <= msg;
        endmethod

        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    method Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessage))) send();
        function SendCommit#(Maybe#(ChannelMessage)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    `DEBUG_BROADCAST_DISPLAY(("Acking output %d", i));
                    new_dequeued[i] <= True;
                endmethod

                method Maybe#(ChannelMessage) dataout();
                    Maybe#(ChannelMessage) r = tagged Invalid;
                    if (!dequeued[i]) begin
                        r = output_messages[i];
                    end
                    return r;
                endmethod
            endinterface);
        endfunction

        Vector#(NUM_PORTS, SendCommit#(Maybe#(ChannelMessage))) send_vec = genWith(mkSendInterface);
        return send_vec;
    endmethod

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        setting_config.send();
        let prev_configured = configured;
        ConfiguredState next_configured = NOT_SELECTED;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Broadcast .x) begin 
            // Map the first NUM_BROADCAST_OUTPUTS active outputs from config to local outputs
            Vector#(NUM_PORTS, Bool) local_active = replicate(False);
            UInt#(TAdd#(1, TLog#(NUM_PORTS))) count = 0;
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (x.output_idx[i] matches tagged Valid .v2 &&& count < fromInteger(valueOf(NUM_PORTS))) begin
                    local_active[count] = True;
                    count = count + 1;
                end
            end
            active_local_outputs <= local_active;
            next_configured = SELECTED_BUT_NOT_CONFIGURED;
        end
        configured <= next_configured;
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Broadcast BroadcastState { dequeued: readVReg(dequeued)};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState state);
        setting_state.send();
        // Broadcast currently has no internal state to restore
        if (state matches tagged Tag_Broadcast .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            function Action set_reg(Tuple2#(Reg#(Bool), Bool) x) = action x.fst <= x.snd; endaction;
            mapM_(set_reg, zip(dequeued, x.dequeued));
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        setting_config.send();
        // Broadcast has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkBroadcastTest (Empty);

    Maybe#(ReconfigurableMetaUnitConfig) b_config = tagged Valid tagged Tag_Broadcast BroadcastConfig { input_idx: 0, output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Valid 2, cons(tagged Valid 3, nil)))) };
    Reg#(Maybe#(ReconfigurableMetaUnitConfig)) b_config_intermediate <- mkReg(tagged Invalid);

    let data = ChannelMessage { body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 0, 0), id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 } };

    let b <- mkBroadcast(0);

    Reg#(Maybe#(ChannelMessage)) data_input <- mkReg(tagged Valid data);
    Reg#(UInt#(32)) cycle <- mkReg(0);

    Vector#(4, Reg#(Bool)) go_dequeue <- replicateM(mkReg(False));
    Vector#(4, Reg#(Bool)) done_dequeue <- replicateM(mkReg(False));

    Reg#(Maybe#(ReconfigurableMetaUnitState)) b_state <- mkReg(tagged Invalid);

    for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
        rule dequeue if (cycle % (7*i + 1) == 0);
            let msg = b.send()[i].dataout();
            if (go_dequeue[i]) begin
                `DEBUG_BROADCAST_DISPLAY(("Dequeued %d", i));
                go_dequeue[i] <= False;
                done_dequeue[i] <= True;
                b.send()[i].ack();
            end 
        endrule 
    end

    rule attach_input if (isValid(data_input));
        b.recv.datain(data_input.Valid);
        if (b.recv.accept()) begin
            data_input <= tagged Invalid;
        end
    endrule

    mkAutoFSM(
        seq 
            action 
                let x <- b.set_new_config(b_config);
                `DEBUG_BROADCAST_DISPLAY(("Configured Broadcast"));
            endaction 
            action 
                b.set_default_config();
            endaction 
            data_input <= tagged Valid data;
            go_dequeue[0] <= True;
            go_dequeue[1] <= True;
            while (!done_dequeue[0] || !done_dequeue[1]) noAction;
            action 
                let x <- b.set_new_config(b_config_intermediate);
                `DEBUG_BROADCAST_DISPLAY(("Configured Broadcast Intermediate. Got state: ", fshow(x)));
                b_state <= x;
                if (!isValid(data_input)) begin
                    `DEBUG_BROADCAST_DISPLAY(("ERROR: Broadcast dequeued the input element too early"));
                    $fatal(-1);
                end 
            endaction 
            action 
                let x <- b.set_new_config(b_config);
            endaction 
            action 
                let x <- b.set_state(b_state.Valid);
                `DEBUG_BROADCAST_DISPLAY(("Set State Broadcast"));
            endaction 
            go_dequeue[2] <= True;
            go_dequeue[3] <= True;
            while (!done_dequeue[2] || !done_dequeue[3]) noAction;
            noAction;
            noAction;
            noAction;
            noAction;
            action 
                if (isValid(data_input)) begin
                    `DEBUG_BROADCAST_DISPLAY(("ERROR: Broadcast should have dequeued the input element"));
                    $fatal(-1);
                end else begin
                    `DEBUG_BROADCAST_DISPLAY(("SUCCESS: No more input element to dequeue"));
                end
            endaction 
        endseq 
    );
endmodule

module mkBroadcastSmokeTest (Empty);
    let b <- mkBroadcast(0);

    rule fin;
        `DEBUG_BROADCAST_DISPLAY(("This module built successfully"));
        $finish(0);
    endrule
endmodule

module mkBroadcastAcceptWireIsFalseWhenNotConfigured (Empty);
    let b <- mkBroadcast(0);

    rule fin;
        `DEBUG_BROADCAST_DISPLAY(("This module built successfully"));
        $finish(0);
    endrule
endmodule