import Types::*;
import InputAdapter::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import ReconfigurableMU::*;
import PreemptionTable::*;
import StmtFSM::*;
import FIFOF::*;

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
    StreamID id;
    Int#(32) input_idx;
    Int#(32) output_idx;
} UnaryMapConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StreamID id;
    Vector#(2, Int#(32)) input_idx;
    Int#(32) output_idx;
} BinaryMapConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StopToken rank;
    StreamID id;
    Int#(32) input_idx;
    Int#(32) partial_input_idx;
    Int#(32) partial_output_idx;
    Int#(32) output_idx;
} AccumulateBigTileConfig deriving (Bits, Eq, FShow);

typedef struct {
    Opcode opc;
    StopToken rank;
    Scalar init;
    StreamID id;
    Int#(32) input_idx;
    Int#(32) output_idx;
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

function StreamID getStreamID(ReconfigurableComputeUnitConfig cfg);
    StreamID id = 0;
    case (cfg) matches 
        tagged Tag_UnaryMap .c: id = c.id;
        tagged Tag_BinaryMap .c: id = c.id;
        tagged Tag_AccumBigTile .c: id = c.id;
        tagged Tag_Accum .c: id = c.id;
        default: begin 
            let a = $display("Stream ID not found");
            let b = $finish();
        end 
    endcase 
    return id;
endfunction 

// All data required to preempt/resume a compute-node
typedef Tuple2#(Maybe#(ReconfigurableComputeUnitConfig), Maybe#(ReconfigurableComputeUnitState)) ReconfigurableComputeUnitSnapshot;


interface Accum_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
endinterface

module mkAccum#(
    // Interface to ALU
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 

    // General IO
    Vector#(ACCUM_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos,  
    Vector#(ACCUM_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (Accum_IFC);

    Reg#(StreamID) id <- mkReg(0);
    Reg#(UInt#(32)) rank <- mkReg(0);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    Reg#(Bool) allocated <- mkReg(False);
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);

    let in = input_fifos[input_idx];
    let out = output_fifos[output_idx];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule do_accum_start if (in.first.body matches tagged Tag_Data .current &&& allocated &&& acc matches tagged Invalid);
        print_debug(cc, "mkAccum", id);
        in.deq;

        let data = tpl_1(current);
        let st = tpl_2(current);

        Tile out_tile = data.Tag_Tile;

        if (st >= rank) begin 
            let out_rank = st - rank;
            acc <= tagged Invalid;
            enq(out, tagged Tag_Data tuple2(tagged Tag_Tile out_tile, out_rank), "mkAccum", id, cc, 0, in.first.id);
        end else begin
            acc <= tagged Valid out_tile;
        end
    endrule

    rule do_accum_fill if (in.first.body matches tagged Tag_Data .current &&& allocated &&& acc matches tagged Valid .tile);
        print_debug(cc, "mkAccum", id);
        let data = tpl_1(current);
        let tile2 = data.Tag_Tile;
        inputs_to_alu[0] <= tile;
        inputs_to_alu[1] <= tile2;
        opcode_to_alu <= opc;
    endrule 

    rule do_accum_drain if (in.first.body matches tagged Tag_Data .current &&& allocated &&& acc matches tagged Valid .tile);
        Tile out_tile = from_alu;
        in.deq;
        let st = tpl_2(current);

        if (st >= rank) begin 
            let out_rank = st - rank;
            acc <= tagged Invalid;
            enq(out, tagged Tag_Data tuple2(tagged Tag_Tile out_tile, out_rank), "mkAccum", id, cc, 0, in.first.id);
        end else begin
            acc <= tagged Valid out_tile;
        end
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
endmodule

interface UnaryMap_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
endinterface

module mkUnaryMap#(
    // ALU Interface
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 
    // General IO
    Vector#(UNARYMAP_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(UNARYMAP_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (UnaryMap_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(StreamID) id <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);

    GetS#(ChannelMessage) input_fifo = input_fifos[0];
    Put#(ChannelMessage) output_fifo = output_fifos[0];

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule map_attach_inputs if (allocated &&& input_fifo.first.body matches tagged Tag_Data .current);
        inputs_to_alu[0] <= tpl_1(current).Tag_Tile;
        opcode_to_alu <= opc;    
    endrule 

    rule map_send_result if (allocated &&& input_fifo.first.body matches tagged Tag_Data .current);
        let out = from_alu;
        input_fifo.deq;
        enq(output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current)), "mkUnaryMap", id, cc, 0, input_fifo.first.id);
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
endmodule

