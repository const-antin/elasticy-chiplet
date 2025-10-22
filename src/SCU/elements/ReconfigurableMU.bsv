import Vector::*;
import GetPut::*;
import FIFOF::*;
import FIFO::*;
import Types::*;
import Parameters::*;
import InputAdapter::*;
import StmtFSM::*;
import PreemptionTable::*;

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


function Action print_debug(UInt#(64) cycle_count, String module_name, StreamID id);
    return action 
        if (valueOf(PRINT_DEBUG_OPERATION) == 1) begin 
            $display("[Cycle %d, id: %d] Module %s active", cycle_count, id, module_name);
        end 
    endaction;
endfunction

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

function Action enq(Put#(ChannelMessage) x, ChannelMessageBody d, String m, StreamID id, UInt#(64) cc, UInt#(32) port_, GlobalPortID target);
    return action if (valueOf(PRINT_ENQUEUE) == 1) begin
        if (d matches tagged Tag_Data .current) begin 
            $display("[Cycle %d, ID %d] Module %s enqueued to port %d, Data: ", cc, id, m, port_, fshow(current));
        end else begin
            $display("[Cycle %d, ID %d] Module %s enqueued to port %d, Data: ", cc, id, m, port_, fshow(d));
        end
    end
    x.put(ChannelMessage{body: d, id: target});
    endaction;
endfunction

// Definition of Meta-Node Configs
typedef struct {
    StreamID id;
    UInt#(32) rank;
    Int#(32) input_idx;
    Int#(32) output_idx;
} AccumRetileConfig deriving (Bits, FShow);

typedef struct {
    Int#(32) input_idx;
    Vector#(BROADCAST_NUM_OUTPUTS, Maybe#(UInt#(32))) output_idx;
    StreamID id;
} BroadcastConfig deriving (Bits, FShow);

typedef struct {
    Int#(32) input_idx;
    Int#(32) output_idx;
    StreamID id;
    UInt#(32) rank;
} FlattenConfig deriving (Bits, FShow);

typedef struct {
    StreamID id;
    UInt#(32) input_idx;
    UInt#(32) sel_idx;
    Vector#(PARTITION_NUM_OUTPUTS, Maybe#(UInt#(32))) output_idx;
    Int#(32) min_sel_idx;
} PartitionConfig deriving (Bits, FShow);

typedef struct {
    Int#(32) input_idx;
    Int#(32) output_idx;
    StreamID id;
    UInt#(32) rank;
} PromoteConfig deriving (Bits, FShow);

typedef struct {
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(32))) input_idx;
    UInt#(32) output_idx;
    StreamID id;
    UInt#(32) num_inputs;
    UInt#(32) sel_fifo_idx;
    UInt#(8) idx_lo;
    UInt#(8) idx_hi;
    Vector#(MAX_FANIN, Int#(32)) partition_indices;
} ReassembleConfig deriving (Bits, FShow);

typedef struct {
    Int#(32) input_idx;
    Int#(32) output_idx;
    StreamID id;
    Int#(32) num_repeats;
} RepeatStaticConfig deriving (Bits, FShow);

typedef struct {
    StreamID id;
    Int#(32) chunk_size;
    Int#(32) num_cols;
    Int#(32) num_rows;
    Maybe#(Scalar) pad_value;
    Int#(32) input_idx;
    Int#(32) output_idx;
} TiledReshapeConfig deriving (Bits, FShow);

typedef struct {
    StreamID id;
    Bool filter_mask;
    Bool split_row;
    Int#(32) input_idx;
    Int#(32) output_idx;
} TiledRetileStreamifyConfig deriving (Bits, FShow);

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
} ReconfigurableMetaUnitConfig deriving (Bits, FShow);

function StreamID getStreamID(ReconfigurableMetaUnitConfig cfg);
    StreamID id;
    case (cfg) matches 
            tagged Tag_AccumRetile .c: id = c.id;
            tagged Tag_Broadcast .c: id = c.id;
            tagged Tag_Flatten .c: id = c.id;
            tagged Tag_Partition .c: id = c.id;
            tagged Tag_Promote .c: id = c.id;
            tagged Tag_Reassemble .c: id = c.id;
            tagged Tag_RepeatStatic .c: id = c.id;
            tagged Tag_TiledReshape .c: id = c.id;
            tagged Tag_RetileStreamify .c: id = c.id;
    endcase 
    return id;
