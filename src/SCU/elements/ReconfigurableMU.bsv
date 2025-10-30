import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import InputAdapter::*;
import StmtFSM::*;
import PreemptionTable::*;
import ConfigReg::*;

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
typedef 4 REASSEMBLE_MAX_NUM_INPUTS;
typedef 4 REASSEMBLE_MAX_NUM_OUTPUTS;

typedef 4 MAX_FANIN;

typedef 128 MAX_PARTITION;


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

// Definition of Meta-Node Configs
typedef struct {
    StopToken rank;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumRetileConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    Vector#(BROADCAST_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
} BroadcastConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} FlattenConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) sel_idx;
    Vector#(PARTITION_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) output_idx;
    UInt#(TLog#(MAX_PARTITION)) min_sel_idx;
} PartitionConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    StopToken rank;
} PromoteConfig deriving (Bits, FShow);

typedef struct {
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(TLog#(NUM_PORTS)) num_inputs;
    UInt#(TLog#(NUM_PORTS)) sel_fifo_idx;
    UInt#(8) idx_lo;
    UInt#(8) idx_hi;
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices;
} ReassembleConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(8) num_repeats;
} RepeatStaticConfig deriving (Bits, FShow);

typedef struct {
    UInt#(8) chunk_size;
    UInt#(8) num_cols;
    UInt#(8) num_rows;
    Maybe#(Scalar) pad_value;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} TiledReshapeConfig deriving (Bits, FShow);

typedef struct {
    Bool filter_mask;
    Bool split_row;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} TiledRetileStreamifyConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) output_idx;
    UInt#(16) max;
} CounterConfig deriving (Bits, FShow);

typedef struct {
    UInt#(TLog#(NUM_PORTS)) input_idx;
} PrinterConfig deriving (Bits, FShow);

typedef union tagged {
    AccumRetileConfig Tag_AccumRetile;
    BroadcastConfig Tag_Broadcast;
    FlattenConfig Tag_Flatten;
    PartitionConfig Tag_Partition;
    PromoteConfig Tag_Promote;
    ReassembleConfig Tag_Reassemble;
    RepeatStaticConfig Tag_RepeatStatic;
    TiledReshapeConfig Tag_TiledReshape;
    TiledRetileStreamifyConfig Tag_RetileStreamify;
    CounterConfig Tag_Counter;

    PrinterConfig Tag_Printer;
} ReconfigurableMetaUnitConfig deriving (Bits, FShow);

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

// Definition of Meta-Node State 
typedef struct {
    Tile acc;
    UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1)) col_ptr;
} AccumRetileState deriving (Bits, FShow);

typedef struct {} BroadcastState deriving (Bits, FShow);

typedef struct {} FlattenState deriving (Bits, FShow);

typedef struct {} PartitionState deriving (Bits, FShow);

typedef struct {} PromoteState deriving (Bits, FShow);

typedef struct {} ReassembleState deriving (Bits, FShow);

typedef struct {} PrinterState deriving (Bits, FShow);

