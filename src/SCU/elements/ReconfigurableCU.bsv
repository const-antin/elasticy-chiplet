import Types::*;
import InputAdapter::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import ReconfigurableMU::*;
import PreemptionTable::*;
import StmtFSM::*;
import ReconfigurationFIFO::*;
import ConfigReg::*;

typedef 4 ACCUM_NUM_INPUTS;
typedef 4 ACCUM_NUM_OUTPUTS; 
typedef 4 UNARYMAP_NUM_INPUTS;
typedef 4 UNARYMAP_NUM_OUTPUTS;
typedef 4 BINARYMAP_NUM_INPUTS;
typedef 4 BINARYMAP_NUM_OUTPUTS;
typedef 4 ACCUM_BIG_TILE_NUM_INPUTS;
typedef 4 ACCUM_BIG_TILE_NUM_OUTPUTS;


typedef enum {
    ADD_FP32,
    SUB_FP32,
    MUL_FP32,
    DIV_FP32,
    LT_FP32,
    MAX_FP32,
    MIN_FP32,
    EXP_FP32,
    POW_FP32,
    COS_FP32,
    SIN_FP32,
    LEQ_FP32,
    MODULO_FP32,
    NEGATE_FP32,
    ID,
    SQUARE_FP32,
    TANH_FP32,
    MATMUL_FP32,
    MATMUL_T_FP32,
    SCALE_ADD_FP32,
    SILU_FP32
} Opcode deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    SubUnitID id;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} UnaryMapConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    SubUnitID id;
    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} BinaryMapConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StopToken rank;
    SubUnitID id;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_input_idx;
    UInt#(TLog#(NUM_PORTS)) partial_output_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateBigTileConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StopToken rank;
    Scalar init;
    SubUnitID id;
    UInt#(TLog#(NUM_PORTS)) input_idx;
    UInt#(TLog#(NUM_PORTS)) output_idx;
} AccumulateConfig deriving (Bits, Eq, FShow);

typedef union tagged {
    AccumulateBigTileConfig Tag_AccumBigTile;
    AccumulateConfig Tag_Accum;
    UnaryMapConfig Tag_UnaryMap;
    BinaryMapConfig Tag_BinaryMap;
} ReconfigurableComputeUnitConfig deriving (Bits, Eq, FShow);

typedef struct {
} BinaryMapState deriving (Bits, Eq, FShow);

typedef struct {
} UnaryMapState deriving (Bits, Eq, FShow);

typedef enum {
    AccumBigTile_Fill,
    AccumBigTile_Accum,
    AccumBigTile_Drain
} AccumBigTileState deriving (Bits, Eq, FShow);

typedef struct {
    Maybe#(Tile) acc;
} AccumulateState deriving (Bits, Eq, FShow);

typedef union tagged {
    AccumBigTileState Tag_AccumBigTile;
    AccumulateState Tag_Accum;
    UnaryMapState Tag_UnaryMap;
    BinaryMapState Tag_BinaryMap;
} ReconfigurableComputeUnitState deriving (Bits, Eq, FShow);

function SubUnitID getSubUnitID(ReconfigurableComputeUnitConfig cfg);
    SubUnitID id;
    case (cfg) matches 
        tagged Tag_UnaryMap .c: id = c.id;
        tagged Tag_BinaryMap .c: id = c.id;
        tagged Tag_AccumBigTile .c: id = c.id;
        tagged Tag_Accum .c: id = c.id;
        default: begin 
            let a = $display("SubUnitID not found");
            let b = $finish();
        end 
    endcase 
    return id;
endfunction 

// All data required to preempt/resume a compute-node
typedef Tuple2#(Maybe#(ReconfigurableComputeUnitConfig), Maybe#(ReconfigurableComputeUnitState)) ReconfigurableComputeUnitSnapshot;

interface ALU;
    method ActionValue#(Tile) compute_unary(Tile x, Opcode opc);
    method ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc);
endinterface

module mkALU(ALU);
    Reg#(void) done <- mkRegU;

    method ActionValue#(Tile) compute_unary(Tile x, Opcode opc);
        done <= ?;
        return x;
    endmethod

    method ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc);
        done <= ?;
        return x;
    endmethod
endmodule 

