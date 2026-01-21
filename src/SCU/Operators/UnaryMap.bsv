
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import FIFO::*;
import Configs::*;
import StmtFSM::*;
import FShow::*;
import CommitIfc::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_UNARYMAP
    `define DEBUG_UNARYMAP_DISPLAY(args) $display args
`else
    `define DEBUG_UNARYMAP_DISPLAY(args) if (False) $display args
`endif

interface UnaryMap_IFC;
    interface RecvCommit#(ChannelMessage) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

module mkUnaryMap#(
    // ALU Interface
    function Tile compute_unary(Tile x, Opcode opc),
    Bit#(4) stage_position
    ) (UnaryMap_IFC);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    
    PulseWire dequeued <- mkPulseWire;
    Wire#(Bool) activityWire <- mkDWire(False);

    Wire#(ChannelMessage) input_message <- mkWire;
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (!reconfiguring &&& configured == CONFIGURED); 
        if (input_message.body matches tagged Tag_Inner .inner_tuple) begin
            let {inner_data, st, inner_count, end_token} = inner_tuple;
            if (inner_data matches tagged Tag_Tile .in_tile) begin
                let out = compute_unary(in_tile, opc);
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile out, st, inner_count + 1, end_token),
                    id: input_message.id
                };
            end
        end
    endrule

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_UnaryMap .x) begin 
            opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_UnaryMap UnaryMapState {};
        end
        return state;
    endmethod
    
    method Action set_state(ReconfigurableComputeUnitState state);
        reconfiguring.send();
        // UnaryMap currently has no internal state to restore
        if (state matches tagged Tag_UnaryMap .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // UnaryMap has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method Bool active();
        return activityWire;
    endmethod

    interface RecvCommit recv;
        method Action datain(ChannelMessage msg);
            input_message <= msg;
        endmethod
        method Bool accept();
            return dequeued;
        endmethod
    endinterface
    
    interface SendCommit send;
        method Action ack();
            activityWire <= True;
            dequeued.send();
        endmethod
        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod
    endinterface
endmodule

// Simple compute_unary function for testing
function Tile test_compute_unary(Tile x, Opcode opc);
    case (opc) matches
        NEGATE_BF16: return negate_tile(x);
        ID: return x;
        default: return x;
    endcase
endfunction

module mkUnaryMapSmokeTest (Empty);
    let u <- mkUnaryMap(test_compute_unary, 0);
endmodule

module mkUnaryMapTest (Empty); 
    let u <- mkUnaryMap(test_compute_unary, 0);

    // Create a test tile with value 1.0 in all positions
    function Tile create_test_tile(Scalar val);
        return scalar_to_tile(val);
    endfunction

    let test_tile_1 = create_test_tile(1);
    let test_tile_2 = create_test_tile(2);

    let dummy_message = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
    };

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Maybe#(ReconfigurableComputeUnitConfig) initial_config = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
        input_idx: 0,
        output_idx: 0,
        opc: ID
    };

    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= u.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        u.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (u.recv.accept());
        input_message <= tagged Invalid;
    endrule

    mkAutoFSM(
        seq 
            action 
                input_message <= tagged Valid dummy_message;
            endaction  
            noAction;
            noAction;
            action 
                if (isValid(output_message)) begin
                    `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output message is Valid, even though unit is not configured"));
                    $fatal(-1);
                end
            endaction 
            action 
                let x <- u.set_new_config(initial_config);
                `DEBUG_UNARYMAP_DISPLAY(("Configured UnaryMap with ID opcode"));
            endaction
            action 
                // Set state to enable the unit (even if x is Invalid, we need to set configured to True)
                u.set_state(tagged Tag_UnaryMap UnaryMapState {});
            endaction 
            action 
                let x = u.send.dataout();
                `DEBUG_UNARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // With ID opcode, output should equal input
                        if (tile != test_tile_1) begin
                            `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output tile does not match input tile for ID opcode"));
                            $fatal(-1);
                        end
                    end
                    if (inner_count != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Inner count is not 1, got %0d", inner_count));
                        $fatal(-1);
                    end
                    if (st != 0) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Stop token is not 0, got %0d", st));
                        $fatal(-1);
                    end
                end
                u.send.ack();
            endaction 
            action 
                let cmsg_negate = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_2, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_negate;
            endaction 
            action 
                let x = u.send.dataout();
                `DEBUG_UNARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // With ID opcode, output should still equal input (not negated)
                        if (tile != test_tile_2) begin
                            `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output tile does not match input tile for ID opcode"));
                            $fatal(-1);
                        end
                    end
                    if (inner_count != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Inner count is not 1, got %0d", inner_count));
                        $fatal(-1);
                    end
                    if (st != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Stop token is not 1, got %0d", st));
                        $fatal(-1);
                    end
                end
                u.send.ack();
            endaction
            action 
                // Reconfigure with NEGATE_BF16 opcode
                Maybe#(ReconfigurableComputeUnitConfig) negate_config = tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
                    opc: NEGATE_BF16,
                    input_idx: 0,
                    output_idx: 0
                };
                let x <- u.set_new_config(negate_config);
                `DEBUG_UNARYMAP_DISPLAY(("Reconfigured UnaryMap with NEGATE_BF16 opcode"));
            endaction
            action 
                // Restore state if we had one, otherwise create new state
                // Note: set_new_config returns Invalid on first config, Valid on subsequent configs
                u.set_state(tagged Tag_UnaryMap UnaryMapState {});
            endaction
            action 
                let cmsg_negate_test = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile test_tile_1, 2, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message <= tagged Valid cmsg_negate_test;
            endaction 
            action 
                let x = u.send.dataout();
                `DEBUG_UNARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (x.Valid.body matches tagged Tag_Inner .inner_tuple) begin
                    let {inner_data, st, inner_count, end_token} = inner_tuple;
                    if (inner_data matches tagged Tag_Tile .tile) begin
                        // With NEGATE_BF16 opcode, output should be negated
                        let expected = negate_tile(test_tile_1);
                        if (tile != expected) begin
                            `DEBUG_UNARYMAP_DISPLAY(("ERROR: Output tile is not negated correctly"));
                            $fatal(-1);
                        end
                    end
                    if (inner_count != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Inner count is not 1, got %0d", inner_count));
                        $fatal(-1);
                    end
                    if (st != 2) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: Stop token is not 2, got %0d", st));
                        $fatal(-1);
                    end
                    if (end_token != 1) begin
                        `DEBUG_UNARYMAP_DISPLAY(("ERROR: End token is not 1, got %0d", end_token));
                        $fatal(-1);
                    end
                end
                u.send.ack();
            endaction 
            action 
                if (isValid(input_message)) begin
                    `DEBUG_UNARYMAP_DISPLAY(("ERROR: Input message is Valid, but it should be invalidated"));
                    $fatal(-1);
                end
            endaction 
            action 
                `DEBUG_UNARYMAP_DISPLAY(("SUCCESS: UnaryMap unit passed all tests"));
            endaction 
        endseq 
    );
endmodule