interface BinaryMap_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
    method ActionValue#(Maybe#(BinaryMapState)) allocate_raw(Tuple2#(Maybe#(BinaryMapConfig), Maybe#(BinaryMapState)) new_config);
endinterface

module mkBinaryMap#(
    // Interface to ALU
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 
    // General IO
    Vector#(NUM_PORTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(NUM_PORTS, Put#(ChannelMessage)) output_fifo
    ) (BinaryMap_IFC);

    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(2, (Int#(32)))) input_idx <- mkReg(replicate(0));
    Reg#(Int#(32)) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_FP32);
    Reg#(StreamID) id <- mkReg(0);

    let input_fifo1 = input_fifos[0];
    let input_fifo2 = input_fifos[1];
    Reg#(Int#(32)) count <- mkReg(0);
    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    (* preempts = "(map_attach_inputs, map_send_results, pass_end), error" *)

    rule map_attach_inputs if (input_fifo1.first.body matches tagged Tag_Data .current_1 &&& input_fifo2.first.body matches tagged Tag_Data .current_2 &&&allocated);
        inputs_to_alu[0] <= tpl_1(current_1).Tag_Tile;
        inputs_to_alu[1] <= tpl_1(current_2).Tag_Tile;
        opcode_to_alu <= opc;
        $display("ST1: %d, ST2: %d, count: %d, id: %d", tpl_2(current_1), tpl_2(current_2), count, id);
        if (tpl_2(current_2) != tpl_2(current_1)) begin
            $error("id: %d, Stop tokens are not the same at cycle %d, left: %d, right: %d", id, count, tpl_2(current_1), tpl_2(current_2));
            $finish;
        end
    endrule 

    rule map_send_results if (input_fifo1.first.body matches tagged Tag_Data .current_1 &&& input_fifo2.first.body matches tagged Tag_Data .current_2 &&&allocated);
        input_fifo1.deq;
        input_fifo2.deq;
        let out = from_alu;
        enq(output_fifo[0], tagged Tag_Data tuple2(tagged Tag_Tile out, tpl_2(current_1)), "mkBinaryMap", id, cc, 0, input_fifo1.first.id);
        count <= count + 1;
    endrule 

    rule pass_end if (input_fifo1.first.body matches tagged Tag_EndToken &&& input_fifo2.first.body matches tagged Tag_EndToken &&& allocated);
        input_fifo1.deq;
        input_fifo2.deq;
        enq(output_fifo[0], tagged Tag_EndToken, "mkBinaryMap End", id, cc, 0, input_fifo1.first.id);
    endrule 

    rule error  if (allocated);
        input_fifo1.deq;
        input_fifo2.deq;
        enq(output_fifo[0], tagged Tag_EndToken, "mkBinaryMap Error", id, cc, 0, input_fifo1.first.id);
        $display("Error in Map: Invalid combination of inputs. Left: %s, Right: %s", fshow(input_fifo1.first), fshow(input_fifo2.first));
        $finish(-1);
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

endmodule

interface Scan_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
endinterface

// TODO: Implement Scan
module mkScan#(Vector#(2, Wire#(ChannelMessage)) inputs_to_alu, Wire#(Opcode) opcode_to_alu, Wire#(ChannelMessage) from_alu, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Scan_IFC);

endmodule 



interface AccumBigTile_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
endinterface

module mkAccumBigTile#(
    // Interface to ALU
    Vector#(2, Wire#(Tile)) inputs_to_alu, 
    Wire#(Opcode) opcode_to_alu, 
    Wire#(Tile) from_alu, 

    // General IO
    Vector#(ACCUM_BIG_TILE_NUM_INPUTS, GetS#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_BIG_TILE_NUM_OUTPUTS, Put#(ChannelMessage)) output_fifos
    ) (AccumBigTile_IFC);

    Reg#(StreamID) id <- mkReg(0);
    Reg#(UInt#(32)) rank <- mkReg(0);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Vector#(2, Int#(32))) input_idx <- mkReg(replicate(0));
    Reg#(Vector#(2, Int#(32))) output_idx <- mkReg(replicate(0));
    Reg#(Opcode) opc <- mkReg(ADD_FP32);

    let input_fifo = input_fifos[0];
    let partial_input_fifo = input_fifos[1];
    let partial_output_fifo = output_fifos[0];
    let output_fifo = output_fifos[1];

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule incr_cycle;
        cc <= cc + 1;
    endrule

    rule forward_end if (input_fifo.first.body matches tagged Tag_EndToken &&& allocated);
        print_debug(cc, "mkAccumBigTile", id);

        input_fifo.deq;
        enq(partial_output_fifo, tagged Tag_EndToken, "mkAccumBigTile", id, cc, 0, input_fifo.first.id);
    endrule

    rule forward_end_2 if (partial_input_fifo.first.body matches tagged Tag_EndToken &&& allocated);
        print_debug(cc, "mkAccumBigTile", id);

        partial_input_fifo.deq;
        enq(output_fifo, tagged Tag_EndToken, "mkAccumBigTile", id, cc, 1, input_fifo.first.id);
    endrule

    rule fill if (state == AccumBigTile_Fill  && allocated);
        print_debug(cc, "mkAccumBigTile", id);

        let cur = input_fifo.first;
        input_fifo.deq;
        
        let st = tpl_2(cur.body.Tag_Data);
        enq(partial_output_fifo, cur.body, "mkAccumBigTile", id, cc, 0, input_fifo.first.id);

        if (st >= rank) begin
            state <= AccumBigTile_Drain;
        end else if (st == 2) begin 
            state <= AccumBigTile_Accum;
        end
    endrule

    rule accumulate_attach if (state == AccumBigTile_Accum  && allocated);
        print_debug(cc, "mkAccumBigTile", id);

        let add = input_fifo.first.body;
        let acc = partial_input_fifo.first.body;

        inputs_to_alu[0] <= tpl_1(add.Tag_Data).Tag_Tile;
        inputs_to_alu[1] <= tpl_1(acc.Tag_Data).Tag_Tile;        
    endrule

    rule accumulate_drain if (state == AccumBigTile_Accum && allocated);
        input_fifo.deq;
        partial_input_fifo.deq;

        let st = tpl_2(input_fifo.first.body.Tag_Data);
        let out = from_alu;

        if (st >= rank) begin 
            state <= AccumBigTile_Drain;
        end 

        enq(partial_output_fifo, tagged Tag_Data tuple2(tagged Tag_Tile out, st), "mkAccumBigTile", id, cc, 0, input_fifo.first.id);
    endrule 

    rule drain if (state == AccumBigTile_Drain && allocated);
        print_debug(cc, "mkAccumBigTile", id);

        let cur_in = partial_input_fifo.first.body;
        partial_input_fifo.deq;

        let data = cur_in.Tag_Data;
        let st = tpl_2(data);

        UInt#(32) out_st;
        if (st >= rank) begin
            out_st = st - rank + 2;
        end else begin 
            out_st = st;
        end

        if (st >= rank) begin
            state <= AccumBigTile_Fill;
        end

        enq(output_fifo, tagged Tag_Data tuple2(tpl_1(data), out_st), "mkAccumBigTile", id, cc, 1, partial_input_fifo.first.id);
    endrule
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) allocate(ReconfigurableComputeUnitSnapshot snapshot);
        if (tpl_1(snapshot) matches tagged Valid .v &&& v matches tagged Tag_AccumBigTile .x) begin 
            id <= x.id; rank <= x.rank; input_idx <= {cons(x.input_idx, cons(x.partial_input_idx, nil))}; output_idx <= {cons(x.partial_output_idx, cons(x.output_idx, nil))}; opc <= x.opc; allocated <= True;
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
endmodule