interface Accum_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkAccum#(
    // Interface to ALU
    function ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc),

    // General IO
    Vector#(ACCUM_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos,  
    Vector#(ACCUM_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos
    ) (Accum_IFC);

    Reg#(SubUnitID) id <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    Reg#(Bool) allocated <- mkReg(False);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);
    
    Wire#(Bool) activityWire <- mkDWire(False);

    let in = input_fifos[input_idx];
    let out = output_fifos[output_idx];

    rule run if (allocated);
        Bool activity = False;
        if (in.notEmpty &&& in.first.body matches tagged Tag_Data .current &&& acc matches tagged Invalid) begin 
            let data = tpl_1(current);
            let st = tpl_2(current);
            Tile out_tile = data.Tag_Tile;

            if (st >= rank &&& out.notFull) begin 
                let out_rank = st - rank;
                acc <= tagged Invalid;
                out.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out_tile, out_rank), id: in.first.id});
                in.deq;
                activity = True;
            end else begin
                in.deq;
                acc <= tagged Valid out_tile;
                activity = True;
            end
        end else if (in.notEmpty &&& in.first.body matches tagged Tag_Data .current &&& acc matches tagged Valid .tile) begin 
            let data = tpl_1(current);
            let tile2 = data.Tag_Tile;
            Tile out_tile <- compute_binary(tile, tile2, opc);
            let st = tpl_2(current);

            if (st >= rank &&& out.notFull) begin 
                in.deq;
                let out_rank = st - rank;
                acc <= tagged Invalid;
                out.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out_tile, out_rank), id: in.first.id});
                activity = True;
            end else begin
                in.deq;
                acc <= tagged Valid out_tile;
                activity = True;
            end
        end else if (in.notEmpty &&& out.notFull &&& in.first.body matches tagged Tag_EndToken) begin 
            in.deq;
            out.enq(ChannelMessage {body: tagged Tag_EndToken, id: in.first.id});
            activity = True;
        end 
        
        for (UInt#(32) i = 0; i < fromInteger(valueOf(ACCUM_NUM_OUTPUTS)); i = i + 1) begin
            if (i != extend(output_idx) &&& i != extend(input_idx) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end
        activityWire <= activity;
    endrule

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Accum .x) begin 
            id <= x.id; rank <= x.rank; input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc; allocated <= True;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_Accum .s) begin 
                acc <= s.acc;
            end 
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Accum AccumulateState {acc: acc};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