endfunction 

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

typedef struct {
    Int#(32) count;
} RepeatStaticState deriving (Bits, FShow);

typedef struct {
    Int#(32) col_this_rank;
    Int#(32) count_this_rank;
    Int#(32) row_this_rank;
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
} ReconfigurableMetaUnitState deriving (Bits, FShow);

// All data required to preempt/resume a meta-node
typedef Tuple2#(Maybe#(ReconfigurableMetaUnitConfig), Maybe#(ReconfigurableMetaUnitState)) ReconfigurableMetaUnitSnapshot;

// Definition of the actual meta-units 
interface AccumRetile_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

// Accum-Retile
module mkAccumRetile#(
    Vector#(ACCUM_RETILE_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_RETILE_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (AccumRetile_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(StreamID) id <- mkRegU;
    Reg#(UInt#(32)) rank <- mkRegU;
    Reg#(Int#(32)) input_idx <- mkRegU;
    Reg#(Int#(32)) output_idx <- mkRegU;

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
    Put#(ChannelMessage) output_fifo = output_fifos[output_idx];

    Reg#(Tile) acc <- mkReg(0);
    Reg#(UInt#(TAdd#(TLog#(TMul#(TILE_SIZE, SizeOf#(Scalar))), 1))) col_ptr <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule concat;
        if (input_fifo.first.body matches tagged Tag_Data .current &&& allocated) begin 
            print_debug(cc, "mkAccumRetile", id);

            input_fifo.deq;
            let shift = (valueOf(SizeOf#(Scalar)) * valueOf(TILE_SIZE));
            let novel = tpl_1(current).Tag_Tile << (fromInteger(shift) * col_ptr);
            let newtile = acc | novel;

<<<<<<< HEAD:src/SCU/elements/ReconfigurableMU.bsv
            if (col_ptr + 1 == fromInteger(valueOf(TILE_SIZE)) || tpl_2(current) >= rank) begin
                // The tile is full, we def' have to emit it.
                if (tpl_2(current) < rank) begin
                    $display("Received new tile to accumulate, but tile already is bigger than hardware tile size!");
                    $finish(-1);
                end
                col_ptr <= 0;
                acc <= 0;
                let out_rank = tpl_2(current) - rank;
                enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile newtile, out_rank), "mkAccumRetile", id, cc, 0, 
                    input_fifo.first.id // TODO: Change this
                );
            end else begin
                col_ptr <= col_ptr + 1;
                acc <= newtile;
=======
        if (col_ptr + 1 == fromInteger(valueOf(TILE_SIZE)) || tpl_2(current) >= rank) begin
            // The tile is full, we def have to emit it.
            if (tpl_2(current) < rank) begin
                $display("Received new tile to accumulate, but tile already is bigger than hardware tile size!");
                $finish(-1);
>>>>>>> feature/preemption:src/ReconfigurableMU.bsv
            end
        end else if (input_fifo.first.body matches tagged Tag_EndToken &&& allocated) begin 
            print_debug(cc, "mkAccumRetile", id);

            input_fifo.deq;
            enq(output_fifo, tagged Tag_EndToken, "mkAccumRetile", id, cc, 0,
                input_fifo.first.id // TODO: Change this
            );
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .x) begin 
            id <= x.id; rank <= x.rank; input_idx <= x.input_idx; output_idx <= x.output_idx; allocated <= True;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumRetile .s) begin 
                acc <= s.acc;
                col_ptr <= s.col_ptr;
            end else begin 
                acc <= 0;
                col_ptr <= 0;
            end 
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_AccumRetile AccumRetileState {acc: acc, col_ptr: col_ptr};
        end
        return state;
    endmethod
endmodule

// Broadcast
interface Broadcast_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

