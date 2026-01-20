import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;

`ifdef DEBUG_PARTITION `define DEBUG_PARTITION_DISPLAY(args) $display args `else `define DEBUG_PARTITION_DISPLAY(args) if (False) $display args `endif

typedef 4 PARTITION_NUM_INPUTS;
typedef 4 PARTITION_NUM_OUTPUTS;

// Partition
interface Partition_IFC;
    interface RecvCommit#(ChannelMessage) recv_selector;
    interface RecvCommit#(ChannelMessage) recv_inputs;
    interface Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessage))) send_outputs;

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Action set_state(ReconfigurableMetaUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// TODO: Subtract the stop token of the select stream from the partition stream. 
module mkPartition#(
    Bit#(4) stage_position
    ) (Partition_IFC);

    PulseWire reconfiguring <- mkPulseWireOR;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) sel_idx <- mkReg(0);
    Reg#(Vector#(PARTITION_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_idx <- mkReg(replicate(tagged Invalid));
    Reg#(UInt#(TLog#(MAX_PARTITION))) min_sel_idx <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Vector#(2, PulseWire) used_pw <- replicateM(mkPulseWire);
    Wire#(Vector#(PARTITION_NUM_OUTPUTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));
    Reg#(ConfiguredState) configured <- mkConfigReg(NOT_SELECTED);

// 
    Reg#(UInt#(8)) count <- mkReg(0);
// 
    // rule compute if (sel_idx != input_idx &&& allocated && !reconfiguring); 
    //     Vector#(PARTITION_NUM_OUTPUTS, Bool) selected = replicate(False);
    //     Vector#(PARTITION_NUM_OUTPUTS, Bool) enqueue_input_to = replicate(False);
    //     Vector#(PARTITION_NUM_OUTPUTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
// 
    //     for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
    //         if (output_idx[i] matches tagged Valid .v) begin 
    //             selected[v] = True;
    //         end
    //     end
// 
    //     // Partitioning
    //     Bool can_partition = False;
    //     // End Token handling
    //     ChannelMessage output_message = ?; 
    //     if (input_fifo.notEmpty &&& sel_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_EndToken &&& sel_fifo.first.body matches tagged Tag_EndToken) begin 
    //         // TODO: only enqueue end tokens to the proper selected indices (ones where their value is >= min_sel_idx and < min_sel_idx + PARTITION_NUM_OUTPUTS)
    //         output_message = ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id};
    //         can_partition = True;
    //         enqueue_input_to = selected;
    //     end 
// 
    //     else if (
    //         input_fifo.notEmpty &&& sel_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_Data .data &&& sel_fifo.first.body matches tagged Tag_Data .sel_pack
    //         &&& tpl_1(sel_pack) matches tagged Tag_Selector .selector
    //     ) begin 
    //         // Convert numeric selector into a 128-bit one-hot, shift by min_sel_idx,
    //         // then take the low PARTITION_NUM_OUTPUTS bits as the local enqueue mask.
    //         // let sel_bits = tpl_1(sel_pack).Tag_Selector;
    //         // // sel_idx is the truncated (small) index extracted from sel_bits
    //         // Bit#(7) sel_idx = truncate(pack(sel_bits));
// 
    //         // Bit#(128) sel_onehot = 0;
    //         // for (UInt#(32) j = 0; j < 128; j = j + 1) begin
    //         //     if (truncate(j) == unpack(sel_idx)) begin
    //         //         sel_onehot = sel_onehot | (1 << j);
    //         //     end
    //         // end
// 
    //         let sel_mask = tpl_1(sel_pack).Tag_Selector;             // Selector is Bit#(SELW)
    //         Bit#(PARTITION_NUM_OUTPUTS) local_mask = truncate(sel_mask >> min_sel_idx);
    //         enqueue_input_to = unpack(local_mask);
    //         // for (Integer i = 0; i < valueOf(PARTITION_NUM_OUTPUTS); i = i + 1)
    //         //     enqueue_input_to[i] = local_mask[i] == 1'b1;
// 
    //         // let selector_shifted = sel_onehot >> min_sel_idx;
    //         `DEBUG_PARTITION_DISPLAY(("Selector bits: %0b", sel_mask));
    //         `DEBUG_PARTITION_DISPLAY(("local_mask   : %0b", local_mask));
    //         // enqueue_input_to = unpack(truncate(selector_shifted));
    //         // TODO: Modify the stop tokens
    //         output_message = ChannelMessage {body: input_fifo.first.body, id: input_fifo.first.id};
    //         can_partition = True;
    //     end 
// 
    //     
    //     for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
    //         if (enqueue_input_to[i]) begin 
    //             can_partition = can_partition && output_fifos[i].notFull;
    //         end
    //     end 
    //     
    //     `DEBUG_PARTITION_DISPLAY(("Can partition: %b", can_partition));
    //     `DEBUG_PARTITION_DISPLAY(("Enqueue input to: %s", fshow(enqueue_input_to)));
// 
    //     // Partitioning
    //     if (can_partition) begin
    //         for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
    //             if (enqueue_input_to[i]) begin 
    //                 staging[i] = tagged Valid output_message;
    //             end
    //         end
    //     end
// 
    //     // Passthrough
    //     for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
    //         if (!selected[i] &&& i != extend(input_idx) &&& i != extend(sel_idx) &&& input_and_sel_fifo[i].notEmpty) begin 
    //             staging[i] = tagged Valid input_and_sel_fifo[i].first;
    //         end 
    //     end
// 
    //     if (can_partition) begin
    //         used_pw[0].send();  // “input was used”
    //         used_pw[1].send();  // “sel was used”
    //     end
// 
    //     compute_outputs <= staging;
    //     activityWire <= can_partition || (pack(staging) != 0);
    // endrule

    function is_output_idx(idx1, idx2) = isValid(idx2) &&& idx1 == idx2.Valid;

    method Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessage))) send_outputs();
        function SendCommit#(Maybe#(ChannelMessage)) mkSendInterface(Integer i);
            return (interface SendCommit;
                method Action ack();
                    `DEBUG_PARTITION_DISPLAY(("NOT IMPLEMENTED: Acking output %d", i));
                endmethod

                method Maybe#(ChannelMessage) dataout();
                    return tagged Invalid;
                endmethod
            endinterface);
        endfunction

        Vector#(PARTITION_NUM_OUTPUTS, SendCommit#(Maybe#(ChannelMessage))) send_vec = genWith(mkSendInterface);
        return send_vec;
    endmethod

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Partition .x) begin 
            min_sel_idx <= x.min_sel_idx;
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_Flatten FlattenState {};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkPartitionTest (Empty);
    Bit#(4) stage_position = 0;
    let partition <- mkPartition(stage_position);

endmodule
