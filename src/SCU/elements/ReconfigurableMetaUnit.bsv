import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import PreemptionTable::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;

typedef 4 REPEAT_STATIC_INPUTS;
typedef 4 REPEAT_STATIC_OUTPUTS;
typedef 4 BROADCAST_NUM_INPUTS;
typedef 4 BROADCAST_NUM_OUTPUTS;
typedef 4 FLATTEN_NUM_INPUTS;
typedef 4 FLATTEN_NUM_OUTPUTS;
typedef 4 PROMOTE_NUM_INPUTS;
typedef 4 PROMOTE_NUM_OUTPUTS;
typedef 4 PARTITION_NUM_INPUTS;
typedef 4 PARTITION_NUM_OUTPUTS;
typedef 4 ACCUM_RETILE_NUM_INPUTS;
typedef 4 ACCUM_RETILE_NUM_OUTPUTS;
typedef 4 ACCUM_TILED_RETILE_NUM_INPUTS;
typedef 4 ACCUM_TILED_RETILE_NUM_OUTPUTS;
typedef 4 TILED_RETILE_STREAMIFY_NUM_INPUTS;
typedef 4 TILED_RETILE_STREAMIFY_NUM_OUTPUTS;

typedef enum {
    AccumRetile_Selected,
    Broadcast_Selected,
    Flatten_Selected,
    Partition_Selected,
    Promote_Selected,
    Reassemble_Selected,
    RepeatStatic_Selected,
    TiledReshape_Selected,
    TiledRetileStreamify_Selected,
    Counter_Selected,
    Printer_Selected,
    None_Selected
} SelectedMU deriving (Bits, Eq, FShow);

function Action print_debug(UInt#(64) cycle_count, String module_name);
    return action 
        if (valueOf(PRINT_DEBUG_OPERATION) == 1) begin 
            $display("[Cycle %d] Module %s active", cycle_count, module_name);
        end 
    endaction;
endfunction

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

function Action enq(Put#(ChannelMessage) x, ChannelMessageBody d, String m, UInt#(64) cc, UInt#(TLog#(NUM_PORTS)) port_, GlobalPortID target);
    return action if (valueOf(PRINT_ENQUEUE) == 1) begin
        if (d matches tagged Tag_Data .current) begin 
            $display("[Cycle %d] Module %s enqueued to port %d, Data: ", cc, m, port_, fshow(current));
        end else begin
            $display("[Cycle %d] Module %s enqueued to port %d, Data: ", cc, m, port_, fshow(d));
        end
    end
    x.put(ChannelMessage{body: d, id: target});
    endaction;
endfunction

// Definition of the actual meta-units 
interface AccumRetile_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

// Accum-Retile
module mkAccumRetile#(
    Vector#(ACCUM_RETILE_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_RETILE_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (AccumRetile_IFC);

    let allocated = selected_mu == AccumRetile_Selected;
    Reg#(StopToken) rank <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;

    Reg#(Tile) acc <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule compute if (allocated && !reconfiguring);
        // Handle input for selected slot
        if (input_fifos[input_idx].notEmpty &&& output_fifos[output_idx].notFull) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, inner_count, st} = inner_tuple;
                if (inner_data matches tagged Tag_Tile .tile) begin
                    let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
                    let novel = tile << (fromInteger(shift) * col_ptr);
                    let newtile = acc | novel;

                    if (col_ptr + 1 == fromInteger(valueOf(TILE_SIZE)) || st >= rank) begin
                        if (st < rank) begin
                            $display("Received new tile to accumulate, but tile already is bigger than hardware tile size!");
                            $finish(-1);
                        end
                        col_ptr <= 0;
                        acc <= 0;
                        let out_rank = st - rank;
                        compute_output <= tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple3(tagged Tag_Tile newtile, inner_count, unpack(zeroExtend(stage_position)) + 1),
                            id: inmsg.id
                        };
                        input_used <= True;
                        activityWire <= True;
                    end else begin
                        col_ptr <= col_ptr + 1;
                        acc <= newtile;
                        input_used <= True;
                        activityWire <= True;
                    end
                end
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: inmsg.id
                };
                input_used <= True;
                activityWire <= True;
            end
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond2_val) begin
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != input_idx &&& truncate(i) != output_idx) begin 
                        let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: input_fifos[i].first.id
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .x) begin 
            rank <= x.rank; input_idx <= x.input_idx; output_idx <= x.output_idx;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .s) begin 
                acc <= s.acc;
                col_ptr <= s.col_ptr;
            end else begin 
                acc <= 0;
                col_ptr <= 0;
            end 
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_AccumRetile AccumRetileState {acc: acc, col_ptr: col_ptr};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Broadcast
interface Broadcast_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkBroadcast#( // TODO: Still do the broadcast 
    Vector#(BROADCAST_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(BROADCAST_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Broadcast_IFC);

    let allocated = selected_mu == Broadcast_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(Vector#(BROADCAST_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_idx <- mkReg(replicate(tagged Invalid));
    
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    rule compute if (allocated && !reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) enqueue_to = replicate(False);
        Bool can_enqueue = True;

        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (findElem(tagged Valid truncate(i), output_idx) matches tagged Valid .v) begin 
                enqueue_to[i] = True;
                can_enqueue = can_enqueue && output_fifos[i].notFull;
            end
        end

        // Handle broadcast input
        if (input_fifos[input_idx].notEmpty &&& can_enqueue) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, inner_count, st} = inner_tuple;
                for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                    if (enqueue_to[i]) begin
                        staging[i] = tagged Valid ChannelMessage {
                            body: tagged Tag_Inner tuple3(inner_data, inner_count, unpack(zeroExtend(stage_position)) + 1),
                            id: inmsg.id
                        };
                    end
                end
                input_used <= True;
                activityWire <= True;
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
                    if (enqueue_to[i]) begin
                        staging[i] = tagged Valid ChannelMessage {
                            body: tagged Tag_EndToken,
                            id: inmsg.id
                        };
                    end
                end
                input_used <= True;
                activityWire <= True;
            end
        end

        // Forwarding of other signals
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            if (!enqueue_to[i] &&& i != extend(input_idx) &&& input_fifos[i].notEmpty) begin
                let imsg = input_fifos[i].first;
                if (imsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& imsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    // Increment stage and pass through
                    let {inner_data, inner_count, st} = inner_tuple;
                    staging[i] = tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple3(inner_data, inner_count, unpack(zeroExtend(stage_position)) + 1),
                        id: imsg.id
                    };
                    activityWire <= True;
                end else begin
                    // Pass through all other data
                    staging[i] = tagged Valid imsg;
                    activityWire <= True;
                end
            end
        end

        compute_outputs <= staging;
    endrule

    rule passthrough if (allocated && !reconfiguring);
        Vector#(NUM_PORTS, Bool) enqueue_to = replicate(False);
        for (UInt#(32) j = 0; j < fromInteger(valueOf(NUM_PORTS)); j = j + 1) begin 
            if (findElem(tagged Valid truncate(j), output_idx) matches tagged Valid .v) begin 
                enqueue_to[j] = True;
            end
        end
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (compute_outputs[i] matches tagged Valid .msg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(msg);
                end
                if (cond2_val &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end else if (i != extend(input_idx) &&& !enqueue_to[i] &&& compute_outputs[i] matches tagged Valid .msg &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end
            end else 
            if (i != extend(input_idx) &&& !enqueue_to[i] &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: input_fifos[i].first.id
                    };
                    output_fifos[i].enq(outmsg);
                    input_fifos[i].deq;
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Broadcast .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Broadcast BroadcastState {};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Flatten
interface Flatten_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkFlatten#(
    Vector#(FLATTEN_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(FLATTEN_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Flatten_IFC);
    let allocated = selected_mu == Flatten_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    PulseWire reconfiguring <- mkPulseWire;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule compute if (allocated && !reconfiguring);
        // Handle input for selected slot
        if (input_fifos[input_idx].notEmpty &&& output_fifos[output_idx].notFull) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, inner_count, st} = inner_tuple;
                
                StopToken out_st;
                if (st == rank) begin
                    out_st = st - 1;
                end else if (st > rank) begin
                    out_st = st - 1;
                end else begin
                    out_st = st;
                end

                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple3(inner_data, inner_count, unpack(zeroExtend(stage_position)) + 1),
                    id: inmsg.id
                };
                input_used <= True;
                activityWire <= True;
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: inmsg.id
                };
                input_used <= True;
                activityWire <= True;
            end
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond2_val) begin
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != input_idx &&& truncate(i) != output_idx) begin 
                        let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: input_fifos[i].first.id
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Flatten .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; rank <= x.rank;
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Flatten FlattenState{};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Partition
interface Partition_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