interface UnaryMap_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkUnaryMap#(
    // ALU Interface
    function ActionValue#(Tile) compute_unary(Tile x, Opcode opc),
    // General IO
    Vector#(UNARYMAP_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(UNARYMAP_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos
    ) (UnaryMap_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(SubUnitID) id <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    
    Wire#(Bool) activityWire <- mkDWire(False);
 
    FIFOF#(ChannelMessage) input_fifo = input_fifos[input_idx];
    FIFOF#(ChannelMessage) output_fifo = output_fifos[output_idx];

    rule map_attach_inputs if (allocated);
        Bool activity = False;
        // $display("Running unary map");
        // $display("Unany: Allocated: %d, Input_fifo not empty: %d, Output_fifo not full: %d", allocated, input_fifo.notEmpty, output_fifo.notFull);
        if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_Data .current) begin 
            // $display("Computing in unarymap");
            let data = tpl_1(current);
            let tile = data.Tag_Tile;
            let out <- compute_unary(tile, opc);
            // $display("UnaryMap: Output: ", fshow(out));
            output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current)), id: input_fifo.first.id});
            input_fifo.deq;
            activity = True;
        end else if (input_fifo.notEmpty &&& output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken) begin 
            input_fifo.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id});
            activity = True;
        end 
        
        for (UInt#(32) i = 0; i < fromInteger(valueOf(UNARYMAP_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(output_idx) &&& i != extend(input_idx) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end
        activityWire <= activity;
    endrule 

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
        $display("Allocated UnaryMap.");
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc; allocated <= True;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_UnaryMap UnaryMapState {};
        end
        return state;

    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

module mkUnaryMapBypassTest (Empty);
    let input_fifos <- replicateM(mkReconfigurationFIFO);
    let output_fifos <- replicateM(mkReconfigurationFIFO);
    let cu <- mkALU;

    function FIFOF#(ChannelMessage) tofifof(ReconfigurationFIFO#(ChannelMessage) x) = x.fifof;

    let bypass <- mkUnaryMap(
        cu.compute_unary,
        map(tofifof, input_fifos),
        map(tofifof, output_fifos)
    );
    let bypass2 <- mkBinaryMap(
        cu.compute_binary,
        map(tofifof, input_fifos),
        map(tofifof, output_fifos)
    );

    ReconfigurableComputeUnitConfig cfg = tagged Tag_UnaryMap 
        UnaryMapConfig {
            opc: NEGATE_FP32, 
            id: 1, 
            input_idx: 0,
            output_idx: 0
        };

    mkAutoFSM (
        par 
        seq 
            action let x <- bypass.allocate(tuple2(tagged Valid cfg, tagged Invalid)); endaction 
            tofifof(input_fifos[0]).enq(unpack(0));
        endseq 
        seq 
            while (True) seq 
                action 
                    let t = output_fifos[0].fifof.first;
                    output_fifos[0].fifof.deq;
                    $display("t: ", t);
                endaction 
            endseq 
        endseq 
        endpar 
    );
endmodule 

interface BinaryMap_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
    method ActionValue#(Maybe#(BinaryMapState)) allocate_raw(Tuple2#(Maybe#(BinaryMapConfig), Maybe#(BinaryMapState)) new_config);
    method Bool active();
endinterface

module mkBinaryMap#(
    // Interface to ALU
    function ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc),
    // General IO
    Vector#(BINARYMAP_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(BINARYMAP_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos
    ) (BinaryMap_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) input_idx <- mkReg(replicate(0));
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    Reg#(SubUnitID) id <- mkReg(0);
    
    Wire#(Bool) activityWire <- mkDWire(False);

    let input_fifo1 = input_fifos[input_idx[0]];
    let input_fifo2 = input_fifos[input_idx[1]];
    let output_fifo = output_fifos[output_idx];

    rule run if (allocated && input_idx[0] != input_idx[1]);
        Bool activity = False;
        if (input_fifo1.notEmpty &&& input_fifo2.notEmpty &&& output_fifo.notFull &&& input_fifo1.first.body matches tagged Tag_Data .current_1 &&& input_fifo2.first.body matches tagged Tag_Data .current_2) begin 
            let data1 = tpl_1(current_1);
            let data2 = tpl_1(current_2);
            let tile1 = data1.Tag_Tile;
            let tile2 = data2.Tag_Tile;
            let out <- compute_binary(tile1, tile2, opc);
            output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current_1)), id: input_fifo1.first.id});
            activity = True;
        end else if (input_fifo1.notEmpty &&& input_fifo2.notEmpty &&& output_fifo.notFull &&& input_fifo1.first.body matches tagged Tag_EndToken &&& input_fifo2.first.body matches tagged Tag_EndToken) begin 
            input_fifo1.deq;
            input_fifo2.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo1.first.id});
            activity = True;
        end else if (input_fifo1.notEmpty &&& input_fifo2.notEmpty) begin 
            input_fifo1.deq;
            input_fifo2.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo1.first.id});
            activity = True;
            $display("Error in Map: Invalid combination of inputs. Left: %s, Right: %s", fshow(input_fifo1.first), fshow(input_fifo2.first));
            $finish(-1);
        end
        
        for (UInt#(32) i = 0; i < fromInteger(valueOf(BINARYMAP_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(output_idx) &&& i != extend(input_idx[0]) &&& i != extend(input_idx[1]) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end     
        activityWire <= activity;
    endrule

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_BinaryMap .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc; allocated <= True;
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_BinaryMap BinaryMapState {};
        end
        return state;
    endmethod 

    method ActionValue#(Maybe#(BinaryMapState)) allocate_raw(Tuple2#(Maybe#(BinaryMapConfig), Maybe#(BinaryMapState)) new_config);
        if (tpl_1(new_config) matches tagged Valid .x) begin 
            id <= x.id; input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc; allocated <= True;
        end
        
        Maybe#(BinaryMapState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid BinaryMapState {};
        end
        return state;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

endmodule

interface Scan_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
endinterface

// TODO: Implement Scan
module mkScan#(Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Scan_IFC);

endmodule 

interface AccumBigTile_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
    method Bool active();
endinterface

module mkAccumBigTile#(
    // Interface to ALU
    function ActionValue#(Tile) compute_binary(Tile x, Tile y, Opcode opc),

    // General IO
    Vector#(ACCUM_BIG_TILE_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_BIG_TILE_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos
    ) (AccumBigTile_IFC);

    Reg#(SubUnitID) id <- mkReg(0);
    Reg#(StopToken) rank <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) input_idx <- mkReg(replicate(0));
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) output_idx <- mkReg(replicate(0));
    Reg#(Opcode) opc <- mkReg(ADD_FP32);

    let input_fifo = input_fifos[input_idx[0]];
    let partial_input_fifo = input_fifos[input_idx[1]];
    let partial_output_fifo = output_fifos[output_idx[0]];
    let output_fifo = output_fifos[output_idx[1]];

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);
    
    Wire#(Bool) activityWire <- mkDWire(False);

    rule run if (allocated &&& input_idx[0] != input_idx[1] &&& output_idx[0] != output_idx[1] );
        Bool activity = False;
        // Foward end
        if (input_fifo.notEmpty &&& partial_output_fifo.notFull &&& input_fifo.first.body matches tagged Tag_EndToken) begin 
            input_fifo.deq;
            partial_output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: input_fifo.first.id});
            activity = True;
        end // Forward end (2)
        else if (partial_input_fifo.notEmpty &&& output_fifo.notFull &&& partial_input_fifo.first.body matches tagged Tag_EndToken) begin 
            partial_input_fifo.deq;
            output_fifo.enq(ChannelMessage {body: tagged Tag_EndToken, id: partial_input_fifo.first.id});
            activity = True;
        end // fill
        else if (input_fifo.notEmpty &&& partial_output_fifo.notFull &&& state == AccumBigTile_Fill) begin 
            let cur = input_fifo.first;
            input_fifo.deq;
            let st = tpl_2(cur.body.Tag_Data);
            partial_output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile tpl_1(cur.body.Tag_Data).Tag_Tile, st), id: cur.id});
            if (st >= rank) begin
                state <= AccumBigTile_Drain;
            end else if (st == 2) begin 
                state <= AccumBigTile_Accum;
            end
            activity = True;
        end // accumulate 
        else if (input_fifo.notEmpty &&& partial_input_fifo.notEmpty &&& partial_output_fifo.notFull &&& state == AccumBigTile_Accum) begin 
            let cur = input_fifo.first;
            let acc = partial_input_fifo.first;
            let out <- compute_binary(tpl_1(cur.body.Tag_Data).Tag_Tile, tpl_1(acc.body.Tag_Data).Tag_Tile, opc);

            input_fifo.deq;
            partial_input_fifo.deq;

            let st = tpl_2(cur.body.Tag_Data);
            if (st >= rank) begin
                state <= AccumBigTile_Drain;
            end

            partial_output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out, st), id: cur.id});
            activity = True;
        end // drain
        else if (partial_input_fifo.notEmpty &&& output_fifo.notFull &&& state == AccumBigTile_Drain) begin 
            let cur_in = partial_input_fifo.first.body;
            partial_input_fifo.deq;

            let data = cur_in.Tag_Data;
            let st = tpl_2(data);

            StopToken out_st;
            if (st >= rank) begin
                out_st = st - rank + 2;
            end else begin 
                out_st = st;
            end

            if (st >= rank) begin  
                state <= AccumBigTile_Fill;
            end

            output_fifo.enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile tpl_1(data).Tag_Tile, out_st), id: partial_input_fifo.first.id});
            activity = True;
        end

        for (UInt#(32) i = 0; i < fromInteger(valueOf(ACCUM_BIG_TILE_NUM_INPUTS)); i = i + 1) begin
            if (i != extend(output_idx[0]) &&& i != extend(output_idx[1]) &&& i != extend(input_idx[0]) &&& i != extend(input_idx[1]) &&& input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                output_fifos[i].enq(input_fifos[i].first);
                input_fifos[i].deq;
                activity = True;
            end
        end
        activityWire <= activity;
    endrule
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumBigTile .x) begin 
            id <= x.id; rank <= x.rank; input_idx <= cons(x.input_idx, cons(x.partial_input_idx, nil)); output_idx <= cons(x.partial_output_idx, cons(x.output_idx, nil)); opc <= x.opc; allocated <= True;
            if (tpl_2(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumBigTile .s) begin 
                state <= s;
            end 
        end else begin 
            allocated <= False;
        end 

        Maybe#(ReconfigurableComputeUnitState) state_ = tagged Invalid;
        if (allocated) begin 
            state_ = tagged Valid tagged Tag_AccumBigTile state;
        end
        return state_;

    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Definition of encompassing unit 
interface ReconfigurableComputeUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) configure(ReconfigurableComputeUnitSnapshot new_config);
    method Bool active();
endinterface 

module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs
) (ReconfigurableComputeUnit_IFC);

    ALU alu <- mkALU();
    Reg#(Bool) any <- mkConfigReg(False);

    // TODO: Actually insert ALU logic

    let accum <- mkAccum(alu.compute_binary, inputs, outputs);
    let unarymap <- mkUnaryMap(alu.compute_unary, inputs, outputs);
    let binarymap <- mkBinaryMap(alu.compute_binary, inputs, outputs);
    let accumbigtile <- mkAccumBigTile(alu.compute_binary, inputs, outputs);

    rule pass_none if (!any);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin
                outputs[i].enq(inputs[i].first);
                inputs[i].deq;
            end
        end     
    endrule 
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) configure(ReconfigurableComputeUnitSnapshot new_config);
        Bool new_any = False;

        Vector#(4, Maybe#(ReconfigurableComputeUnitState)) c_old;
        c_old[0] <- accum.allocate(new_config);
        c_old[1] <- unarymap.allocate(new_config);
        c_old[2] <- binarymap.allocate(new_config);
        c_old[3] <- accumbigtile.allocate(new_config);

        let sid;
        if (tpl_1(new_config) matches tagged Valid .v) begin 
            new_any = True;
            $display("The StreamID is ", fshow(v));
            sid = getSubUnitID(tpl_1(new_config).Valid);
        end else begin 
            $display("Error at configure of RCU.");
            $finish(-1);
        end 
        $display("SID for this one: ", sid);

        Maybe#(ReconfigurableComputeUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 4; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        any <= new_any;
        return c_to_store;
    endmethod
    
    method Bool active();
        return accum.active() || unarymap.active() || binarymap.active() || accumbigtile.active();
    endmethod