typedef struct {UInt#(16) cur;} CounterState deriving (Bits, FShow);

typedef struct {
    UInt#(8) count;
} RepeatStaticState deriving (Bits, FShow);

typedef struct {
    UInt#(8) col_this_rank;
    UInt#(8) count_this_rank;
    UInt#(8) row_this_rank;
    Bool started_padding;
} TiledReshapeState deriving (Bits, FShow);

typedef struct {
    UInt#(TAdd#(TLog#(TILE_SIZE), 1)) col_idx;
} TiledRetileStreamifyState deriving (Bits, FShow);

typedef union tagged {
    AccumRetileState Tag_AccumRetile;
    BroadcastState Tag_Broadcast;
    FlattenState Tag_Flatten;
    PartitionState Tag_Partition;
    PromoteState Tag_Promote;
    ReassembleState Tag_Reassemble;
    RepeatStaticState Tag_RepeatStatic;
    TiledReshapeState Tag_TiledReshape;
    TiledRetileStreamifyState Tag_RetileStreamify;
    CounterState Tag_Counter;

    PrinterState Tag_Printer;
} ReconfigurableMetaUnitState deriving (Bits, FShow);

// All data required to preempt/resume a meta-node
typedef Tuple2#(Maybe#(ReconfigurableMetaUnitConfig), Maybe#(ReconfigurableMetaUnitState)) ReconfigurableMetaUnitSnapshot;

// Definition of the actual meta-units 
interface AccumRetile_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

// Accum-Retile
module mkAccumRetile#(
    Vector#(ACCUM_RETILE_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_RETILE_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu
    ) (AccumRetile_IFC);

    let allocated = selected_mu == AccumRetile_Selected;
    Reg#(StopToken) rank <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    Reg#(Tile) acc <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    rule concat if (allocated && !reconfiguring);
        Bool activity = False;
        if (input_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_Data .current) begin 
            let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
            let novel = tpl_1(current).Tag_Tile << (fromInteger(shift) * col_ptr);
            let newtile = acc | novel;

            if (output_fifo.notFull &&& col_ptr + 1 == fromInteger(valueOf(TILE_SIZE)) || tpl_2(current) >= rank) begin
                // The tile is full, we def have to emit it.
                if (tpl_2(current) < rank) begin
                    $display("Received new tile to accumulate, but tile already is bigger than hardware tile size!");
                    $finish(-1);
                end
                col_ptr <= 0;
                acc <= 0;
                let out_rank = tpl_2(current) - rank;
                output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile newtile, out_rank), id: input_fifo.first.id});
                input_fifo.deq;
                activity = True;
            end else begin
                input_fifo.deq;
                col_ptr <= col_ptr + 1;
                acc <= newtile;
                activity = True;
            end
        end else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken) begin 
            input_fifo.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id});
            activity = True;
        end 

        for (UInt#(32) i = 0; i < fromInteger(valueOf(TILED_RETILE_STREAMIFY_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) && i != extend(output_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end 
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
    ) (Broadcast_IFC);

    let allocated = selected_mu == Broadcast_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(Vector#(BROADCAST_NUM_OUTPUTS, Maybe#(UInt#(TLog#(NUM_PORTS))))) output_idx <- mkReg(replicate(tagged Invalid));
    
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    rule do_broadcast if (allocated && !reconfiguring);
        Bool activity = False;
        Vector#(BROADCAST_NUM_OUTPUTS, Bool) enqueue_to = replicate(False);
        Bool can_enqueue = True;

        for (UInt#(32) i = 0; i < fromInteger(valueOf(BROADCAST_NUM_OUTPUTS)); i = i + 1) begin 
            if (findElem(tagged Valid truncate(i), output_idx) matches tagged Valid .v) begin 
                enqueue_to[i] = True;
                can_enqueue = can_enqueue && output_fifos[i].notFull;
            end
        end

        for (UInt#(32) i = 0; i < fromInteger(valueOf(BROADCAST_NUM_OUTPUTS)); i = i + 1) begin 
            if (can_enqueue &&& output_fifos[i].notFull &&& input_fifos[input_idx].notEmpty &&& enqueue_to[i]) begin // Broadcast
                output_fifos[i].enq(input_fifos[input_idx].first);
                activity = True;
            end 
            if (!enqueue_to[i] &&& output_fifos[i].notFull &&& input_fifos[i].notEmpty &&& i != extend(input_idx)) begin  // Forwarding of other signals
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end 
        end
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
    ) (Flatten_IFC);
    let allocated = selected_mu == Flatten_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    PulseWire reconfiguring <- mkPulseWire;
    
    Wire#(Bool) activityWire <- mkDWire(False);

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    rule do_flatten if (allocated && !reconfiguring);
        Bool activity = False;
        if (input_fifo.notEmpty &&& output_fifo.notFull) begin 
            let cur = input_fifo.first;
            input_fifo.deq;
            
            if (cur.body matches tagged Tag_Data .current) begin
                let data = tpl_1(current);
                let st = tpl_2(current);
                
                StopToken out_st;
                if (st == rank) begin
                    out_st = st - 1;
                end else if (st > rank) begin
                    out_st = st - 1;
                end else begin
                    out_st = st;
                end

                output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(data, out_st), id: cur.id});
                activity = True;
            end else if (cur.body matches tagged Tag_EndToken) begin
                output_fifo.enq(cur);
                activity = True;
            end
        end 

        for (UInt#(32) i = 0; i < fromInteger(valueOf(FLATTEN_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) && i != extend(output_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end 
        activityWire <= activity;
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

    let input_fifo = input_and_sel_fifo[input_idx];
    let sel_fifo = input_and_sel_fifo[sel_idx];

    Reg#(UInt#(8)) count <- mkReg(0);

    rule partition if (sel_idx != input_idx &&& allocated && !reconfiguring); 
        Bool activity = False;
        Vector#(PARTITION_NUM_OUTPUTS, Bool) selected = replicate(False);
        Vector#(PARTITION_NUM_OUTPUTS, Bool) can_enqueue_to = replicate(False);
        Vector#(PARTITION_NUM_OUTPUTS, Bool) enqueue_input_to = replicate(False);

        UInt#(8) selected_count = 0;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (output_idx[i] matches tagged Valid .v) begin 
                selected[v] = True;
            end
            can_enqueue_to[i] = output_fifos[i].notFull;
        end

        // Partitioning
        Bool can_partition = True;
        // End Token handling
        ChannelMessage output_message = ?; 
        if (input_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_EndToken &&& sel_fifo.notEmpty &&& sel_fifo.first.body matches tagged Tag_EndToken) begin 
            output_message = ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id};
            can_partition = True;
            enqueue_input_to = selected;
        end 

        else if (
            input_fifo.notEmpty &&& input_fifo.first.body matches tagged Tag_EndToken &&& sel_fifo.notEmpty &&& sel_fifo.first.body matches tagged Tag_Data .selected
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
        $display("Can enqueue to: %s", fshow(can_enqueue_to));
        $display("Enqueue input to: %s", fshow(enqueue_input_to));

        // Passthrough and partitioning
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (selected[i] &&& output_fifos[i].notFull &&& can_partition) begin 
                output_fifos[i].enq(output_message);
                activity = True;
            end 
            else if (!selected[i] &&& output_fifos[i].notFull() &&& i != extend(input_idx) &&& i != extend(sel_idx)) begin 
                output_fifos[i].enq(input_and_sel_fifo[i].first);
                input_and_sel_fifo[i].deq;
                activity = True;
            end 
        end
        if (can_partition) begin 
            input_and_sel_fifo[sel_idx].deq;
            input_and_sel_fifo[input_idx].deq;
            activity = True;
        end
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
    ) (Promote_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == Promote_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
        
    Wire#(Bool) activityWire <- mkDWire(False);

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    rule do_promote if (allocated && !reconfiguring);
        Bool activity = False;
        if (input_fifo.notEmpty && output_fifo.notFull) begin 
            let cur = input_fifo.first;
            input_fifo.deq;

            if (cur.body matches tagged Tag_Data .current) begin
                let data = tpl_1(current);
                let st = tpl_2(current);
                let st_out = (st >= rank) ? st + 1 : st;
                output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(data, st_out), id: input_fifo.first.id});
                activity = True;
            end else begin
                output_fifo.enq(cur);
                activity = True;
            end
        end 

        for (UInt#(32) i = 0; i < fromInteger(valueOf(PROMOTE_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) && i != extend(output_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end 
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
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

    function sel_fifo = input_and_sel_fifos[sel_fifo_idx];

    let input_fifos = input_and_sel_fifos;

    rule do_reassemble if (allocated && !reconfiguring);
        Bool activity = False;
        Vector#(REASSEMBLE_MAX_NUM_INPUTS, Bool) selected_inputs = replicate(False);
        Vector#(REASSEMBLE_MAX_NUM_INPUTS, Bool) do_dequeue = replicate(False);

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
                    output_fifos[output_idx].enq(input_fifos[input_idx[selected].Valid].first);
                    do_dequeue[input_idx[selected].Valid] = True;
                    do_dequeue[sel_fifo_idx] = True;
                    activity = True;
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
                    activity = True;
                end 
                do_dequeue[sel_fifo_idx] = True;
            end 
        end 

        // Forwarding of non-selected inputs
        for (UInt#(32) i = 0; i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); i = i + 1) begin 
            if (!selected_inputs[i] &&& i != extend(output_idx) &&& i != extend(sel_fifo_idx)) begin 
                output_fifos[i].enq(input_fifos[i].first);
                output_fifos[i].deq;
                activity = True;
            end else if (do_dequeue[i]) begin
                input_fifos[i].deq;
                activity = True;
            end 
        end 
        
        activityWire <= activity;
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
    let reassemble <- mkReassemble(in_fifos, out_fifos, selected_mu);
endmodule
// RepeatStatic
interface RepeatStatic_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkRepeatStatic#(
    Vector#(REPEAT_STATIC_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(REPEAT_STATIC_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu
    ) (RepeatStatic_IFC);
    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == RepeatStatic_Selected;
    
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    Reg#(UInt#(8)) num_repeats <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];
    Reg#(UInt#(8)) count <- mkReg(0);

    rule do_repeat if (allocated && !reconfiguring);
        Bool activity = False;
        // $display("Allocated: %d, Input_fifo not empty: %d, Output_fifo not full: %d", allocated, input_fifo.notEmpty, output_fifo.notFull);
        if (input_fifo.notEmpty &&& output_fifo.notFull) begin 
            // $display("Inner repeat!");
            if  (count < unpack(pack(num_repeats)) &&& allocated) begin 
                // $display("Running repeat");

                ChannelMessage cur = input_fifo.first;

                if (cur.body matches tagged Tag_Data .current) begin
                    Data to_send = tpl_1(current);
                    if (count == unpack(pack(num_repeats)) - 1) begin
                        if (to_send matches tagged Tag_Ref .r) begin
                            to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                        end
                        cur = ChannelMessage{body: tagged Tag_Data tuple2(to_send, tpl_2(current) + 1), id: input_fifo.first.id};
                    end else begin 
                        if (to_send matches tagged Tag_Ref .r) begin
                            to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                        end
                        cur = ChannelMessage{body: tagged Tag_Data tuple2(to_send, 0), id: input_fifo.first.id};
                    end
                end

                output_fifo.enq(cur);

                if (cur.body matches tagged Tag_Data .current) begin // This if is necessary so deallocates are not repeated
                    count <= count + 1;
                    activity = True;
                end else if (cur.body matches tagged Tag_EndToken) begin
                    count <= 0;
                    activity = True;
                end
            end
            if (count == unpack(pack(num_repeats))) begin 
                input_fifo.deq;
                activity = True;
            end
        end 

        for (UInt#(32) i = 0; i < fromInteger(valueOf(REPEAT_STATIC_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) &&& i != extend(output_idx) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end     
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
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

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    rule reshape if (allocated && !reconfiguring);
        Bool activity = False;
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
                input_fifo.deq();
                output_fifo.enq(ChannelMessage {body: input_fifo.first.body, id: input_fifo.first.id});
                activity = True;
            end else if (st == 2) begin 
                input_fifo.deq();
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
                output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(current), st_), id: input_fifo.first.id});
                activity = True;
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
                        output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), tpl_2(current) + 1), id: input_fifo.first.id});
                        count_this_rank <= 0;
                        started_padding <= False;
                        input_fifo.deq;
                        activity = True;
                    end else begin 
                        output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 2), id: input_fifo.first.id});
                        count_this_rank <= count + 1;
                        started_padding <= True;
                        activity = True;
                    end 
                end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                    output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 1), id: input_fifo.first.id});
                    col_this_rank <= col_this_rank + 1;
                    row_this_rank <= row_this_rank + 1;
                    started_padding <= True;
                    activity = True;
                end else if (col_this_rank + 1 < num_cols) begin 
                    output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 0), id: input_fifo.first.id});
                    col_this_rank <= col_this_rank + 1;
                    started_padding <= True;
                    activity = True;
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
                    output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 3), id: input_fifo.first.id});
                    count_this_rank <= 0;
                    input_fifo.deq;
                    activity = True;
                end else begin 
                    output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 2), id: input_fifo.first.id});
                    count_this_rank <= count + 1;
                    activity = True;
                end 
            end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 1)});
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                activity = True;
            end else if (col_this_rank + 1 < num_cols) begin 
                output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tpl_1(el), 0), id: input_fifo.first.id});
                col_this_rank <= col_this_rank + 1;
                activity = True;
            end else begin 
                $display("Reshape: Invalid case");
                $finish(-1);
            end 
        end 
        else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank == 0) begin 
            input_fifo.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id});
            activity = True;
        end 

        for (UInt#(32) i = 0; i < fromInteger(valueOf(ACCUM_TILED_RETILE_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) && i != extend(output_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end 
        activityWire <= activity;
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
    let tiledreshape <- mkTiledReshape(in_fifos, out_fifos, selected_mu);
endmodule

// TiledRetileStreamify
interface TiledRetileStreamify_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkTiledRetileStreamify#(
    Vector#(TILED_RETILE_STREAMIFY_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(TILED_RETILE_STREAMIFY_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedMU) selected_mu
    ) (TiledRetileStreamify_IFC);
    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == TiledRetileStreamify_Selected;
    Reg#(Bool) filter_mask <- mkRegU;
    Reg#(Bool) split_row <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx <- mkReg(0);

    rule retile if (allocated && !reconfiguring);
        Bool activity = False;
        if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_Data .current) begin
            // col_idx is incremented if st_in == 1
            // col_idx is zeroed if st_in == 2 or if it overflows (should be the same)
            // if st >= 1 increment st by 1

            let st_in = tpl_2(current);
            let st = st_in;

            if (st_in >= 2) begin 
                col_idx <= 0;
                st = st; // this does not have to be promoted, since marker already says "this is end of tile"
            end else if (st_in == 1) begin 
                let next_col_idx = (col_idx + 1) % fromInteger(valueOf(TILE_SIZE));
                col_idx <= next_col_idx;
                st = st + 1; // promote a row to a tile
            end

            input_fifo.deq;

            let scalar_sz = fromInteger(valueOf(SizeOf#(Scalar)));
            UInt#(32) bits_hi = (extend(col_idx) + 1) * scalar_sz - 1;
            UInt#(32) bits_lo = bits_hi - (scalar_sz - 1);
            Tile in_tile = tpl_1(current).Tag_Tile;
            Tile row = in_tile[bits_hi : bits_lo];
            output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile row, st), id: input_fifo.first.id});
            activity = True;
        end else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken) begin
            input_fifo.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id});
            col_idx <= 0;
            activity = True;
        end 

        for (UInt#(32) i = 0; i < fromInteger(valueOf(TILED_RETILE_STREAMIFY_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) && i != extend(output_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end 
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
    ) (Counter_IFC);

    let allocated = selected_mu == Counter_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkRegU;
    Reg#(UInt#(16)) cur_idx <- mkReg(0);
    Reg#(UInt#(16)) max_idx <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    PulseWire reconfiguring <- mkPulseWire;

    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    rule count if (allocated && !reconfiguring);
        Bool activity = False;
        if (output_fifo.notFull &&& cur_idx < max_idx) begin
            StopToken st = (cur_idx + 1 == max_idx) ? 1 : 0;
            output_fifo.enq(ChannelMessage {body: tagged Tag_Data 
                tuple2(tagged Tag_Tile extend(pack(cur_idx)), st)
                });
            activity = True;
            cur_idx <= cur_idx + 1;
        end

        for (UInt#(32) i = 0; i < fromInteger(valueOf(TILED_RETILE_STREAMIFY_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(output_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end 
        activityWire <= activity;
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
    Reg#(SelectedMU) selected_mu
    ) (Printer_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_mu == Printer_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkRegU;
    
    Wire#(Bool) activityWire <- mkDWire(False);

    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];

    Reg#(UInt#(64)) cc <- mkReg(0);


    rule ccplus; 
        cc <= cc + 1;
    endrule

    rule print if (allocated && !reconfiguring);
        Bool activity = False;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(TILED_RETILE_STREAMIFY_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(input_idx) && input_fifos[i].notEmpty && output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end

            if (i == extend(input_idx) && input_fifos[i].notEmpty) begin 
                input_fifos[i].deq;
                $display("[CC: %d] Printer received message: ", cc, fshow(input_fifo.first));
                activity = True;
            end
        end 
        activityWire <= activity;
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
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) configure(ReconfigurableMetaUnitSnapshot new_config);
    method Bool active();