// TODO: Subtract the stop token of the select stream from the partition stream. 
module mkPartition#(
    Vector#(PARTITION_NUM_INPUTS, FIFOF#(ChannelMessage)) input_and_sel_fifo, 
    Vector#(PARTITION_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu
    ) (Partition_IFC);

    let allocated = selected_mu == Partition_Selected;
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) sel_idx <- mkReg(0);
    Reg#(Vector#(PARTITION_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_idx <- mkReg(replicate(tagged Invalid));
    Reg#(UInt#(TLog#(MAX_PARTITION))) min_sel_idx <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Vector#(2, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(PARTITION_NUM_OUTPUTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    let input_fifo = input_and_sel_fifo[input_idx];
    let sel_fifo = input_and_sel_fifo[sel_idx];

    Reg#(UInt#(8)) count <- mkReg(0);

    rule compute if (sel_idx != input_idx &&& allocated && !reconfiguring); 
        Vector#(PARTITION_NUM_OUTPUTS, Bool) selected = replicate(False);
        Vector#(PARTITION_NUM_OUTPUTS, Bool) enqueue_input_to = replicate(False);
        Vector#(PARTITION_NUM_OUTPUTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);

        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (output_idx[i] matches tagged Valid .v) begin 
                selected[v] = True;
            end
        end

        // Partitioning
        Bool can_partition = True;
        // End Token handling
        ChannelMessage output_message = ?; 
        if (input_fifo.notEmpty &&& sel_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_EndToken &&& sel_fifo.first.body matches tagged Tag_EndToken) begin 
            output_message = ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id};
            can_partition = True;
            enqueue_input_to = selected;
        end 

        else if (
            input_fifo.notEmpty &&& sel_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_EndToken &&& sel_fifo.first.body matches tagged Tag_Data .selected
            &&& tpl_1(selected) matches tagged Tag_Selector .selector
        ) begin 
            enqueue_input_to = unpack(truncate(pack(selector)));
            // TODO: Modify the stop tokens
            output_message = ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(selected), tpl_2(sel_fifo.first.body.Tag_Data)), id: input_fifo.first.id};
            can_partition = True;
        end 

        
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (enqueue_input_to[i]) begin 
                can_partition = can_partition && output_fifos[i].notFull;
            end
        end 
        
        $display("Can partition: %b", can_partition);
        $display("Enqueue input to: %s", fshow(enqueue_input_to));

        // Partitioning
        if (can_partition) begin
            for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
                if (enqueue_input_to[i]) begin 
                    staging[i] = tagged Valid output_message;
                end
            end
        end

        // Passthrough
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (!selected[i] &&& i != extend(input_idx) &&& i != extend(sel_idx) &&& input_and_sel_fifo[i].notEmpty) begin 
                staging[i] = tagged Valid input_and_sel_fifo[i].first;
            end 
        end

        if (can_partition) begin
            input_used[0] <= True;
            input_used[1] <= True;
        end

        compute_outputs <= staging;
        activityWire <= can_partition || (pack(staging) != 0);
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            Bool cond3_val = False;
            if (compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used[0]) cond2_val = True;
            if (truncate(i) == sel_idx &&& input_used[1]) cond3_val = True;
            let combined_cond = cond1_val || cond2_val || cond3_val;
            if (combined_cond) begin 
                if (compute_outputs[i] matches tagged Valid .msg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(msg);
                end
                if (cond2_val &&& input_and_sel_fifo[input_idx].notEmpty) begin
                    input_and_sel_fifo[input_idx].deq;
                end
                if (cond3_val &&& input_and_sel_fifo[sel_idx].notEmpty) begin
                    input_and_sel_fifo[sel_idx].deq;
                end
                if (i != extend(input_idx) &&& i != extend(sel_idx) &&& compute_outputs[i] matches tagged Valid .msg &&& input_and_sel_fifo[i].notEmpty) begin
                    input_and_sel_fifo[i].deq;
                end
            end else 
            if (i != extend(input_idx) &&& i != extend(sel_idx) &&& input_and_sel_fifo[i].notEmpty &&& output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_and_sel_fifo[i].first); // passthrough input to output
                input_and_sel_fifo[i].deq;
            end 
        end 
    endrule 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Partition .x) begin 
            input_idx <= x.input_idx; sel_idx <= x.sel_idx; output_idx <= x.output_idx; min_sel_idx <= x.min_sel_idx;
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Flatten FlattenState {};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkPartitionTest (Empty);
    let in_fifos <- replicateM(mkFIFOF);
    let out_fifos <- replicateM(mkFIFOF);
    Reg#(SelectedMU) selected_mu <- mkReg(Partition_Selected);
    let partition <- mkPartition(in_fifos, out_fifos, selected_mu);

