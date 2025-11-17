import Types::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import FIFO::*;
import FIFOF::*;
import PreemptionTable::*;
import StmtFSM::*;
import ReconfigurationFIFO::*;
import ConfigReg::*;
import Configs::*;
import SpecialFIFOs::*;


typedef 4 ACCUM_NUM_INPUTS;
typedef 4 ACCUM_NUM_OUTPUTS; 
typedef 4 UNARYMAP_NUM_INPUTS;
typedef 4 UNARYMAP_NUM_OUTPUTS;
typedef 4 BINARYMAP_NUM_INPUTS;
typedef 4 BINARYMAP_NUM_OUTPUTS;
typedef 4 ACCUM_BIG_TILE_NUM_INPUTS;
typedef 4 ACCUM_BIG_TILE_NUM_OUTPUTS;

typedef enum {
    Accum_Selected,
    UnaryMap_Selected,
    BinaryMap_Selected,
    AccumBigTile_Selected,
    None_Selected
} SelectedCU deriving (Bits, Eq, FShow);

interface ALU;
    method Tile compute_unary(Tile x, Opcode opc);
    method Tile compute_binary(Tile x, Tile y, Opcode opc);
endinterface

(* synthesize *)
module mkALU(ALU);
    method Tile compute_unary(Tile x, Opcode opc);
        return x;
    endmethod

    method Tile compute_binary(Tile x, Tile y, Opcode opc);
        return x;
    endmethod
endmodule 

interface Accum_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkAccum#(
    // Interface to ALU
    function Tile compute_binary(Tile x, Tile y, Opcode opc),

    // General IO
    Vector#(ACCUM_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos,  
    Vector#(ACCUM_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedCU) selected_cu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (Accum_IFC);

    PulseWire reconfiguring <- mkPulseWire;

    Reg#(StopToken) rank <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    let allocated = selected_cu == Accum_Selected;
    
    Reg#(Maybe#(Tile)) acc <- mkReg(tagged Invalid);
    
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(Bool) input_used <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule run_accum if (allocated && !reconfiguring);
        // Only operate on our selected input port
        if (input_fifos[input_idx].notEmpty &&& output_fifos[output_idx].notFull
            &&& input_fifos[input_idx].first.body matches tagged Tag_Inner .inner_tuple
            &&& isValid(my_id)
            &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin

            // If accumulator is invalid, start new accumulation
            if (acc matches tagged Invalid) begin
                let in_tile = tpl_1(inner_tuple).Tag_Tile;
                acc <= tagged Valid in_tile;
                compute_output <= tagged Invalid;
            end 
            // If accumulator is valid, perform reduction and decide if output
            else if (acc matches tagged Valid .cur_acc) begin
                let in_tile = tpl_1(inner_tuple).Tag_Tile;
                let new_acc = compute_binary(cur_acc, in_tile, opc);
                // If the stage counter >= rank, produce output and clear accumulator
                if (tpl_2(inner_tuple) >= rank) begin
                    let out_rank = tpl_2(inner_tuple) - rank;
                    compute_output <= tagged Valid ChannelMessage {
                        body: tagged Tag_Inner tuple3(tagged Tag_Tile new_acc, out_rank, tpl_3(inner_tuple) + 1),
                        id: input_fifos[input_idx].first.id
                    };
                    acc <= tagged Invalid;
                end else begin
                    acc <= tagged Valid new_acc;
                    compute_output <= tagged Invalid;
                end
            end
            input_used <= True; // mark input for dequeue in passthrough
            activityWire <= True;
        end 
        // Also, if we get an EndToken, forward as output and clear accumulator
        else if (input_fifos[input_idx].notEmpty 
                &&& input_fifos[input_idx].first.body matches tagged Tag_EndToken
                &&& isValid(my_id)) begin
            compute_output <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_fifos[input_idx].first.id
            };
            acc <= tagged Invalid;
            input_used <= True;
            activityWire <= True;
        end
    endrule 

    rule passthrough if (!reconfiguring && allocated); 
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            let pred_a = truncate(i) == output_idx &&& isValid(compute_output) &&& output_fifos[i].notFull;
            let pred_b = truncate(i) == input_idx &&& input_used &&& input_fifos[i].notEmpty;
            if (pred_a || pred_b) begin 
                if (pred_a) begin 
                    output_fifos[i].enq(compute_output.Valid);
                end
                if (pred_b) begin 
                    input_fifos[i].deq;
                end
            end else if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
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
            // you probably want to set the activitywire even when passing through
        end 
    endrule
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_Accum .x) begin 
            rank <= x.rank; input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc;
        end 
        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_Accum AccumulateState { acc: acc };
        end
        return state;
    endmethod 

    method Action set_state(ReconfigurableComputeUnitState state);
        if (state matches tagged Tag_Accum .s) begin 
            acc <= s.acc;
        end 
    endmethod

    method Action set_default_config();
        acc <= tagged Invalid;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