endinterface 

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Bit#(4) id
) (ReconfigurableMetaUnit_IFC);

    Reg#(SelectedMU) selected_mu <- mkReg(None_Selected);
    PulseWire reconfiguring <- mkPulseWire;

    let retile <- mkAccumRetile(inputs, outputs, selected_mu);
    let broadcast <- mkBroadcast(inputs, outputs, selected_mu);
    let flatten <- mkFlatten(inputs, outputs, selected_mu);
    // let partition <- mkPartition(inputs, outputs, selected_mu);
    let promote <- mkPromote(inputs, outputs, selected_mu);
    // let reassemble <- mkReassemble(inputs, outputs, selected_mu);
    let repeat_static <- mkRepeatStatic(inputs, outputs, selected_mu);
    // let tiledreshape <- mkTiledReshape(inputs, outputs, selected_mu);
    let tiledretilestreamify <- mkTiledRetileStreamify(inputs, outputs, selected_mu);
    let printer <- mkPrinter(inputs, outputs, selected_mu);
    let counter <- mkCounter(inputs, outputs, selected_mu);

    rule pass_any if (selected_mu == None_Selected && !reconfiguring);
        for (Int#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin 
                outputs[i].enq(inputs[i].first);
                inputs[i].deq;
            end
        end
    endrule 

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) configure(ReconfigurableMetaUnitSnapshot new_config);
        reconfiguring.send();  // Prevent pass_any and other rules from firing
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
    
    method Bool active();
        return retile.active() || broadcast.active() || flatten.active() || promote.active() || repeat_static.active() || tiledretilestreamify.active() || printer.active();
    endmethod