endmodule

// Promote
interface Promote_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkPromote#(
    Vector#(PROMOTE_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(PROMOTE_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Promote_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == Promote_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
        
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule compute if (allocated && !reconfiguring);
        // Handle input for selected slot
        if (input_fifos[input_idx].notEmpty &&& output_fifos[output_idx].notFull) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, inner_count, st} = inner_tuple;
                let st_out = (st >= rank) ? st + 1 : st;
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple3(inner_data, inner_count, unpack(zeroExtend(stage_position)) + 1),
                    id: inmsg.id
                };
                input_used <= True;
                activityWire <= True;
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: inmsg.id
                };
                input_used <= True;
                activityWire <= True;
            end
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond2_val) begin
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != input_idx &&& truncate(i) != output_idx) begin 
                        let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: input_fifos[i].first.id
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Promote .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; rank <= x.rank;
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Promote PromoteState {};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Reassemble
interface Reassemble_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkReassemble#(
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessage)) input_and_sel_fifos, 
    Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Reassemble_IFC);
    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == Reassemble_Selected;
    Reg#(Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) input_idx <- mkReg(replicate(tagged Invalid));
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) num_inputs <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) sel_fifo_idx <- mkReg(0);
    Reg#(UInt#(8)) idx_lo <- mkReg(0);
    Reg#(UInt#(8)) idx_hi <- mkReg(0);
    Reg#(Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION)))) partition_indices <- mkReg(replicate(0));
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Vector#(REASSEMBLE_MAX_NUM_INPUTS, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    function sel_fifo = input_and_sel_fifos[sel_fifo_idx];

    let input_fifos = input_and_sel_fifos;

    rule compute if (allocated && !reconfiguring);
        Vector#(REASSEMBLE_MAX_NUM_INPUTS, Bool) selected_inputs = replicate(False);
        Vector#(REASSEMBLE_MAX_NUM_INPUTS, Bool) do_dequeue = replicate(False);
        Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);

        for (UInt#(32) i = 0; i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); i = i + 1) begin
            if (input_idx[i] matches tagged Valid .v) begin
                selected_inputs[v] = True;
            end 
        end

        // Actually do the reassemble
        if (sel_fifo.notEmpty &&& sel_fifo.first.body matches tagged Tag_Data {.selected_pack, .st}) begin
            Bit#(REASSEMBLE_MAX_NUM_INPUTS) selected = truncate(selected_pack.Tag_Selector);
            if (input_fifos[input_idx[selected].Valid].notEmpty &&& input_fifos[input_idx[selected].Valid].first.body matches tagged Tag_Data .data &&& selected_inputs[input_idx[selected].Valid] &&& sel_fifo_idx != input_idx[selected].Valid) begin 
                if (output_fifos[output_idx].notFull) begin 
                    staging[output_idx] = tagged Valid input_fifos[input_idx[selected].Valid].first;
                    do_dequeue[input_idx[selected].Valid] = True;
                    do_dequeue[sel_fifo_idx] = True;
                end 
            end 
        end 

        // End token handling
        else if (sel_fifo.notEmpty &&& sel_fifo.first.body matches tagged Tag_EndToken) begin 
            Bool can_dequeue = True;
            for (UInt#(32) i = 0; i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); i = i + 1) begin 
                if (i != extend(sel_fifo_idx) &&& selected_inputs[i]) begin 
                    can_dequeue = can_dequeue && input_fifos[i].notEmpty;
                end 
            end 
            for (UInt#(32) i = 0; i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); i = i + 1) begin 
                if (i != extend(sel_fifo_idx) &&& can_dequeue &&& input_fifos[i].notEmpty) begin 
                    do_dequeue[i] = True;
                end 
                do_dequeue[sel_fifo_idx] = True;
            end 
        end 

        // Forwarding of non-selected inputs
        for (UInt#(32) i = 0; i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); i = i + 1) begin 
            if (!selected_inputs[i] &&& i != extend(output_idx) &&& i != extend(sel_fifo_idx) &&& input_fifos[i].notEmpty) begin 
                staging[i] = tagged Valid input_fifos[i].first;
            end
        end

        input_used <= do_dequeue;
        compute_outputs <= staging;
        activityWire <= (pack(do_dequeue) != 0) || (pack(staging) != 0);
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_OUTPUTS)) &&& compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)) &&& input_used[i]) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (cond1_val &&& i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_OUTPUTS)) &&& compute_outputs[i] matches tagged Valid .msg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(msg);
                end
                if (cond2_val &&& i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)) &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end
            end else 
            if (i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)) &&& i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_OUTPUTS)) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: input_fifos[i].first.id
                    };
                    output_fifos[i].enq(outmsg);
                    input_fifos[i].deq;
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule
    
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        // TODO: Implement allocate
        let x = $display("Reassemble implementation is presently wrong. TODO: Incorporate changes from commit ad1b33efff76a2b008abb20b6d0374a217afb0c8");
        let y = $finish(-1);
        return tagged Invalid;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkReassembleTest (Empty);
    let in_fifos <- replicateM(mkFIFOF);
    let out_fifos <- replicateM(mkFIFOF);
    Reg#(SelectedMU) selected_mu <- mkReg(Reassemble_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    Bit#(4) stage_position = 0;
    let reassemble <- mkReassemble(in_fifos, out_fifos, selected_mu, my_id, stage_position);
