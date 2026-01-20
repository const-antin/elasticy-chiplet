import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import StmtFSM::*;
import Connectable::*;

`ifdef DEBUG_PARTITION `define DEBUG_PARTITION_DISPLAY(args) $display args `else `define DEBUG_PARTITION_DISPLAY(args) if (False) $display args `endif

typedef 4 PARTITION_NUM_INPUTS;
typedef 4 PARTITION_NUM_OUTPUTS;

// Partition
interface Partition_IFC;
    interface RecvCommit#(ChannelMessage) recv_selector;
    interface RecvCommit#(ChannelMessage) recv_inputs;
    interface Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessage))) send_outputs;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// TODO: Subtract the stop token of the select stream from the partition stream. 
(* synthesize *)
module mkPartition#(
    Bit#(4) stage_position
    ) (Partition_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;

    Wire#(Vector#(NUM_PORTS, Bool)) active_local_outputs <- mkWire;
    
    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(ChannelMessage) selector_message <- mkWire;

    Vector#(NUM_PORTS, Wire#(Maybe#(ChannelMessage))) output_messages <- replicateM(mkDWire(tagged Invalid));
    Vector#(NUM_PORTS, Wire#(Bool)) new_dequeued <- replicateM(mkDWire(False));
    Vector#(NUM_PORTS, Reg#(Bool)) dequeued <- replicateM(mkConfigReg(False));
    Wire#(Bool) accept_wire <- mkDWire(False);
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);
    Reg#(UInt#(TLog#(MAX_PARTITION))) min_sel_idx <- mkReg(0);

    Wire#(Bool) activityWire <- mkDWire(False);
    
    rule display_compute_condition;
    $display("compute rule conditions: %s", 
        fshow(tuple4(
            !reconfiguring,
            (configured == CONFIGURED),
            input_message.body, 
            selector_message.body
        ))
    );
    endrule 

    rule compute if (!reconfiguring &&& configured == CONFIGURED &&& input_message.body matches tagged Tag_Inner .inner_tuple &&& 
                    selector_message.body matches tagged Tag_Inner .selector_tuple &&& tpl_1(selector_tuple) matches tagged Tag_Selector .selector); 

        $display("Running compute rule");

        let sel_mask = selector;             // Selector is Bit#(SELW)
        Bit#(PARTITION_NUM_OUTPUTS) local_mask = truncate(sel_mask >> min_sel_idx);
        active_local_outputs <= unpack(local_mask);
        `DEBUG_PARTITION_DISPLAY(("Selector bits: %0b", sel_mask));
        `DEBUG_PARTITION_DISPLAY(("local_mask   : %0b", local_mask));
        `DEBUG_PARTITION_DISPLAY(("Enqueue input to: %s", fshow(local_mask)));

        // Partitioning
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (local_mask[i] == 1) begin 
                output_messages[i] <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1, tpl_4(inner_tuple)), 
                    id: input_message.id
                };
            end
        end
    endrule 

    rule accept if (!reconfiguring &&& configured == CONFIGURED);
        Bool all_dequeued = True;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (active_local_outputs[i]) begin
                all_dequeued = all_dequeued && (new_dequeued[i] || dequeued[i]);
            end
        end
        $display("Setting accept_wire to %d", all_dequeued);
        accept_wire <= all_dequeued;

        if (all_dequeued) begin
            `DEBUG_PARTITION_DISPLAY(("All dequeued"));
            function Action set_false(Reg#(Bool) x) = action x <= False; endaction;
            mapM_(set_false, dequeued);
        end else begin 
            for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
                if (active_local_outputs[i]) begin
                    dequeued[i] <= new_dequeued[i] || dequeued[i];
                end
            end
        end 
        activityWire <= pack(readVReg(new_dequeued)) != 0;
    endrule

    interface RecvCommit recv_selector;
        method Action datain(ChannelMessage msg);
            selector_message <= msg;
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface 

    interface RecvCommit recv_inputs;
        method Action datain(ChannelMessage msg);
            input_message <= msg;
        endmethod
        method Bool accept();
            return accept_wire;
        endmethod
    endinterface

    method Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessage))) send_outputs();
        function SendCommit#(Maybe#(ChannelMessage)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    new_dequeued[i] <= True;
                endmethod

                method Maybe#(ChannelMessage) dataout();
                    return output_messages[i];
                endmethod
            endinterface);
        endfunction

        Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessage))) send_vec = genWith(mkSendInterface);
        return send_vec;
    endmethod

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(Maybe#(ReconfigurableMetaUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Partition .x) begin 
            min_sel_idx <= x.min_sel_idx;
            Vector#(NUM_PORTS, Bool) local_active = replicate(False);
            UInt#(TAdd#(1, TLog#(NUM_PORTS))) count = 0;
            for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                if (x.output_idx[i] matches tagged Valid .v &&& count < fromInteger(valueOf(NUM_PORTS))) begin
                    local_active[count] = True;
                    count = count + 1;
                end
            end
            active_local_outputs <= local_active;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin
            state = tagged Valid tagged Tag_Partition PartitionState { dequeued: readVReg(dequeued)};
        end
        return state;
    endmethod

    method Action set_state(ReconfigurableMetaUnitState state);
        reconfiguring.send();
        if (state matches tagged Tag_Partition .x &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            function Action set_reg(Tuple2#(Reg#(Bool), Bool) x) = action x.fst <= x.snd; endaction;
            mapM_(set_reg, zip(dequeued, x.dequeued));
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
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

module mkPartitionTest (Empty);
    Bit#(4) stage_position = 0;
    let partition <- mkPartition(stage_position);

    FIFOF#(ChannelMessage) input_fifo <- mkFIFOF;
    FIFOF#(ChannelMessage) selector_fifo <- mkFIFOF;
    Vector#(PARTITION_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkFIFOF);

    for (Integer i = 0; i < valueOf(PARTITION_NUM_OUTPUTS); i = i + 1) begin
        rule put_output if (partition.send_outputs[i].dataout() matches tagged Valid .msg);
            output_fifos[i].enq(msg);
        endrule
    end

    mkConnection(input_fifo, partition.recv_inputs);
    mkConnection(selector_fifo, partition.recv_selector);

    rule display_output;
        for (Integer i = 0; i < valueOf(PARTITION_NUM_OUTPUTS); i = i + 1) begin
            if (output_fifos[i].notEmpty) begin
                $display("Output %d: %s", i, fshow(output_fifos[i].first));
                output_fifos[i].deq();
            end
        end
    endrule

    mkAutoFSM(seq
        action
            $display("Starting partition test");
        endaction 
        action
            let x <- partition.set_new_config(tagged Valid tagged Tag_Partition PartitionConfig { min_sel_idx: 0, output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Valid 2, cons(tagged Valid 3, nil))))});
            $display("Set config: %s", fshow(x));
        endaction 
        action
            partition.set_default_config();
        endaction 
        action
            $display("Sending input and selector messages");
            input_fifo.enq(ChannelMessage {body: tagged Tag_Inner tuple4(unpack(0), 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}});
            selector_fifo.enq(ChannelMessage {body: tagged Tag_Inner tuple4(unpack(5), 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}});
        endaction
        action
            input_fifo.enq(ChannelMessage {body: tagged Tag_Inner tuple4(unpack(4), 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}});
            selector_fifo.enq(ChannelMessage {body: tagged Tag_Inner tuple4(unpack(5), 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}});
        endaction
        
        await(!input_fifo.notEmpty &&! selector_fifo.notEmpty);
        repeat(512) noAction();
        $display("SUCCESS: Partition dequeued all messages");

    endseq);
endmodule