endmodule 

module mkReconfigurableMetaUnitTest (Empty);
    let inputs <- replicateM(mkFIFOF());
    let outputs <- replicateM(mkFIFOF());

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        0
    );

    ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    num_repeats: 1
                }
            
        , tagged Invalid 
    );
    ReconfigurableMetaUnitSnapshot cfg_b = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
            RepeatStaticConfig {
                input_idx: 0,
                output_idx: 0,
                num_repeats: 5
            }
        
        , tagged Invalid
    );

    let fsm <- mkAutoFSM (
        par 
            seq 
                action 
                    let x <- meta_unit.configure(
                        cfg_a
                    );
                    $display("Configured (x)");
                endaction 

                action 
                    inputs[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_MU }, pid:0}
                    });
                    inputs[1].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_MU }, pid:1}
                    });
                    $display("Sent input ");
                endaction 

                action 
                    let x <- meta_unit.configure(
                        cfg_b
                    );
                    $display("Configured (y)");
                endaction 
                
                action 
                    inputs[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 1, compute_type: ComputeType_MU }, pid:0}
                    });
                    $display("Sent input (2)");
                endaction
            endseq 

            seq 
                while (True) seq 
                    $display("Output: [0]: ", fshow(outputs[0].first));
                    outputs[0].deq;
                endseq
            endseq 

            seq 
                while (True) seq 
                    $display("Output: [1]: ", fshow(outputs[1].first));
                    outputs[1].deq;
                endseq
            endseq 
        endpar 
    );