endmodule
// RepeatStatic
interface RepeatStatic_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkRepeatStatic#(
    Vector#(REPEAT_STATIC_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(REPEAT_STATIC_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (RepeatStatic_IFC);
    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == RepeatStatic_Selected;
    
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    Reg#(UInt#(8)) num_repeats <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Reg#(UInt#(8)) count <- mkReg(0);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule compute if (allocated && !reconfiguring);
        // Handle input for selected slot
        if (input_fifos[input_idx].notEmpty &&& output_fifos[output_idx].notFull &&& count < unpack(pack(num_repeats))) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, inner_count, st} = inner_tuple;
                Data to_send = inner_data;
                StopToken out_st;
                
                if (count == unpack(pack(num_repeats)) - 1) begin
                    if (to_send matches tagged Tag_Ref .r) begin
                        to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                    end
                    out_st = st + 1;
                end else begin 
                    if (to_send matches tagged Tag_Ref .r) begin
                        to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                    end
                    out_st = 0;
                end

                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple3(to_send, inner_count, unpack(zeroExtend(stage_position)) + 1),
                    id: inmsg.id
                };
                count <= count + 1;
                activityWire <= True;
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: inmsg.id
                };
                count <= 0;
                input_used <= True;
                activityWire <= True;
            end
        end

        // Dequeue input when count reaches num_repeats
        if (count == unpack(pack(num_repeats)) &&& input_fifos[input_idx].notEmpty) begin
            input_used <= True;
            count <= 0;
            activityWire <= True;
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond2_val) begin
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != input_idx &&& truncate(i) != output_idx) begin 
                        let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: input_fifos[i].first.id
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RepeatStatic .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; num_repeats <= x.num_repeats;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RepeatStatic .j) begin 
                count <= j.count;
            end else begin 
                count <= 0;
            end 
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_RepeatStatic RepeatStaticState {count: count};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

endmodule