module mkBroadcast#(
    Vector#(BROADCAST_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(BROADCAST_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (Broadcast_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Vector#(BROADCAST_NUM_OUTPUTS, Maybe#(UInt#(32)))) output_idx <- mkReg(replicate(tagged Invalid));
    Reg#(StreamID) id <- mkReg(0);

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_broadcast if (allocated);
        print_debug(cc, "mkBroadcast", id);

        for (UInt#(32) i = 0; i < fromInteger(valueOf(BROADCAST_NUM_OUTPUTS)); i = i + 1) begin 
            if (findElem(tagged Valid i, output_idx) matches tagged Valid .v) begin 
                enq(output_fifos[i], input_fifo.first.body, "mkBroadcast", id, cc, i, 
                    input_fifo.first.id // TODO: Change this
                );
            end 
        end 
        input_fifo.deq;
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Broadcast .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; allocated <= True;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Broadcast BroadcastState {};
        end
        return state;
    endmethod
endmodule

// Flatten
interface Flatten_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

module mkFlatten#(Vector#(FLATTEN_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, Vector#(FLATTEN_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos) (Flatten_IFC);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(StreamID) id <- mkReg(0);
    Reg#(UInt#(32)) rank <- mkReg(0);

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
    Put#(ChannelMessage) output_fifo = output_fifos[output_idx];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_flatten if (allocated);
        print_debug(cc, "mkFlatten", id);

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

            enq(output_fifo, tagged Tag_Data tuple2(data, out_st), "mkFlatten", id, cc, 0, 
                cur.id // TODO: Change this
            );
        end else if (cur.body matches tagged Tag_EndToken) begin
            enq(output_fifo, cur.body, "mkFlatten", id, cc, 0, 
                cur.id // TODO: Change this
            );
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Flatten .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; rank <= x.rank; allocated <= True;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Flatten FlattenState{};
        end
        return state;
    endmethod
endmodule

// Partition
interface Partition_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

// TODO: Subtract the stop token of the select stream from the partition stream. 
module mkPartition#(
    Vector#(PARTITION_NUM_INPUTS, GetS#(ChannelMessage)) input_and_sel_fifo, 
    Vector#(PARTITION_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifo
    ) (Partition_IFC);

    Reg#(StreamID) id <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(UInt#(32)) input_idx <- mkReg(0);
    Reg#(UInt#(32)) sel_idx <- mkReg(0);
    Reg#(Vector#(PARTITION_NUM_OUTPUTS, Maybe#(UInt#(32)))) output_idx <- mkReg(replicate(tagged Invalid));
    Reg#(Int#(32)) min_sel_idx <- mkReg(0);

    let input_fifo = input_and_sel_fifo[input_idx];
    let sel_fifo = input_and_sel_fifo[sel_idx];

    Reg#(Int#(32)) count <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule propagate_end if (
        input_fifo.first.body matches tagged Tag_EndToken &&& 
        allocated &&& 
        input_idx != sel_idx // This here is required to prevent method conflicts
        );
        print_debug(cc, "mkPartition", id);

        input_fifo.deq;
        if (sel_fifo.first.body matches tagged Tag_EndToken) begin
            sel_fifo.deq;
        end else begin
            $error("Error: Expected end token in select FIFO, got", fshow(sel_fifo.first));
            // $finish(-1);
        end
        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin
            if (findElem(tagged Valid i, output_idx) matches tagged Valid .v) begin 
                enq(output_fifo[i], input_fifo.first.body, "mkPartition", id, cc, i, 
                    input_fifo.first.id // TODO: Change this
                );
            end
        end
    endrule

    rule do_partition if (
        input_fifo.first.body matches tagged Tag_Data .current &&& 
        sel_fifo.first.body matches tagged Tag_Data .selected &&& 
        allocated &&&
        input_idx != sel_idx // This here is required to prevent method conflicts 
        );
        print_debug(cc, "mkPartition", id);

        for (UInt#(32) i = 0; i < fromInteger(valueOf(PARTITION_NUM_OUTPUTS)); i = i + 1) begin    
            let selector_idx = findElem(tagged Valid i, output_idx);
            if (selector_idx matches tagged Valid .v &&& tpl_1(selected).Tag_Selector[zeroExtend(v) + unpack(pack(min_sel_idx))] == 1) begin 
                let st_floored = tpl_2(selected) <= 2 ? 0 : tpl_2(selected) - 2;
                enq(output_fifo[i], tagged Tag_Data tuple2(tpl_1(current), tpl_2(current) - st_floored), "mkPartition", id, cc, i, 
                    input_fifo.first.id // TODO: Change this
                );
            end 
        end
        input_fifo.deq;
        sel_fifo.deq;
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Partition .x) begin 
            id <= x.id; input_idx <= x.input_idx; sel_idx <= x.sel_idx; output_idx <= x.output_idx; allocated <= True; min_sel_idx <= x.min_sel_idx;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Flatten FlattenState {};
        end
        return state;
    endmethod