endmodule

module mkReconfigurablePrinterTest (Empty);
    let inputs <- replicateM(mkFIFOF());
    let outputs <- replicateM(mkFIFOF());

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        0
    );

    ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
        tagged Valid tagged Tag_Printer
            PrinterConfig {
                input_idx: 0
            }, tagged Invalid
    );

    let fsm <- mkAutoFSM (
        par 
            seq 
                action 
                    let x <- meta_unit.configure(
                        cfg_a
                    );
                    $display("Configured (x)");
                endaction 

                action 
                    inputs[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_MU }, pid:0}
                    });
                    inputs[1].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_MU }, pid:1}
                    });
                    $display("Sent input ");
                endaction 
            endseq 

            seq 
                while (True) seq 
                    $display("Output: [0]: ", fshow(outputs[0].first));
                    outputs[0].deq;
                endseq
            endseq 

            seq 
                while (True) seq 
                    $display("Output: [1]: ", fshow(outputs[1].first));
                    outputs[1].deq;
                endseq
            endseq 
        endpar 
    );
endmodule

module mkReconfigurableCounterTest (Empty);
    let inputs <- replicateM(mkFIFOF());
    let outputs <- replicateM(mkFIFOF());

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        inputs, 
        outputs, 
        0
    );

    ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
        tagged Valid tagged Tag_Counter
            CounterConfig {
                max: 16,
                output_idx: 0
            }, tagged Invalid
    );

    let fsm <- mkAutoFSM (
        par 
            seq 
                action 
                    let x <- meta_unit.configure(
                        cfg_a
                    );
                    $display("Configured (x)");
                endaction 
            endseq 

            seq 
                while (True) seq 
                    $display("Output: [0]: ", fshow(outputs[0].first));
                    outputs[0].deq;
                endseq
            endseq
        endpar 
    );
endmodule