// TiledReshape
interface TileReshape_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface
// Reshape of Rank 3 with tile-size padding
module mkTiledReshape#(
    Vector#(ACCUM_TILED_RETILE_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_TILED_RETILE_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (TileReshape_IFC);

    let allocated = selected_mu == TiledReshape_Selected;
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(UInt#(8)) chunk_size <- mkRegU;
    Reg#(UInt#(8)) num_cols <- mkRegU;
    Reg#(UInt#(8)) num_rows <- mkRegU;
    Reg#(Maybe#(Scalar)) pad_value <- mkRegU;

    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;

    Reg#(UInt#(8)) count_this_rank <- mkRegU;
    Reg#(UInt#(8)) row_this_rank <- mkRegU;
    Reg#(UInt#(8)) col_this_rank <- mkRegU;
    Reg#(Bool) started_padding <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    rule compute if (allocated && !reconfiguring);
        if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_Data .current) begin
            $display("Reshape: input: %s", fshow(current));
            $display("Col this rank: %d, Row this rank: %d, count: %d", col_this_rank, row_this_rank, count_this_rank);

            let col = col_this_rank;
            let row = row_this_rank;
            let count = count_this_rank;
            
            let st = tpl_2(current);

            if (st == 0) begin 
                col_this_rank <= col_this_rank + 1;
                if (col + 1 >= num_cols) begin 
                    $display("Col overflow");
                    $finish(-1);
                end 
            end else if (st == 1) begin
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                if (col != num_cols) begin 
                    $display("Reshape: Error: Tokens until rank 1 did not shape a tile.");
                    $finish(-1);
                end
                if ((row + 1) >= num_rows) begin 
                    $display("Reshape: Row overflow");
                    $finish(-1);
                end 
            end 
            
            if (st < 2) begin 
                compute_output <= tagged Valid ChannelMessage {body: input_fifo.first.body, id: input_fifo.first.id};
                input_used <= True;
                activityWire <= True;
            end else if (st == 2) begin 
                if (col + 1 != num_cols || row + 1 != num_rows) begin 
                    $display("invalid st2");
                    $finish(-1);
                end
                row_this_rank <= 0;
                col_this_rank <= 0;

                let st_ = tpl_2(current);
                if (count_this_rank + 1 == chunk_size) begin
                    st_ = st_ + 1;
                    count_this_rank <= 0;
                end else begin 
                    count_this_rank <= count_this_rank + 1;
                end 
                compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(current), st_), id: input_fifo.first.id};
                input_used <= True;
                activityWire <= True;
            end else begin
                let el = input_fifo.first.body.Tag_Data;
                if (started_padding) begin 
                    if (pad_value matches tagged Valid .v) begin 
                        let bv_packed = pack(replicate(pad_value.Valid));
                        el = tuple2(tagged Tag_Tile bv_packed, 0);
                    end else begin 
                        $display("Would have to pad, but don't have pad value");
                        $finish(-1);
                    end 
                end
                if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                    col_this_rank <= 0;
                    row_this_rank <= 0;
                    if (count + 1 == chunk_size) begin 
                        compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), tpl_2(current) + 1), id: input_fifo.first.id};
                        count_this_rank <= 0;
                        started_padding <= False;
                        input_used <= True;
                        activityWire <= True;
                    end else begin 
                        compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 2), id: input_fifo.first.id};
                        count_this_rank <= count + 1;
                        started_padding <= True;
                        input_used <= True;
                        activityWire <= True;
                    end 
                end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 1), id: input_fifo.first.id};
                    col_this_rank <= col_this_rank + 1;
                    row_this_rank <= row_this_rank + 1;
                    started_padding <= True;
                    input_used <= True;
                    activityWire <= True;
                end else if (col_this_rank + 1 < num_cols) begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 0), id: input_fifo.first.id};
                    col_this_rank <= col_this_rank + 1;
                    started_padding <= True;
                    input_used <= True;
                    activityWire <= True;
                end else begin 
                    $display("Reshape: Invalid case");
                    $finish(-1);
                end 
            end 
        end
        else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank >= 0) begin 
            let count = count_this_rank;
            let bv_packed = pack(replicate(pad_value.Valid));
            let el = tuple2(tagged Tag_Tile bv_packed, 0);

            if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                col_this_rank <= 0;
                row_this_rank <= 0;
                if (count + 1 == chunk_size) begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 3), id: input_fifo.first.id};
                    count_this_rank <= 0;
                    input_used <= True;
                    activityWire <= True;
                end else begin 
                    compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 2), id: input_fifo.first.id};
                    count_this_rank <= count + 1;
                    input_used <= True;
                    activityWire <= True;
                end 
            end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 1), id: input_fifo.first.id};
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                input_used <= True;
                activityWire <= True;
            end else if (col_this_rank + 1 < num_cols) begin 
                compute_output <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 0), id: input_fifo.first.id};
                col_this_rank <= col_this_rank + 1;
                input_used <= True;
                activityWire <= True;
            end else begin 
                $display("Reshape: Invalid case");
                $finish(-1);
            end 
        end 
        else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank == 0) begin 
            compute_output <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id};
            input_used <= True;
            activityWire <= True;
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond2_val) begin
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    // This is a message for this compute unit - only passthrough if not on input/output ports
                    if (truncate(i) != input_idx &&& truncate(i) != output_idx) begin 
                        let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: input_fifos[i].first.id
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_TiledReshape .x) begin 
            chunk_size <= x.chunk_size; num_cols <= x.num_cols; num_rows <= x.num_rows; pad_value <= x.pad_value;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_TiledReshape .s) begin 
                col_this_rank <= s.col_this_rank;
                count_this_rank <= s.count_this_rank;
                row_this_rank <= s.row_this_rank;
                started_padding <= s.started_padding;
            end else begin
                count_this_rank <= 0;
                row_this_rank <= 0;
                col_this_rank <= 0;
                started_padding <= False;
            end 
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_TiledReshape TiledReshapeState {
                col_this_rank: col_this_rank,
                count_this_rank: count_this_rank,
                row_this_rank: row_this_rank,
                started_padding: started_padding
            };
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkTiledReshapeTest (Empty);
    let in_fifos <- replicateM(mkFIFOF);
    let out_fifos <- replicateM(mkFIFOF);
    Reg#(SelectedMU) selected_mu <- mkReg(TiledReshape_Selected);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkRegU;
    Bit#(4) stage_position = 0;
    let tiledreshape <- mkTiledReshape(in_fifos, out_fifos, selected_mu, my_id, stage_position);
endmodule

// TiledRetileStreamify
interface TiledRetileStreamify_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkTiledRetileStreamify#(
    Vector#(TILED_RETILE_STREAMIFY_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(TILED_RETILE_STREAMIFY_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (TiledRetileStreamify_IFC);
    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == TiledRetileStreamify_Selected;
    Reg#(Bool) filter_mask <- mkRegU;
    Reg#(Bool) split_row <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx <- mkReg(0);
    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule compute if (allocated && !reconfiguring);
        // Handle input for selected slot
        if (input_fifos[input_idx].notEmpty &&& output_fifos[output_idx].notFull) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                let {inner_data, inner_count, st_in} = inner_tuple;
                if (inner_data matches tagged Tag_Tile .in_tile) begin
                    let st = st_in;

                    if (st_in >= 2) begin 
                        col_idx <= 0;
                        st = st; // this does not have to be promoted, since marker already says "this is end of tile"
                    end else if (st_in == 1) begin 
                        let next_col_idx = (col_idx + 1) % fromInteger(valueOf(TILE_SIZE));
                        col_idx <= next_col_idx;
                        st = st + 1; // promote a row to a tile
                    end

                    let scalar_sz = fromInteger(valueOf(SizeOf#(Scalar)));
                    UInt#(32) bits_hi = (extend(col_idx) + 1) * scalar_sz - 1;
                    UInt#(32) bits_lo = bits_hi - (scalar_sz - 1);
                    Tile row = in_tile[bits_hi : bits_lo];
                    
                    compute_output <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple3(tagged Tag_Tile row, inner_count, unpack(zeroExtend(stage_position)) + 1),
                        id: inmsg.id
                    };
                    input_used <= True;
                    activityWire <= True;
                end
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_EndToken,
                    id: inmsg.id
                };
                input_used <= True;
                col_idx <= 0;
                activityWire <= True;
            end
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx &&& input_used) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond2_val) begin
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != input_idx &&& truncate(i) != output_idx) begin 
                        let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                        let outmsg = ChannelMessage {
                            body: tagged Tag_Inner next_tuple,
                            id: input_fifos[i].first.id
                        };
                        output_fifos[i].enq(outmsg);
                        input_fifos[i].deq;
                    end
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RetileStreamify .x) begin 
            filter_mask <= x.filter_mask; split_row <= x.split_row; input_idx <= x.input_idx; output_idx <= x.output_idx;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RetileStreamify .s) begin 
                col_idx <= s.col_idx;
            end else begin 
                col_idx <= 0;
            end 
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyState {col_idx: col_idx};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Debugging only!
interface Counter_IFC; 
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface 