endmodule

// Promote
interface Promote_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

module mkPromote#(
    Vector#(PROMOTE_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(PROMOTE_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (Promote_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(StreamID) id <- mkReg(0);
    Reg#(UInt#(32)) rank <- mkReg(0);

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
    Put#(ChannelMessage) output_fifo = output_fifos[output_idx];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_promote  if (allocated);
        print_debug(cc, "mkPromote", id);

        let cur = input_fifo.first;
        input_fifo.deq;

        if (cur.body matches tagged Tag_Data .current) begin
            let data = tpl_1(current);
            let st = tpl_2(current);
            let st_out = (st >= rank) ? st + 1 : st;
            enq(output_fifo, tagged Tag_Data tuple2(data, st_out), "mkPromote", id, cc, 0, 
                input_fifo.first.id // TODO: Change this
            );
        end else begin
            enq(output_fifo, cur.body, "mkPromote", id, cc, 0, 
                input_fifo.first.id // TODO: Change this
            );
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Promote .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; rank <= x.rank; allocated <= True;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Flatten FlattenState {};
        end
        return state;
    endmethod
endmodule

// Reassemble
interface Reassemble_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

module mkReassemble#(
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, GetS#(ChannelMessage)) input_and_sel_fifos, 
    Vector#(REASSEMBLE_MAX_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifo
    ) (Reassemble_IFC);
    
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(32)))) input_idx <- mkReg(replicate(tagged Invalid));
    Reg#(UInt#(32)) output_idx <- mkReg(0);
    Reg#(StreamID) id <- mkReg(0);
    Reg#(UInt#(32)) num_inputs <- mkReg(0);
    Reg#(UInt#(32)) sel_fifo_idx <- mkReg(0);
    Reg#(UInt#(8)) idx_lo <- mkReg(0);
    Reg#(UInt#(8)) idx_hi <- mkReg(0);
    Reg#(Vector#(MAX_FANIN, Int#(32))) partition_indices <- mkReg(replicate(0));

    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkFIFOF);
    Reg#(Selector) this_selector <- mkReg(0);

    Wire#(UInt#(TLog#(REASSEMBLE_MAX_NUM_INPUTS))) first_to_dequeue <- mkWire;
    Wire#(Selector) current_selector <- mkWire;

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    function has_data_and_is_selected(x) = (tpl_1(x).notEmpty && tpl_2(x) == 1);
    function id_fn(x) = x;
    function sel_fifo = input_and_sel_fifos[sel_fifo_idx];

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1)
        rule fifo_fwd  if (allocated);
            print_debug(cc, "mkReassemble fifo_fwd", id); // TODO: This here is still somewhat weird. Have a second look at this.

            input_fifos[i].enq(input_and_sel_fifos[i].first);
            input_and_sel_fifos[i].deq;
        endrule

    rule get_selector if (sel_fifo.first.body matches tagged Tag_Data .selected &&& this_selector == 0 && allocated);
        print_debug(cc, "mkReassemble get_selector", id);

        this_selector <= tpl_1(selected).Tag_Selector;
        sel_fifo.deq;
    endrule

    rule find_reassemble if (this_selector != 0  && allocated);
        let t = resize(pack(this_selector));
        Vector#(num_inputs, Bit#(1)) select_as_vec = unpack(t);
        let is_selected = map(has_data_and_is_selected, zip(input_fifos, select_as_vec));
        let dequeue_idx = findIndex(id_fn, is_selected);
        if (dequeue_idx matches tagged Valid .index) begin
            first_to_dequeue <= index;
        end
    endrule

    rule do_reassemble if (allocated);
        print_debug(cc, "mkReassemble do_reassemble", id);

        let sel_val = this_selector; // or extract from the selector message as needed
        Bit#(128) sel_val_128 = resize(pack(sel_val));
        UInt#(8) sel_idx = countZerosMSB(sel_val_128);

        if (sel_idx >= idx_lo && sel_idx <= idx_hi) begin
            Int#(32) local_idx = 0;
            Bool picked = False;
            for (Integer i = 0; i < valueOf(MAX_FANIN); i = i + 1) begin
                UInt#(32) pivot_u = unpack(pack(partition_indices[i])); // Int32 -> UInt32
                UInt#(32) sel_u   = extend(sel_idx);
                if (!picked && sel_u < pivot_u) begin
                    local_idx = fromInteger(i);
                    picked = True;
                end
                // If we reach the end, use the last index
                if (!picked && i == valueOf(MAX_FANIN) - 1) begin
                    local_idx = fromInteger(i);
                end
            end

            if (input_fifos[local_idx].notEmpty) begin
                enq(output_fifo[output_idx], input_fifos[local_idx].first.body, "mkReassemble", id, cc, 0, 
                    input_fifos[local_idx].first.id // TODO: Change this
                );
                input_fifos[local_idx].deq;
            end
        end
        this_selector[first_to_dequeue] <= 0; // Clear the selector for the dequeued input
    endrule

    rule do_end if (sel_fifo.first.body matches tagged Tag_EndToken &&& this_selector == 0 &&& allocated);
        print_debug(cc, "mkReassemble do_end", id);
        sel_fifo.deq;
        for (UInt#(32) i = 0; i < fromInteger(valueOf(REASSEMBLE_MAX_NUM_INPUTS)); i = i + 1) begin
            if (findElem(tagged Valid i, input_idx) matches tagged Valid .v) begin 
                input_fifos[i].deq;
            end 
        end
        let sel_val = this_selector; // or extract from the selector message as needed
        Bit#(128) sel_val_128 = resize(pack(sel_val));
        UInt#(8) sel_idx = countZerosMSB(sel_val_128);
        enq(output_fifo[output_idx], tagged Tag_EndToken, "mkReassemble", id, cc, 0, 
            input_fifos[sel_idx % fromInteger(valueOf(MAX_FANIN))].first.id // TODO: Change this
        );
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Reassemble .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; sel_fifo_idx <= x.sel_fifo_idx; allocated <= True; idx_lo <= x.idx_lo; idx_hi <= x.idx_hi; partition_indices <= x.partition_indices;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Reassemble ReassembleState {};
        end
        return state;
    endmethod 
endmodule

// RepeatStatic
interface RepeatStatic_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

module mkRepeatStatic#(Vector#(REPEAT_STATIC_INPUTS, GetS#(ChannelMessage)) input_fifos, Vector#(REPEAT_STATIC_OUTPUTS, Put#(ChannelMessage)) output_fifos) (RepeatStatic_IFC);
    Reg#(Bool) allocated <- mkReg(False);
    
    Reg#(Int#(32)) input_idx <- mkRegU;
    Reg#(Int#(32)) output_idx <- mkRegU;
    Reg#(StreamID) id <- mkRegU;
    Reg#(Int#(32)) num_repeats <- mkRegU;

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
    Put#(ChannelMessage) output_fifo = output_fifos[output_idx];
    Reg#(Int#(32)) count <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_repeat if (count < num_repeats &&& allocated);
        $display("Running repeat");
        print_debug(cc, "mkRepeatStatic", id);

        ChannelMessage cur = input_fifo.first;

        if (cur.body matches tagged Tag_Data .current) begin
            Data to_send = tpl_1(current);
            if (count == num_repeats - 1) begin
                if (to_send matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), True);
                end
                cur = ChannelMessage{body: tagged Tag_Data tuple2(to_send, tpl_2(current) + 1), id: input_fifo.first.id};
            end else begin 
                if (to_send matches tagged Tag_Ref .r) begin
                    to_send = tagged Tag_Ref tuple2(tpl_1(r), False);
                end
                cur = ChannelMessage{body: tagged Tag_Data tuple2(to_send, 0), id: input_fifo.first.id}; // TODO: Change id
            end
        end

        enq(output_fifo, cur.body, "mkRepeatStatic", id, cc, 0, 
            input_fifo.first.id // TODO: Change this
        );

        if (cur.body matches tagged Tag_Data .current) begin // This if is necessary so deallocates are not repeated
            count <= count + 1;
        end else if (cur.body matches tagged Tag_EndToken) begin
            count <= 0;
            input_fifo.deq;
        end
    endrule

    rule dequeue if (count == num_repeats &&& allocated);
        input_fifo.deq;
        count <= 0;
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RepeatStatic .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; allocated <= True; num_repeats <= x.num_repeats;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RepeatStatic .j) begin 
                $display("[CC: %d] Re-allocating repeat static [id:%d]. Had num_repeats: %d, new num_repeats: %d, had count: %d, new count: %d", cc, id, num_repeats, x.num_repeats, count, j.count);
                count <= j.count;
            end else begin 
                count <= 0;
            end 
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_RepeatStatic RepeatStaticState {count: count};
        end
        return state;
    endmethod