interface UnaryMap_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkUnaryMap#(
    // ALU Interface
    function Tile compute_unary(Tile x, Opcode opc),
    // General IO
    Vector#(UNARYMAP_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(UNARYMAP_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedCU) selected_cu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (UnaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_cu == UnaryMap_Selected;
    Reg#(UInt#(TLog#(NUM_PORTS))) input_idx <- mkReg(0);
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);
    Wire#(Bool) input_used <- mkDWire(False);

    rule compute if (allocated && !reconfiguring); 
        if (input_fifos[input_idx].notEmpty 
        &&& output_fifos[output_idx].notFull
        &&& input_fifos[input_idx].first.body matches tagged Tag_Inner .inner_tuple
        &&& isValid(my_id)
        &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
            compute_output <= tagged Valid ChannelMessage {
                body: tagged Tag_Inner tuple3(tagged Tag_Tile compute_unary(tpl_1(inner_tuple).Tag_Tile, opc), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1),
                id: input_fifos[input_idx].first.id
            };
            input_used <= True;
            activityWire <= True;
        end 
    endrule 

    rule passthrough if (!reconfiguring && allocated); 
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin 
            let pred_a = truncate(i) == output_idx &&& isValid(compute_output) &&& output_fifos[i].notFull;
            let pred_b = truncate(i) == input_idx &&& input_used &&& input_fifos[i].notEmpty;
            if (pred_a || pred_b) begin 
                if (pred_a) begin 
                    output_fifos[i].enq(compute_output.Valid);
                end
                if (pred_b) begin 
                    input_fifos[i].deq;
                end
            end else if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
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
            // you probably want to set the activitywire even when passing through
        end 
    endrule

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc;
        end
        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_UnaryMap UnaryMapState {};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableComputeUnitState state);
        // UnaryMap currently has no internal state to restore
        noAction;
    endmethod

    method Action set_default_config();
        // UnaryMap has no internal state to reset
        noAction;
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

    Reg#(SelectedCU) selected_cu <- mkReg(UnaryMap_Selected);
    Reg#(Maybe#(GlobalPortID)) dummy_id <- mkReg(tagged Invalid);
    let bypass <- mkUnaryMap(
        cu.compute_unary,
        map(tofifof, input_fifos),
        map(tofifof, output_fifos),
        selected_cu,
        dummy_id,
        0
    );
    let bypass2 <- mkBinaryMap(
        cu.compute_binary,
        map(tofifof, input_fifos),
        map(tofifof, output_fifos),
        selected_cu,
        dummy_id,
        0
    );

    ReconfigurableComputeUnitConfig cfg = tagged Tag_UnaryMap 
        UnaryMapConfig {
            opc: NEGATE_BF16, 
            input_idx: 0,
            output_idx: 0
        };

    mkAutoFSM (
        par 
        seq 
            action let x <- bypass.set_new_config(tagged Valid cfg); endaction 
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
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method ActionValue#(Maybe#(BinaryMapState)) set_new_config_raw(Maybe#(BinaryMapConfig) new_config);
    method Action set_state_raw(Maybe#(BinaryMapState) state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkBinaryMap#(
    // Interface to ALU
    function Tile compute_binary(Tile x, Tile y, Opcode opc),
    // General IO
    Vector#(BINARYMAP_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(BINARYMAP_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedCU) selected_cu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (BinaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    let allocated = selected_cu == BinaryMap_Selected;
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) input_idx <- mkReg(replicate(0));
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Vector#(2, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Maybe#(ChannelMessage)) compute_output <- mkDWire(tagged Invalid);

    rule compute if (allocated && input_idx[0] != input_idx[1] && !reconfiguring); 
        if (input_fifos[input_idx[0]].notEmpty 
        &&& input_fifos[input_idx[1]].notEmpty
        &&& output_fifos[output_idx].notFull
        &&& input_fifos[input_idx[0]].first.body matches tagged Tag_Inner .inner_tuple1
        &&& input_fifos[input_idx[1]].first.body matches tagged Tag_Inner .inner_tuple2
        &&& isValid(my_id)
        &&& input_fifos[input_idx[0]].first.id.sid == my_id.Valid.sid
        &&& input_fifos[input_idx[1]].first.id.sid == my_id.Valid.sid
        &&& tpl_3(inner_tuple1) == unpack(zeroExtend(stage_position))
        &&& tpl_3(inner_tuple2) == unpack(zeroExtend(stage_position))) begin
            let {inner_data1, st1, inner_count1} = inner_tuple1;
            let {inner_data2, st2, inner_count2} = inner_tuple2;
            if (inner_data1 matches tagged Tag_Tile .tile1 &&& inner_data2 matches tagged Tag_Tile .tile2) begin
                let out = compute_binary(tile1, tile2, opc);
                compute_output <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple3(tagged Tag_Tile out, st1, inner_count1 + 1),
                    id: input_fifos[input_idx[0]].first.id
                };
                $display("Running compute case 1. Input a: ", fshow(input_fifos[input_idx[0]].first));
                $display("Running compute case 1. Input b: ", fshow(input_fifos[input_idx[1]].first));
                input_used <= cons(True, cons(True, nil));
                activityWire <= True;
            end
        end else if (input_fifos[input_idx[0]].notEmpty 
        &&& input_fifos[input_idx[1]].notEmpty
        &&& output_fifos[output_idx].notFull
        &&& input_fifos[input_idx[0]].first.body matches tagged Tag_EndToken
        &&& input_fifos[input_idx[1]].first.body matches tagged Tag_EndToken) begin
            compute_output <= tagged Valid ChannelMessage {
                body: tagged Tag_EndToken,
                id: input_fifos[input_idx[0]].first.id
            };
            $display("Running compute case 2");
            input_used <= cons(True, cons(True, nil));
            activityWire <= True;
        end
    endrule 

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            Bool cond3_val = False;
            if (truncate(i) == output_idx &&& isValid(compute_output)) cond1_val = True;
            if (truncate(i) == input_idx[0] &&& input_used[0]) cond2_val = True;
            if (truncate(i) == input_idx[1] &&& input_used[1]) cond3_val = True;
            let combined_cond = cond1_val || cond2_val || cond3_val;
            // $display("Loop i=", i, ": cond1=", fshow(cond1_val), " cond2=", fshow(cond2_val), " cond3=", fshow(cond3_val), " combined=", fshow(combined_cond));
            if (combined_cond) begin 
                // $display("Hit inner case for i: ", i);
                if (truncate(i) == output_idx &&& compute_output matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    // $display("There is a compute output here");
                    output_fifos[i].enq(outmsg);
                end
                if ((cond2_val || cond3_val) &&& input_fifos[i].notEmpty) begin
                    // $display("Dequeueing a compute input here (input_idx[%d])", i);
                    input_fifos[i].deq;
                end 
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (truncate(i) != input_idx[0] &&& truncate(i) != input_idx[1] &&& truncate(i) != output_idx) begin 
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

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_BinaryMap .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc;
        end

        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (allocated) begin 
            state = tagged Valid tagged Tag_BinaryMap BinaryMapState {};
        end
        return state;
    endmethod 
    
    method Action set_state(ReconfigurableComputeUnitState state);
        // BinaryMap currently has no internal state to restore
        noAction;
    endmethod
    
    method ActionValue#(Maybe#(BinaryMapState)) set_new_config_raw(Maybe#(BinaryMapConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc;
        end
        return tagged Invalid;
    endmethod 
    
    method Action set_state_raw(Maybe#(BinaryMapState) state);
        // No state to restore for BinaryMap
    endmethod

    method Action set_default_config();
        // BinaryMap has no internal state to reset
        noAction;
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
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkAccumBigTile#(
    // Interface to ALU
    function Tile compute_binary(Tile x, Tile y, Opcode opc),

    // General IO
    Vector#(ACCUM_BIG_TILE_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos, 
    Vector#(ACCUM_BIG_TILE_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos,
    Reg#(SelectedCU) selected_cu,
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) stage_position
    ) (AccumBigTile_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(StopToken) rank <- mkReg(0);
    let allocated = selected_cu == AccumBigTile_Selected;
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) input_idx <- mkReg(replicate(0));
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) output_idx <- mkReg(replicate(0));
    Reg#(Opcode) opc <- mkReg(ADD_BF16);

    Reg#(AccumBigTileState) state <- mkReg(AccumBigTile_Fill);
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Vector#(2, Bool)) input_used <- mkDWire(replicate(False));
    Wire#(Vector#(2, Maybe#(ChannelMessage))) compute_outputs <- mkDWire(replicate(tagged Invalid));

    rule compute if (allocated &&& input_idx[0] != input_idx[1] &&& output_idx[0] != output_idx[1] && !reconfiguring);
        // Forward end
        if (input_fifos[input_idx[0]].notEmpty &&& output_fifos[output_idx[0]].notFull &&& input_fifos[input_idx[0]].first.body matches tagged Tag_EndToken) begin 
            compute_outputs[0] <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: input_fifos[input_idx[0]].first.id};
            input_used[0] <= True;
            activityWire <= True;
        end // Forward end (2)
        else if (input_fifos[input_idx[1]].notEmpty &&& output_fifos[output_idx[1]].notFull &&& input_fifos[input_idx[1]].first.body matches tagged Tag_EndToken) begin 
            compute_outputs[1] <= tagged Valid ChannelMessage {body: tagged Tag_EndToken, id: input_fifos[input_idx[1]].first.id};
            input_used[1] <= True;
            activityWire <= True;
        end // fill
        else if (input_fifos[input_idx[0]].notEmpty &&& output_fifos[output_idx[0]].notFull &&& state == AccumBigTile_Fill) begin 
            let cur = input_fifos[input_idx[0]].first;
            let st = tpl_2(cur.body.Tag_Data);
            compute_outputs[0] <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile tpl_1(cur.body.Tag_Data).Tag_Tile, st), id: cur.id};
            input_used[0] <= True;
            if (st >= rank) begin
                state <= AccumBigTile_Drain;
            end else if (st == 2) begin 
                state <= AccumBigTile_Accum;
            end
            activityWire <= True;
        end // accumulate 
        else if (input_fifos[input_idx[0]].notEmpty &&& input_fifos[input_idx[1]].notEmpty &&& output_fifos[output_idx[0]].notFull &&& state == AccumBigTile_Accum) begin 
            let cur = input_fifos[input_idx[0]].first;
            let acc = input_fifos[input_idx[1]].first;
            let out = compute_binary(tpl_1(cur.body.Tag_Data).Tag_Tile, tpl_1(acc.body.Tag_Data).Tag_Tile, opc);

            let st = tpl_2(cur.body.Tag_Data);
            if (st >= rank) begin
                state <= AccumBigTile_Drain;
            end

            compute_outputs[0] <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile out, st), id: cur.id};
            input_used[0] <= True;
            input_used[1] <= True;
            activityWire <= True;
        end // drain
        else if (input_fifos[input_idx[1]].notEmpty &&& output_fifos[output_idx[1]].notFull &&& state == AccumBigTile_Drain) begin 
            let cur_in = input_fifos[input_idx[1]].first.body;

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

            compute_outputs[1] <= tagged Valid ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile tpl_1(data).Tag_Tile, out_st), id: input_fifos[input_idx[1]].first.id};
            input_used[1] <= True;
            activityWire <= True;
        end
    endrule

    rule passthrough if (allocated && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            Bool cond1_val = False;
            Bool cond2_val = False;
            Bool cond3_val = False;
            Bool cond4_val = False;
            if (truncate(i) == output_idx[0] &&& isValid(compute_outputs[0])) cond1_val = True;
            if (truncate(i) == output_idx[1] &&& isValid(compute_outputs[1])) cond2_val = True;
            if (truncate(i) == input_idx[0] &&& input_used[0]) cond3_val = True;
            if (truncate(i) == input_idx[1] &&& input_used[1]) cond4_val = True;
            let combined_cond = cond1_val || cond2_val || cond3_val || cond4_val;
            if (combined_cond) begin 
                if (truncate(i) == output_idx[0] &&& compute_outputs[0] matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (truncate(i) == output_idx[1] &&& compute_outputs[1] matches tagged Valid .outmsg &&& output_fifos[i].notFull) begin
                    output_fifos[i].enq(outmsg);
                end
                if (cond3_val || cond4_val) begin
                    input_fifos[i].deq;
                end
            end else 
            if (input_fifos[i].notEmpty &&& output_fifos[i].notFull) begin 
                if (input_fifos[i].first.body matches tagged Tag_Inner .inner_tuple &&& input_fifos[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(stage_position))) begin
                    if (i != extend(output_idx[0]) &&& i != extend(output_idx[1]) &&& i != extend(input_idx[0]) &&& i != extend(input_idx[1])) begin 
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
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_AccumBigTile .x) begin 
            rank <= x.rank; input_idx <= cons(x.input_idx, cons(x.partial_input_idx, nil)); output_idx <= cons(x.partial_output_idx, cons(x.output_idx, nil)); opc <= x.opc;
        end

        Maybe#(ReconfigurableComputeUnitState) st = tagged Invalid;
        if (allocated) begin 
            st = tagged Valid tagged Tag_AccumBigTile state;
        end
        return st;
    endmethod
    
    method Action set_state(ReconfigurableComputeUnitState st);
        if (st matches tagged Tag_AccumBigTile .s) begin 
            state <= s;
        end 
    endmethod

    method Action set_default_config();
        state <= AccumBigTile_Fill;
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod
endmodule

// Definition of encompassing unit 
interface ReconfigurableComputeUnit_IFC;
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(Maybe#(ReconfigurableComputeUnitState) state);
    method Action set_default_config();
    method Bool active();
endinterface 

function SelectedCU get_selected_cu(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    if (new_config matches tagged Valid .v) begin 
        case (v) matches
            tagged Tag_Accum .x: return Accum_Selected;
            tagged Tag_UnaryMap .x: return UnaryMap_Selected;
            tagged Tag_BinaryMap .x: return BinaryMap_Selected;
            tagged Tag_AccumBigTile .x: return AccumBigTile_Selected;
        endcase
    end else begin 
        return None_Selected;
    end
endfunction 

module mkReconfigurableComputeUnit#(
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) inputs,
    Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) outputs, 
    Reg#(Maybe#(GlobalPortID)) my_id,
    Bit#(4) id
) (ReconfigurableComputeUnit_IFC);

    ALU alu <- mkALU();
    PulseWire reconfiguring <- mkPulseWire;
    Reg#(SelectedCU) selected_cu <- mkReg(None_Selected);
    Reg#(SelectedCU) allocated_cu <- mkReg(None_Selected);

    // TODO: Actually insert ALU logic

    // Internal core IO, adapted from external IO
    let accum <- mkAccum(alu.compute_binary, inputs, outputs, allocated_cu, my_id, id);
    let unarymap <- mkUnaryMap(alu.compute_unary, inputs, outputs, allocated_cu, my_id, id);
    let binarymap <- mkBinaryMap(alu.compute_binary, inputs, outputs, allocated_cu, my_id, id);
    // let accumbigtile <- mkAccumBigTile(alu.compute_binary, inputs, outputs, allocated_cu, my_id, id);

    rule pass_none if (selected_cu == None_Selected && !reconfiguring);
        for (UInt#(32) i = 0; i < fromInteger(valueOf(NUM_PORTS)); i = i + 1) begin
            if (inputs[i].notEmpty &&& outputs[i].notFull) begin 
                if (inputs[i].first.body matches tagged Tag_Inner .inner_tuple &&& isValid(my_id) &&& inputs[i].first.id.sid == my_id.Valid.sid &&& tpl_3(inner_tuple) == unpack(zeroExtend(id))) begin
                    let next_tuple = tuple3(tpl_1(inner_tuple), tpl_2(inner_tuple), tpl_3(inner_tuple) + 1);
                    let outmsg = ChannelMessage {
                        body: tagged Tag_Inner next_tuple,
                        id: inputs[i].first.id
                    };
                    outputs[i].enq(outmsg);
                    inputs[i].deq;
                end else begin 
                    outputs[i].enq(inputs[i].first);
                    inputs[i].deq;
                end
            end 
        end     
    endrule 
    
    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();  // Prevent pass_none and other rules from firing
        Vector#(3, Maybe#(ReconfigurableComputeUnitState)) c_old; // todo: change back to 4
        c_old[0] <- accum.set_new_config(new_config);
        c_old[1] <- unarymap.set_new_config(new_config);
        c_old[2] <- binarymap.set_new_config(new_config);
        // c_old[3] <- accumbigtile.set_new_config(new_config);

        selected_cu <= get_selected_cu(new_config);

        Maybe#(ReconfigurableComputeUnitState) c_to_store = tagged Invalid;
        for (UInt#(32) i = 0; i < 3; i = i + 1) begin 
            if (c_old[i] matches tagged Valid .c) begin 
                c_to_store = c_old[i];
            end 
        end

        allocated_cu <= None_Selected;

        return c_to_store;
    endmethod 
    
    method Action set_state(Maybe#(ReconfigurableComputeUnitState) state);
        if (state matches tagged Valid .v) begin
            accum.set_state(v);
            unarymap.set_state(v);
            binarymap.set_state(v);
            // accumbigtile.set_state(v);

            allocated_cu <= selected_cu;
        end
    endmethod 

    method Action set_default_config();
        accum.set_default_config();
        unarymap.set_default_config();
        binarymap.set_default_config();
        // accumbigtile.set_default_config();

        allocated_cu <= selected_cu;
    endmethod
    
    method Bool active();
        return accum.active() || unarymap.active() || binarymap.active() ; //|| accumbigtile.active();
    endmethod
endmodule 
// 
// module mkReconfigurableComputeUnitTest (Empty);
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) interconnect <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) into_preempt <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(ChannelMessage)) from_preempt <- replicateM(mkFIFOF());
//     Vector#(NUM_PORTS, FIFOF#(GlobalPortID)) preemptrequest <- replicateM(mkFIFOF());
//     FIFOF#(StreamID) unblock_token <- mkFIFOF();
// 
//     function create_input_adapter(i);
//         return mkInputAdapter(
//             interconnect[i], 
//             preemptrequest[i], 
//             from_preempt[i], 
//             into_preempt[i], 
//             unblock_token,
//             fromInteger(i), 
//             "adapter");
//     endfunction 
// 
//     let inputs <- genWithM(create_input_adapter);
//     function FIFOF#(ChannelMessage) toFIFOF(InputAdapter_IFC x) = x.fifof;
// 
//     let outputs <- replicateM(mkFIFOF());
// 
//     ReconfigurableComputeUnit_IFC compute_unit <- mkReconfigurableComputeUnit(
//         map(toFIFOF, inputs), 
//         outputs, 
//         0
//     );
// 
//     function UInt#(3) idToStorageLocation(GlobalPortID x);
//         return truncate(x.sid.id * fromInteger(valueOf(NUM_PORTS)) + extend(x.pid));
//     endfunction
// 
//     PreemptionTable_IFC#(8, 5, NUM_PORTS) preemption_table <- mkPreemptionTable(
//         into_preempt,
//         map(fifofToFifo, from_preempt),
//         preemptrequest,
//         idToStorageLocation
//     );
// 
//     ReconfigurableComputeUnitSnapshot cfg_a = tuple2(
//         tagged Valid tagged Tag_BinaryMap 
//                 BinaryMapConfig {
//                     opc: ADD_BF16,
//                     input_idx: cons(0, cons(1, nil)),
//                     output_idx: 0
//                 }
//             
//         , tagged Invalid 
//     );
//     ReconfigurableComputeUnitSnapshot cfg_b = tuple2(
//         tagged Valid tagged Tag_UnaryMap 
//             UnaryMapConfig {
//                 opc: NEGATE_BF16, 
//                 input_idx: 0,
//                 output_idx: 0
//             }
//         
//         , tagged Invalid
//     );
// 
//     let fsm <- mkAutoFSM (
//         par 
//             seq 
//                 action 
//                     let x <- compute_unit.configure(
//                         cfg_a
//                     );
//                     $display("Configured (x)");
//                 endaction 
// // 
//                 repeat (2)
//                 action 
//                     interconnect[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 0),
//                         id: GlobalPortID{sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid:0}
//                     });
//                     interconnect[1].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0),
//                         id: GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid:1}
//                     });
//                     $display("Sent input ");
//                 endaction 
// // 
//                 action 
//                     let x <- compute_unit.configure(
//                         cfg_b
//                     );
//                     $display("Configured (y)");
//                 endaction 
//                 
//                 action 
//                     interconnect[0].enq(ChannelMessage{
//                         body: tagged Tag_Data tuple2(tagged Tag_Tile 2, 0),
//                         id: GlobalPortID{sid: StreamID { id: 1, compute_type: ComputeType_CU }, pid:0}
//                     });
//                     $display("Sent input (2)");
//                 endaction
//             endseq 
// 
//             seq 
//                 while (True) seq 
//                     $display("Output: ", fshow(outputs[0].first));
//                     outputs[0].deq;
//                 endseq
//             endseq 
//         endpar 
//     );
// 
// endmodule
// 
// module mkAccumTest (Empty);
//     ALU alu <- mkALU;
//     Vector#(ACCUM_NUM_INPUTS, FIFOF#(ChannelMessage)) input_fifos <- replicateM(mkFIFOF);
//     Vector#(ACCUM_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkFIFOF);
// 
//     Reg#(SelectedCU) accum_selected <- mkReg(Accum_Selected);
// 
//     Accum_IFC accum <- mkAccum(alu.compute_binary, input_fifos, output_fifos, accum_selected);
// 
//     mkAutoFSM(
//         par 
//         seq 
//             action 
//             let state <- accum.allocate(tuple2(
//                 tagged Valid tagged Tag_Accum AccumulateConfig {
//                     opc: ADD_BF16,
//                     rank: 0,
//                     input_idx: 0,
//                     output_idx: 0
//                 },
//                 tagged Invalid
//             ));
//             endaction 
//             action 
//                 input_fifos[0].enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 0, 10), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0}});
//                 input_fifos[1].enq(ChannelMessage {body: tagged Tag_Data tuple2(tagged Tag_Tile 1, 0), id: GlobalPortID {sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 1}});
//             endaction
//             endseq 
//             action 
//                 $display("Output: %s", fshow(output_fifos[1].first));
//                 output_fifos[1].deq;
//             endaction 
//             action 
//                 $display("Output: %s", fshow(output_fifos[0].first));
//                 output_fifos[0].deq;
//             endaction 
//         endpar 
//     );
// endmodule 