module mkCounter#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Counter_IFC);

    let allocated = selected_mu == Counter_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    Reg#(UInt#(16)) cur_idx <- mkReg(0);
    Reg#(UInt#(16)) max_idx <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;
    Wire#(Vector#(NUM_PORTS, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    rule compute if (allocated && !reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) dequeues = replicate(False);

        // Generate counter output
        if (output_fifos[output_idx].notFull &&& cur_idx < max_idx) begin
            StopToken st = (cur_idx + 1 == max_idx) ? 1 : 0;
            // Counter generates data, so we need a valid GlobalPortID - use my_id if available
            GlobalPortID gen_id = isValid(my_id) ? my_id.Valid : GlobalPortID{sid: StreamID{id: 0, compute_type: ComputeType_MU}, pid: 0};
            staging[output_idx] = tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple3(tagged Tag_Tile extend(pack(cur_idx)), 0, unpack(zeroExtend(stage_position)) + 1),
                id: gen_id
            };
            cur_idx <= cur_idx + 1;
            activityWire <= True;
        end

        // Pass through other ports using staging if not output_idx
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (i != extend(output_idx) &&& input_fifos[i].notEmpty) begin
                let imsg = input_fifos[i].first;
                if (imsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& imsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    // Increment stage and pass through
                    let {inner_data, inner_count, st} = inner_tuple;
                    staging[i] = tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple3(inner_data, inner_count, unpack(zeroExtend(stage_position)) + 1),
                        id: imsg.id
                    };
                    dequeues[i] = True;
                    activityWire <= True;
                end else begin
                    // Pass through all other data
                    staging[i] = tagged Valid imsg;
                    dequeues[i] = True;
                    activityWire <= True;
                end
            end
        end

        input_used <= dequeues;
        compute_outputs <= staging;
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (input_used[i]) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (compute_outputs[i] matches tagged Valid .msg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(msg);
                end
                if (cond2_val &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end
            end else 
            if (i != extend(output_idx) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: input_fifos[i].first.id
                    };
                    output_fifos[i].enq(outmsg);
                    input_fifos[i].deq;
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();  // Prevent count rule from firing
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Counter .x) begin 
            output_idx <= x.output_idx; max_idx <= x.max;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Counter .x) begin 
                cur_idx <= x.cur;
            end else begin 
                cur_idx <= 0;
            end 
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Counter CounterState {cur: cur_idx};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule


// Debugging only!
interface Printer_IFC; 
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface 