endmodule

// TiledReshape
interface TileReshape_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface
// Reshape of Rank 3 with tile-size padding
module mkTiledReshape#(
    Vector#(ACCUM_TILED_RETILE_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_TILED_RETILE_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (TileReshape_IFC);

    Reg#(Bool) allocated <- mkReg(False);

    Reg#(StreamID) id <- mkRegU;
    Reg#(Int#(32)) chunk_size <- mkRegU;
    Reg#(Int#(32)) num_cols <- mkRegU;
    Reg#(Int#(32)) num_rows <- mkRegU;
    Reg#(Maybe#(Scalar)) pad_value <- mkRegU;

    Reg#(Int#(32)) input_idx <- mkRegU;
    Reg#(Int#(32)) output_idx <- mkRegU;

    Reg#(Int#(32)) count_this_rank <- mkRegU;
    Reg#(Int#(32)) row_this_rank <- mkRegU;
    Reg#(Int#(32)) col_this_rank <- mkRegU;
    Reg#(Bool) started_padding <- mkRegU;

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
    Put#(ChannelMessage) output_fifo = output_fifos[output_idx];


    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule reshape if (input_fifo.first.body matches tagged Tag_Data .current &&& allocated);
        $display("Reshape: input: %s", fshow(current));
        $display("Col this rank: %d, Row this rank: %d, count: %d", col_this_rank, row_this_rank, count_this_rank);

        let col = col_this_rank;
        let row = row_this_rank;
        let count = count_this_rank;
        
        print_debug(cc, "mkReshape", id);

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
            enq(output_fifo, input_fifo.first.body, "mkReshape", id, cc, 0, 
                input_fifo.first.id // TODO: Change this
            );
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
            enq(output_fifo, tagged Tag_Data tuple2(tpl_1(current), st_), "mkReshape", id, cc, 0, 
                input_fifo.first.id // TODO: Change this
            );
        end else begin
            let el = input_fifo.first.body.Tag_Data;
            if (started_padding) begin 
                if (pad_value matches tagged Valid .v) begin 
                    let bv_packed = pack(replicate(pad_value.Valid));
                    el = tuple2(tagged Tag_Tile bv_packed, 0);
                end else begin 
                    $display("Would have to pad, but dont have pad value");
                    $finish(-1);
                end 
            end
            if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
                col_this_rank <= 0;
                row_this_rank <= 0;
                if (count + 1 == chunk_size) begin 
                    enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), tpl_2(current) + 1), "mkReshape: Completed Padding", id, cc, 0, 
                        input_fifo.first.id // TODO: Change this
                    );
                    count_this_rank <= 0;
                    started_padding <= False;
                    input_fifo.deq;
                end else begin 
                    enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 2), "mkReshape: Padding", id, cc, 0, 
                        input_fifo.first.id // TODO: Change this
                    );
                    count_this_rank <= count + 1;
                    started_padding <= True;
                end 
            end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 1), "mkReshape: Pad r1", id, cc, 0, 
                    input_fifo.first.id // TODO: Change this
                );
                col_this_rank <= col_this_rank + 1;
                row_this_rank <= row_this_rank + 1;
                started_padding <= True;
            end else if (col_this_rank + 1 < num_cols) begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 0), "mkReshape: Pad r0", id, cc, 0, 
                    input_fifo.first.id // TODO: Change this
                );
                col_this_rank <= col_this_rank + 1;
                started_padding <= True;
            end else begin 
                $display("Reshape: Invalid case");
                $finish(-1);
            end 
        end 
    endrule

    rule pad_from_end if (input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank >= 0  && allocated);
        let count = count_this_rank;
        let bv_packed = pack(replicate(pad_value.Valid));
        let el = tuple2(tagged Tag_Tile bv_packed, 0);

        if (col_this_rank + 1 == num_cols && row_this_rank + 1 == num_rows) begin 
            col_this_rank <= 0;
            row_this_rank <= 0;
            if (count + 1 == chunk_size) begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 3), "mkReshape: Completed Padding", id, cc, 0, 
                    input_fifo.first.id // TODO: Change this
                );
                count_this_rank <= 0;
                input_fifo.deq;
            end else begin 
                enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 2), "mkReshape: Padding", id, cc, 0, 
                    input_fifo.first.id // TODO: Change this
                );
                count_this_rank <= count + 1;
            end 
        end else if (col_this_rank + 1 == num_cols && row_this_rank + 1 < num_rows) begin 
            enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 1), "mkReshape: Pad r1", id, cc, 0, 
                input_fifo.first.id // TODO: Change this
            );
            col_this_rank <= col_this_rank + 1;
            row_this_rank <= row_this_rank + 1;
        end else if (col_this_rank + 1 < num_cols) begin 
            enq(output_fifo, tagged Tag_Data tuple2(tpl_1(el), 0), "mkReshape: Pad r0", id, cc, 0, 
                input_fifo.first.id // TODO: Change this
            );
            col_this_rank <= col_this_rank + 1;
        end else begin 
            $display("Reshape: Invalid case");
            $finish(-1);
        end 
    endrule

    rule pass_end if (input_fifo.first.body matches tagged Tag_EndToken &&& count_this_rank == 0  && allocated);
        print_debug(cc, "mkReshape", id);

        input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkReshape", id, cc, 0, 
            input_fifo.first.id // TODO: Change this
            );
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_TiledReshape .x) begin 
            id <= x.id; chunk_size <= x.chunk_size; num_cols <= x.num_cols; num_rows <= x.num_rows; pad_value <= x.pad_value; allocated <= True;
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
        end else begin 
            allocated <= False;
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
endmodule