// Definition of encompassing unit 
interface ReconfigurableComputeUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) configure(ReconfigurableComputeUnitSnapshot new_config);
endinterface 

function Vector#(NUM_PORTS, Bool) get_passthrough_ports(ReconfigurableComputeUnitConfig cfg); 

    Vector#(NUM_PORTS, Bool) selected_inputs = replicate(False);
    Vector#(NUM_PORTS, Bool) selected_outputs = replicate(False);

    case (cfg) matches 
        tagged Tag_UnaryMap .m: begin 
            selected_inputs[m.input_idx] = True; 
            selected_outputs[m.output_idx] = True; end 
        tagged Tag_BinaryMap .m: begin 
            selected_inputs[m.input_idx[0]] = True; 
            selected_inputs[m.input_idx[1]] = True; 
            selected_outputs[m.output_idx] = True; 
            end 
        tagged Tag_AccumBigTile .m: begin 
            selected_inputs[m.input_idx[0]] = True; 
            selected_inputs[m.input_idx[1]] = True; 
            selected_outputs[m.output_idx[0]] = True; 
            selected_outputs[m.output_idx[1]] = True; 
            end 
        tagged Tag_Accum .m: begin 
            selected_inputs[m.input_idx] = True; 
            selected_outputs[m.output_idx] = True; 
            end 
        default: begin 
            let x = $display("Error at get_passthrough_ports of RCU.");
            let y = $finish(-1);
        end 
    endcase 
    return (~selected_inputs & ~selected_outputs);