module mkPrinter#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Printer_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == Printer_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Reg#(UInt#(64)) cc <- mkReg(0);
    Wire#(Vector#(NUM_PORTS, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    rule ccplus; 
        cc <= cc + 1;
    endrule

    rule compute if (allocated && !reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) dequeues = replicate(False);

        // Handle input for selected slot (print and consume)
        if (input_fifos[input_idx].notEmpty) begin
            let inmsg = input_fifos[input_idx].first;
            if (inmsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inmsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                $display("[CC: %d] Printer received message: ", cc, fshow(inmsg));
                dequeues[input_idx] = True;
                activityWire <= True;
            end else if (inmsg.body matches tagged Tag_EndToken) begin
                $display("[CC: %d] Printer received EndToken: ", cc, fshow(inmsg));
                dequeues[input_idx] = True;
                activityWire <= True;
            end
        end

        // Pass through other ports using staging if not input_idx
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (i != extend(input_idx) &&& input_fifos[i].notEmpty) begin
                let imsg = input_fifos[i].first;
                if (imsg.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& imsg.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    // Increment stage and pass through
                    let {inner_data, inner_count, st} = inner_tuple;
                    staging[i] = tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple3(inner_data, inner_count, unpack(zeroExtend(stage_position)) + 1),
                        id: imsg.id
                    };
                    dequeues[i] = True;
                    activityWire <= True;
                end else begin
                    // Pass through all other data
                    staging[i] = tagged Valid imsg;
                    dequeues[i] = True;
                    activityWire <= True;
                end
            end
        end

        input_used <= dequeues;
        compute_outputs <= staging;
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            if (compute_outputs[i] matches tagged Valid .msg) cond1_val = True;
            if (input_used[i]) cond2_val = True;
            let combined_cond = cond1_val || cond2_val;
            if (combined_cond) begin 
                if (compute_outputs[i] matches tagged Valid .msg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(msg);
                end
                if (cond2_val &&& input_fifos[i].notEmpty) begin
                    input_fifos[i].deq;
                end
            end else 
            if (i != extend(input_idx) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: input_fifos[i].first.id
                    };
                    output_fifos[i].enq(outmsg);
                    input_fifos[i].deq;
                end else begin 
                    output_fifos[i].enq(input_fifos[i].first); // passthrough input to output
                    input_fifos[i].deq;
                end 
            end 
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        reconfiguring.send();
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Printer .x) begin 
            input_idx <= x.input_idx;
        end

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Printer PrinterState {};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

function SelectedMU get_selected_mu(ReconfigurableMetaUnitSnapshot snapshot);
    if (tpl_1(snapshot) matches tagged Valid .v) begin 
        case (v) matches
            tagged Tag_AccumRetile .x: return AccumRetile_Selected;
            tagged Tag_Broadcast .x: return Broadcast_Selected;
            tagged Tag_Flatten .x: return Flatten_Selected;
            tagged Tag_Partition .x: return Partition_Selected;
            tagged Tag_Promote .x: return Promote_Selected;
            tagged Tag_Reassemble .x: return Reassemble_Selected;
            tagged Tag_RepeatStatic .x: return RepeatStatic_Selected;
            tagged Tag_TiledReshape .x: return TiledReshape_Selected;
            tagged Tag_RetileStreamify .x: return TiledRetileStreamify_Selected;
            tagged Tag_Counter .x: return Counter_Selected;
            tagged Tag_Printer .x: return Printer_Selected;
        endcase
    end else begin 
        return None_Selected;
    end
endfunction 

// Definition of encompassing unit 
interface ReconfigurableMetaUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(ReconfigurableMetaUnitConfig cfg);
    method Action set_state(ReconfigurableMetaUnitState st);
    method Bool active();
endinterface 

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableMetaUnit_IFC);

    Reg#(SelectedMU) selected_mu <- mkReg(None_Selected);
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(Maybe#(ReconfigurableMetaUnitConfig)) last_cfg <- mkReg(tagged Invalid);

    // Stage adapter FIFOs for Tag_Inner <-> Tag_Data conversion
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) core_inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) core_outputs <- replicateM(mkPipelineFIFOF);

    let retile <- mkAccumRetile(core_inputs, core_outputs, selected_mu, my_id, id);
    let broadcast <- mkBroadcast(core_inputs, core_outputs, selected_mu, my_id, id);
    let flatten <- mkFlatten(core_inputs, core_outputs, selected_mu, my_id, id);
    // let partition <- mkPartition(core_inputs, core_outputs, selected_mu, my_id, id);
    let promote <- mkPromote(core_inputs, core_outputs, selected_mu, my_id, id);
    // let reassemble <- mkReassemble(core_inputs, core_outputs, selected_mu, my_id, id);
    let repeat_static <- mkRepeatStatic(core_inputs, core_outputs, selected_mu, my_id, id);
    // let tiledreshape <- mkTiledReshape(core_inputs, core_outputs, selected_mu, my_id, id);
    let tiledretilestreamify <- mkTiledRetileStreamify(core_inputs, core_outputs, selected_mu, my_id, id);
    let printer <- mkPrinter(core_inputs, core_outputs, selected_mu, my_id, id);
    let counter <- mkCounter(core_inputs, core_outputs, selected_mu, my_id, id);

    Wire#(Vector#(NUM_PORTS, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) core_inputs_staging <- mkDWire(replicate(tagged Invalid));
    Wire#(Vector#(NUM_PORTS, Bool)) core_output_used <- mkDWire(replicate(False));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) adapt_out_staging <- mkDWire(replicate(tagged Invalid));
    Wire#(Vector#(NUM_PORTS, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    // Pass through Tag_Inner messages directly (internal units now work with Tag_Inner)
    rule compute_adapt_in if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) used = replicate(False);

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (inputs[i].notEmpty &&& core_inputs[i].notFull) begin
                let m = inputs[i].first;
                staging[i] = tagged Valid m;
                used[i] = True;
            end
        end

        input_used <= used;
        core_inputs_staging <= staging;
    endrule

    // Pass through Tag_Inner messages directly
    rule compute_adapt_out if (!reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) used = replicate(False);

        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            if (core_outputs[i].notEmpty &&& outputs[i].notFull) begin
                let m = core_outputs[i].first;
                staging[i] = tagged Valid m;
                used[i] = True;
            end
        end

        core_output_used <= used;
        adapt_out_staging <= staging;
    endrule

    rule compute_pass_any if (selected_mu == None_Selected && !reconfiguring);
        Vector#(NUM_PORTS, Maybe#(ChannelMessage)) staging = replicate(tagged Invalid);
        Vector#(NUM_PORTS, Bool) used = replicate(False);

        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin 
                staging[i] = tagged Valid inputs[i].first;
                used[i] = True;
            end
        end

        input_used <= used;
        compute_outputs <= staging;
    endrule

    rule passthrough;
        for (Integer i = 0; i < valueOf(NUM_PORTS); i = i + 1) begin
            // Prioritize adapt_out_staging over compute_outputs to avoid conflicts
            if (adapt_out_staging[i] matches tagged Valid .msg &&& outputs[i].notFull) begin
                outputs[i].enq(msg);
            end else if (compute_outputs[i] matches tagged Valid .msg &&& outputs[i].notFull) begin
                outputs[i].enq(msg);
            end
            if (input_used[i] &&& inputs[i].notEmpty) begin
                inputs[i].deq;
            end
            if (core_inputs_staging[i] matches tagged Valid .msg &&& core_inputs[i].notFull) begin
                core_inputs[i].enq(msg);
            end
            if (core_output_used[i] &&& core_outputs[i].notEmpty) begin
                core_outputs[i].deq;
            end
        end
    endrule 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) set_new_config(ReconfigurableMetaUnitConfig cfg);
        reconfiguring.send();  // Prevent pass_any and other rules from firing
        last_cfg <= tagged Valid cfg;
        let new_config = tuple2(tagged Valid cfg, tagged Invalid);
        selected_mu <= get_selected_mu(new_config);
        if (tpl_1(new_config) matches tagged Valid .v) begin 
            $display("Put Meta Unit into configuration ", fshow(v));
        end 

        Vector#(8, Maybe#(ReconfigurableMetaUnitState)) c_old;
        c_old[0] <- retile.allocate(new_config);
        c_old[1] <- broadcast.allocate(new_config);
        c_old[2] <- flatten.allocate(new_config);
        c_old[3] <- promote.allocate(new_config);
        c_old[4] <- repeat_static.allocate(new_config);
        c_old[5] <- tiledretilestreamify.allocate(new_config);
        c_old[6] <- printer.allocate(new_config);
        c_old[7] <- counter.allocate(new_config);
        // let tiledreshape_old <- tiledreshape.allocate(new_config);
        // let partition_old <- partition.allocate(new_config);
        // let reassemble_old <- reassemble.allocate(new_config);

        Maybe#(ReconfigurableMetaUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 8; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        return c_to_store;
    endmethod
    
    method Action set_state(ReconfigurableMetaUnitState st);
        reconfiguring.send();
        if (last_cfg matches tagged Valid .cfg) begin
            let snap = tuple2(tagged Valid cfg, tagged Valid st);
            let _0 <- retile.allocate(snap);
            let _1 <- broadcast.allocate(snap);
            let _2 <- flatten.allocate(snap);
            let _3 <- promote.allocate(snap);
            let _4 <- repeat_static.allocate(snap);
            let _5 <- tiledretilestreamify.allocate(snap);
            let _6 <- printer.allocate(snap);
            let _7 <- counter.allocate(snap);
        end
    endmethod

    method Bool active();
        return retile.active() || broadcast.active() || flatten.active() || promote.active() || repeat_static.active() || tiledretilestreamify.active() || printer.active();
    endmethod