// TiledRetileStreamify
interface TiledRetileStreamify_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
endinterface

module mkTiledRetileStreamify#(
    Vector#(TILED_RETILE_STREAMIFY_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(TILED_RETILE_STREAMIFY_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (TiledRetileStreamify_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(StreamID) id <- mkRegU;
    Reg#(Bool) filter_mask <- mkRegU;
    Reg#(Bool) split_row <- mkRegU;
    Reg#(Int#(32)) input_idx <- mkRegU;
    Reg#(Int#(32)) output_idx <- mkRegU;

    GetS#(ChannelMessage) input_fifo = input_fifos[input_idx];
    Put#(ChannelMessage) output_fifo = output_fifos[output_idx];

    Reg#(UInt#(TAdd#(TLog#(TILE_SIZE), 1))) col_idx <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule retile if (input_fifo.first.body matches tagged Tag_Data .current &&& allocated);

        // col_idx is incremented if st_in == 1
        // col_idx is zeroed if st_in == 2 or if it overflows (should be the same)
        // if st >= 1 increment st by 1

        print_debug(cc, "mkTiledRetileStreamify", id);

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
        enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile row, st), "mkTiledRetileStreamify", id, cc, 0,
            input_fifo.first.id // TODO: Change this
        );
    endrule

    rule pass_end if (input_fifo.first.body matches tagged Tag_EndToken &&& allocated);
        print_debug(cc, "mkTiledRetileStreamify", id);

        input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkTiledRetileStreamify", id, cc, 0, 
            input_fifo.first.id // TODO: Change this
            );
        col_idx <= 0;
    endrule

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) allocate(ReconfigurableMetaUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RetileStreamify .x) begin 
            id <= x.id; filter_mask <= x.filter_mask; split_row <= x.split_row; input_idx <= x.input_idx; output_idx <= x.output_idx; allocated <= True;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_RetileStreamify .s) begin 
                col_idx <= s.col_idx;
            end else begin 
                col_idx <= 0;
            end 
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableMetaUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_RetileStreamify TiledRetileStreamifyState {col_idx: col_idx};
        end
        return state;
    endmethod