endfunction 

module ALUInterface; 

endmodule

module mkALU(ALUInterface);

endmodule 

module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, GetS#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, Put#(ChannelMessage)) outputs
) (ReconfigurableComputeUnit_IFC);

    let accum_to_alu <- replicateM(mkWire);
    let unarymap_to_alu <- replicateM(mkWire);
    let binarymap_to_alu <- replicateM(mkWire);
    let accumbigtile_to_alu <- replicateM(mkWire);

    let accum_to_alu_op <- mkWire;
    let unarymap_to_alu_op <- mkWire;
    let binarymap_to_alu_op <- mkWire;
    let accumbigtile_to_alu_op <- mkWire;

    let alu_result <- mkWire();

    rule accum_r;
        let x = accum_to_alu[0];
        let y = accum_to_alu[1];
        let z = accum_to_alu_op;
        alu_result <= x;
    endrule 

    rule unary_r;
        let x = unarymap_to_alu[0];
        let y = unarymap_to_alu[1];
        let z = unarymap_to_alu_op;
        alu_result <= x;
    endrule

    rule binary_r;
        let x = binarymap_to_alu[0];
        let y = binarymap_to_alu[1];
        let z = binarymap_to_alu_op;
        alu_result <= x;
    endrule

    rule bigtile_r;
        let x = accumbigtile_to_alu[0];
        let y = accumbigtile_to_alu[1];
        let z = accumbigtile_to_alu_op;
        alu_result <= x;
    endrule 

    // TODO: Actually insert ALU logic

    let accum <- mkAccum(accum_to_alu, accum_to_alu_op, alu_result, inputs, outputs);
    let unarymap <- mkUnaryMap(unarymap_to_alu, unarymap_to_alu_op, alu_result, inputs, outputs);
    let binarymap <- mkBinaryMap(binarymap_to_alu, binarymap_to_alu_op, alu_result, inputs, outputs);
    let accumbigtile <- mkAccumBigTile(accumbigtile_to_alu, accumbigtile_to_alu_op, alu_result, inputs, outputs);

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) configure(ReconfigurableComputeUnitSnapshot new_config);
        Vector#(4, Maybe#(ReconfigurableComputeUnitState)) c_old;
        c_old[0] <- accum.allocate(new_config);
        c_old[1] <- unarymap.allocate(new_config);
        c_old[2] <- binarymap.allocate(new_config);
        c_old[3] <- accumbigtile.allocate(new_config);

        let sid = 0;
        if (tpl_1(new_config) matches tagged Valid .v) begin 
            $display("The StreamID is ", fshow(v));
            sid = getStreamID(tpl_1(new_config).Valid);
        end else begin 
            $display("Error at configure of RCU.");
            $finish(-1);
        end 
        $display("SID for this one: ", sid);

        Maybe#(ReconfigurableComputeUnitState) c_to_store = tagged Invalid;
        for (Int#(32) i = 0; i < 4; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        return c_to_store;
    endmethod
endmodule 

module mkReconfigurableComputeUnitTest (Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) interconnect <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) into_preempt <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) from_preempt <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) preemptrequest <- replicateM(mkFIFOF());
    Vector#(NUM_PORTS, FIFOF#(StreamID))     streamid       <- replicateM(mkFIFOF());

    function create_input_adapter(Integer i);
        return mkInputAdapter(
            interconnect[i], 
            preemptrequest[i], 
            from_preempt[i], 
            into_preempt[i], 
            streamid[i],
            fromInteger(i), 
            "adapter");
    endfunction 

    let inputs <- genWithM(create_input_adapter);
    function GetS#(ChannelMessage) toGetS(InputAdapter_IFC x) = x.getS;

    let inputs_in = map(toGetS, inputs);
    let outputs <- replicateM(mkFIFO());

    function to_put(x) = toPut(x);
    
    let output_ports = map(to_put, outputs);

    ReconfigurableComputeUnit_IFC compute_unit <- mkReconfigurableComputeUnit(
        inputs_in, 
        output_ports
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
                        id: GlobalPortID{sid: 0, pid:0}
                    });
                    interconnect[1].enq(ChannelMessage{
                        body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
                        id: GlobalPortID{sid: 0, pid:1}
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