endmodule 

module mkReconfigurableComputeUnitTest (Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) interconnect <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) into_preempt <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) from_preempt <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) preemptrequest <- replicateM(mkFIFOF());
    FIFOF#(StreamID) unblock_token <- mkFIFOF();

    function create_input_adapter(i);
        return mkInputAdapter(
            interconnect[i], 
            preemptrequest[i], 
            from_preempt[i], 
            into_preempt[i], 
            unblock_token,
            fromInteger(i), 
            "adapter");
    endfunction 

    let inputs <- genWithM(create_input_adapter);
    function FIFOF#(ChannelMessage) toFIFOF(InputAdapter_IFC x) = x.fifof;

    let outputs <- replicateM(mkFIFOF());

    ReconfigurableComputeUnit_IFC compute_unit <- mkReconfigurableComputeUnit(
        map(toFIFOF, inputs), 
        outputs
    );

    PreemptionTable_IFC#(8, 5, NUM_PORTS) preemption_table <- mkPreemptionTable(
        map(toGet, into_preempt),
        map(toPut, from_preempt),
        map(toGet, preemptrequest)
    );

    ReconfigurableComputeUnitSnapshot cfg_a = tuple2(
        tagged Valid tagged Tag_BinaryMap 
                BinaryMapConfig {
                    opc: ADD_FP32,
                    id: 0,
                    input_idx: cons(0, cons(1, nil)),
                    output_idx: 0
                }
            
        , tagged Invalid 
    );
    ReconfigurableComputeUnitSnapshot cfg_b = tuple2(
        tagged Valid tagged Tag_UnaryMap 
            UnaryMapConfig {
                opc: NEGATE_FP32, 
                id: 1, 
                input_idx: 0,
                output_idx: 0
            }
        
        , tagged Invalid
    );

    let fsm <- mkAutoFSM (
        par 
            seq 
                action 
                    let x <- compute_unit.configure(
                        cfg_a
                    );
                    $display("Configured (x)");
                endaction 
// 
                repeat (2)
                action 
                    interconnect[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 0, compute_type: ComputeType_CU }, pid:0}
                    });
                    interconnect[1].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 1, compute_type: ComputeType_CU }, pid:1}
                    });
                    $display("Sent input ");
                endaction 