endmodule


// Definition of encompassing unit 
interface ReconfigurableMetaUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) configure(ReconfigurableMetaUnitSnapshot new_config);
endinterface 

module mkReconfigurableMetaUnit#(
    Vector#(NUM_PORTS, GetS#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, Put#(ChannelMessage)) outputs
) (ReconfigurableMetaUnit_IFC);
    function Get#(ChannelMessage) toGet(InputAdapter_IFC x) = x.get;
    function GetS#(ChannelMessage) toGetS(InputAdapter_IFC x) = x.getS;

    let retile <- mkAccumRetile(inputs, outputs);
    let broadcast <- mkBroadcast(inputs, outputs);
    let flatten <- mkFlatten(inputs, outputs);
    let partition <- mkPartition(inputs, outputs);
    let promote <- mkPromote(inputs, outputs);
    let reassemble <- mkReassemble(inputs, outputs);
    let repeat_static <- mkRepeatStatic(inputs, outputs);
    let tiledreshape <- mkTiledReshape(inputs, outputs);
    let tiledretilestreamify <- mkTiledRetileStreamify(inputs, outputs);

    method ActionValue#(Maybe#(ReconfigurableMetaUnitState)) configure(ReconfigurableMetaUnitSnapshot new_config);
        let retile_old <- retile.allocate(new_config);
        let broadcast_old <- broadcast.allocate(new_config);
        let flatten_old <- flatten.allocate(new_config);
        let partition_old <- partition.allocate(new_config);
        let promote_old <- promote.allocate(new_config);
        let reassemble_old <- reassemble.allocate(new_config);
        let repeat_static_old <- repeat_static.allocate(new_config);
        let tiledreshape_old <- tiledreshape.allocate(new_config);
        let tiledretilestreamify_old <- tiledretilestreamify.allocate(new_config);

        let sid = getStreamID(tpl_1(new_config).Valid);

        let c_to_store = tagged Invalid;
        if (retile_old matches tagged Valid .c) begin 
            c_to_store = retile_old;
        end else if (broadcast_old matches tagged Valid .c) begin 
            c_to_store = broadcast_old;
        end else if (flatten_old matches tagged Valid .c) begin 
            c_to_store = flatten_old;
        end else if (partition_old matches tagged Valid .c) begin 
            c_to_store = partition_old;
        end else if (promote_old matches tagged Valid .c) begin 
            c_to_store = promote_old;
        end else if (reassemble_old matches tagged Valid .c) begin 
            c_to_store = reassemble_old;
        end else if (repeat_static_old matches tagged Valid .c) begin 
            c_to_store = repeat_static_old;
        end else if (tiledreshape_old matches tagged Valid .c) begin 
            c_to_store = tiledreshape_old;
        end else if (tiledretilestreamify_old matches tagged Valid .c) begin 
            c_to_store = tiledretilestreamify_old;
        end

        return c_to_store;
    endmethod