endmodule 

// module mkReconfigurableMetaUnitTest (Empty);
//     let inputs <- replicateM(mkFIFOF());
//     let outputs <- replicateM(mkFIFOF());
//     Reg#(Maybe#(GlobalPortID)) test_my_id <- mkReg(tagged Invalid);

//     ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
//         inputs, 
//         outputs, 
//         test_my_id,
//         0
//     );

//     ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
//         tagged Valid tagged Tag_RepeatStatic 
//                 RepeatStaticConfig {
//                     input_idx: 0,
//                     output_idx: 0,
//                     num_repeats: 1
//                 }
            
//         , tagged Invalid 
//     );
//     ReconfigurableMetaUnitSnapshot cfg_b = tuple2(
//         tagged Valid tagged Tag_RepeatStatic 
//             RepeatStaticConfig {
//                 input_idx: 0,
//                 output_idx: 0,
//                 num_repeats: 5
//             }
        
//         , tagged Invalid
//     );

//     let fsm <- mkAutoFSM (
//         par 
//             seq 
//                 action 
//                     let x <- meta_unit.set_new_config(tpl_1(cfg_a));
//                     $display("Configured (x)");
//                 endaction 

//                 action 
//                     inputs[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
//                         id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid:0}
//                     });
//                     inputs[1].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
//                         id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid:1}
//                     });
//                     $display("Sent input ");
//                 endaction 

//                 action 
//                     let x <- meta_unit.set_new_config(tpl_1(cfg_b));
//                     $display("Configured (y)");
//                 endaction 
                
//                 action 
//                     inputs[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0),
//                         id: GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_MU }, pid:0}
//                     });
//                     $display("Sent input (2)");
//                 endaction
//             endseq 

//             seq 
//                 while (True) seq 
//                     $display("Output: [0]: ", fshow(outputs[0].first));
//                     outputs[0].deq;
//                 endseq
//             endseq 

//             seq 
//                 while (True) seq 
//                     $display("Output: [1]: ", fshow(outputs[1].first));
//                     outputs[1].deq;
//                 endseq
//             endseq 
//         endpar 
//     );
// endmodule

// module mkReconfigurablePrinterTest (Empty);
//     let inputs <- replicateM(mkFIFOF());
//     let outputs <- replicateM(mkFIFOF());
//     Reg#(Maybe#(GlobalPortID)) test_my_id2 <- mkReg(tagged Invalid);

//     ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
//         inputs, 
//         outputs, 
//         test_my_id2,
//         0
//     );

//     ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
//         tagged Valid tagged Tag_Printer
//             PrinterConfig {
//                 input_idx: 0
//             }, tagged Invalid
//     );

//     let fsm <- mkAutoFSM (
//         par 
//             seq 
//                 action 
//                     let x <- meta_unit.set_new_config(tpl_1(cfg_a));
//                     $display("Configured (x)");
//                 endaction 

//                 action 
//                     inputs[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
//                         id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid:0}
//                     });
//                     inputs[1].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
//                         id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid:1}
//                     });
//                     $display("Sent input ");
//                 endaction 
//             endseq 

//             seq 
//                 while (True) seq 
//                     $display("Output: [0]: ", fshow(outputs[0].first));
//                     outputs[0].deq;
//                 endseq
//             endseq 

//             seq 
//                 while (True) seq 
//                     $display("Output: [1]: ", fshow(outputs[1].first));
//                     outputs[1].deq;
//                 endseq
//             endseq 
//         endpar 
//     );
// endmodule

// module mkReconfigurableCounterTest (Empty);
//     let inputs <- replicateM(mkFIFOF());
//     let outputs <- replicateM(mkFIFOF());
//     Reg#(Maybe#(GlobalPortID)) test_my_id3 <- mkReg(tagged Invalid);

//     ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
//         inputs, 
//         outputs, 
//         test_my_id3,
//         0
//     );

//     ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
//         tagged Valid tagged Tag_Counter
//             CounterConfig {
//                 max: 16,
//                 output_idx: 0
//             }, tagged Invalid
//     );

//     let fsm <- mkAutoFSM (
//         par 
//             seq 
//                 action 
//                     let x <- meta_unit.set_new_config(tpl_1(cfg_a));
//                     $display("Configured (x)");
//                 endaction 
//             endseq 

//             seq 
//                 while (True) seq 
//                     $display("Output: [0]: ", fshow(outputs[0].first));
//                     outputs[0].deq;
//                 endseq
//             endseq
//         endpar 
//     );
// endmodule