// 
                action 
                    let x <- compute_unit.configure(
                        cfg_b
                    );
                    $display("Configured (y)");
                endaction 
                
                action 
                    interconnect[0].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0),
                        id: GlobalPortID{sid: InstructionIdx { id: 1, compute_type: ComputeType_CU }, pid:0}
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

module mkAccumTest (Empty);
    ALU alu <- mkALU;
    Vector#(ACCUM_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkFIFOF);
    Vector#(ACCUM_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkFIFOF);

    Accum_IFC accum <- mkAccum(alu.compute_binary, input_fifos, output_fifos);

    mkAutoFSM(
        par 
        seq 
            action 
            let state <- accum.allocate(tuple2(
                tagged Valid tagged Tag_Accum AccumulateConfig {
                    opc: ADD_FP32,
                    rank: 0,
                    id: 0,
                    input_idx: 0,
                    output_idx: 0
                },
                tagged Invalid
            ));
            endaction 
            action 
                input_fifos[0].enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 10), id: GlobalPortID {sid: InstructionIdx { id: 0, compute_type: ComputeType_CU }, pid: 0}});
                input_fifos[1].enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: GlobalPortID {sid: InstructionIdx { id: 0, compute_type: ComputeType_CU }, pid: 1}});
            endaction
            endseq 
            action 
                $display("Output: %s", fshow(output_fifos[1].first));
                output_fifos[1].deq;
            endaction 
            action 
                $display("Output: %s", fshow(output_fifos[0].first));
                output_fifos[0].deq;
            endaction 
        endpar 
    );
endmodule 