endmodule 

module mkReconfigurableMetaUnitTest (Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) interconnect <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) into_preempt <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) from_preempt <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) preemptrequest <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(StreamID)) resume <- replicateM(mkFIFOF());

    function create_input_adapter(Integer i);
        return mkInputAdapter(
            interconnect[i], 
            preemptrequest[i], 
            from_preempt[i], 
            into_preempt[i],
            resume[i], 
            fromInteger(i), 
            "adapter");
    endfunction 

    let inputs <- genWithM(create_input_adapter);
    let outputs <- replicateM(mkFIFO());

    function to_put(x) = toPut(x);
    function GetS#(ChannelMessage) toGetS(InputAdapter_IFC x) = x.getS;

    let output_ports = map(to_put, outputs);

    ReconfigurableMetaUnit_IFC meta_unit <- mkReconfigurableMetaUnit(
        map(toGetS, inputs), 
        output_ports
    );

    PreemptionTable_IFC#(5, 5, NUM_PORTS) preemption_table <- mkPreemptionTable(
        map(toGet, into_preempt),
        map(toPut, from_preempt),
        map(toGet, preemptrequest)
    );

    ReconfigurableMetaUnitSnapshot cfg_a = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
                RepeatStaticConfig {
                    input_idx: 0,
                    output_idx: 0,
                    id: 0,
                    num_repeats: 1
                }
            
        , tagged Invalid 
    );
    ReconfigurableMetaUnitSnapshot cfg_b = tuple2(
        tagged Valid tagged Tag_RepeatStatic 
            RepeatStaticConfig {
                input_idx: 0,
                output_idx: 0,
                id: 1,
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
                    interconnect[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
                        id: GlobalPortID{sid: 0, pid:0}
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
                    interconnect[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0),
                        id: GlobalPortID{sid: 1, pid:0}
                    });
                    $display("Sent input (2)");
                endaction
            endseq 

            seq 
                while (True) seq 
                    $display("Output: ", fshow(outputs[0].first));
                    outputs[0].deq;
                endseq
            endseq 
        endpar 
    );

endmodule