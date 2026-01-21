
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_BINARYMAP
`define DEBUG_BINARYMAP_DISPLAY(args) $display args
`else
`define DEBUG_BINARYMAP_DISPLAY(args) if (False) $display args
`endif

interface BinaryMap_IFC;
    interface Vector#(2, RecvCommit#(ChannelMessage)) recv;
    interface SendCommit#(Maybe#(ChannelMessage)) send;
    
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
    Bit#(4) stage_position
    ) (BinaryMap_IFC);

    Vector#(2, Wire#(ChannelMessage)) input_messages <- replicateM(mkWire);

    PulseWire reconfiguring <- mkPulseWire;
    Reg#(ConfiguredState) configured <- mkReg(NOT_SELECTED);
    Reg#(Opcode) opc <- mkReg(ADD_BF16);
    Reg#(Vector#(2, UInt#(TLog#(NUM_PORTS)))) input_idx <- mkReg(replicate(0));
    Reg#(UInt#(TLog#(NUM_PORTS))) output_idx <- mkReg(0);
    PulseWire output_enqueued <- mkPulseWire;
    
    Wire#(Bool) activityWire <- mkDWire(False);
    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    rule compute if (!reconfiguring &&& configured == CONFIGURED); 
        if (input_messages[0].body matches tagged Tag_Inner .inner_tuple1 &&& input_messages[1].body matches tagged Tag_Inner .inner_tuple2) begin
            let {inner_data1, st1, inner_count1, end_token1} = inner_tuple1;
            let {inner_data2, st2, inner_count2, end_token2} = inner_tuple2;

            if (st1 != st2) begin
                `DEBUG_BINARYMAP_DISPLAY(("ERROR: BinaryMap received inputs with different stop tokens"));
                `DEBUG_BINARYMAP_DISPLAY(("Input 1: ", fshow(input_messages[0])));
                `DEBUG_BINARYMAP_DISPLAY(("Input 2: ", fshow(input_messages[1])));
                $fatal(-1);
            end

            if (end_token1 != 0 || end_token2 != 0) begin
                `DEBUG_BINARYMAP_DISPLAY(("ERROR: BinaryMap received inputs with end tokens"));
                `DEBUG_BINARYMAP_DISPLAY(("Input 1: ", fshow(input_messages[0])));
                `DEBUG_BINARYMAP_DISPLAY(("Input 2: ", fshow(input_messages[1])));
                $fatal(-1);
            end

            if (inner_data1 matches tagged Tag_Tile .tile1 &&& inner_data2 matches tagged Tag_Tile .tile2) begin
                let out = compute_binary(tile1, tile2, opc);
                output_message <= tagged Valid ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile out, st1, inner_count1 + 1, end_token1),
                    id: input_messages[0].id
                };
            end
        end 
    endrule 

    function generate_recv_commit(chan_idx);
        return (interface RecvCommit#(ChannelMessage)
            method Action datain(ChannelMessage msg);
                input_messages[chan_idx] <= msg;
            endmethod
            method Bool accept();
                return output_enqueued;
            endmethod
        endinterface);
    endfunction

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
        reconfiguring.send();
        let prev_configured = configured;
        
        if (new_config matches tagged Valid .v &&& v matches tagged Tag_BinaryMap .x) begin 
            input_idx <= x.input_idx; output_idx <= x.output_idx; opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 

        Maybe#(ReconfigurableComputeUnitState) state = tagged Invalid;
        if (prev_configured == CONFIGURED) begin 
            state = tagged Valid tagged Tag_BinaryMap BinaryMapState {};
        end
        return state;
    endmethod 
    
    method Action set_state(ReconfigurableComputeUnitState state);
        // BinaryMap currently has no internal state to restore
        reconfiguring.send();
        if (state matches tagged Tag_BinaryMap .* &&& configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod
    
    method ActionValue#(Maybe#(BinaryMapState)) set_new_config_raw(Maybe#(BinaryMapConfig) new_config);
        reconfiguring.send();
        
        if (new_config matches tagged Valid .x) begin 
            opc <= x.opc;
            configured <= SELECTED_BUT_NOT_CONFIGURED;
        end else begin 
            configured <= NOT_SELECTED;
        end 
        return tagged Invalid;
    endmethod 
    
    method Action set_state_raw(Maybe#(BinaryMapState) state);
        reconfiguring.send();
        // No state to restore for BinaryMap
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Action set_default_config();
        reconfiguring.send();
        // BinaryMap has no internal state to reset
        if (configured == SELECTED_BUT_NOT_CONFIGURED) begin
            configured <= CONFIGURED;
        end
    endmethod

    method Bool active();
        return activityWire;
    endmethod

    interface SendCommit send; 
        method Action ack();
            let _unused = `DEBUG_BINARYMAP_DISPLAY(("BinaryMap: ack"));
            activityWire <= True;
            output_enqueued.send();
        endmethod 

        method Maybe#(ChannelMessage) dataout();
            return output_message;
        endmethod 
    endinterface 

    interface recv = genWith(generate_recv_commit);

endmodule

// Helper function for testing - wraps add_tile to match compute_binary signature
function Tile add_bf16(Tile x, Tile y, Opcode opc);
    return add_tile(x, y);
endfunction

module mkBinaryMapSmokeTest (Empty);
    let bm <- mkBinaryMap(add_bf16, 0);
endmodule

module mkBinaryMapTest (Empty); 
    let bm <- mkBinaryMap(add_bf16, 0);

    let dummy_message1 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
    };

    let dummy_message2 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
    };

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);

    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx_vec = ?;
    input_idx_vec[0] = 0;
    input_idx_vec[1] = 1;

    Maybe#(BinaryMapConfig) initial_config = tagged Valid BinaryMapConfig {
        opc: ADD_BF16,
        input_idx: input_idx_vec,
        output_idx: 0
    };

    Reg#(Maybe#(ChannelMessage)) input_message1 <- mkReg(tagged Invalid);
    Reg#(Maybe#(ChannelMessage)) input_message2 <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= bm.send.dataout();
    endrule

    rule send_input1 if (isValid(input_message1));
        bm.recv[0].datain(input_message1.Valid);
    endrule

    rule send_input2 if (isValid(input_message2));
        bm.recv[1].datain(input_message2.Valid);
    endrule

    rule ack_input1 if (bm.recv[0].accept());
        input_message1 <= tagged Invalid;
        `DEBUG_BINARYMAP_DISPLAY(("BinaryMap: ack_input1"));
    endrule

    rule ack_input2 if (bm.recv[1].accept());
        input_message2 <= tagged Invalid;
        `DEBUG_BINARYMAP_DISPLAY(("BinaryMap: ack_input2"));
    endrule

    mkAutoFSM(
        seq 
            action 
                input_message1 <= tagged Valid dummy_message1;
                input_message2 <= tagged Valid dummy_message2;
            endaction  
            noAction;
            noAction;
            action 
                if (isValid(output_message)) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Output message is Valid, even though unit is not configured"));
                    $fatal(-1);
                end
            endaction 
            action 
                let x <- bm.set_new_config_raw(initial_config);
                `DEBUG_BINARYMAP_DISPLAY(("Configured BinaryMap"));
            endaction 
            action 
                bm.set_state_raw(tagged Invalid);
            endaction
            action 
                let tile1 = scalar_to_tile(1);
                let tile2 = scalar_to_tile(2);
                let expected = add_tile(tile1, tile2);
                
                let msg1 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                let msg2 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile2, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message1 <= tagged Valid msg1;
                input_message2 <= tagged Valid msg2;
            endaction 
            noAction;
            noAction;
            action 
                let x = bm.send.dataout();
                `DEBUG_BINARYMAP_DISPLAY(("Output message: ", fshow(x)));
                let out_tile = tpl_1(x.Valid.body.Tag_Inner).Tag_Tile;
                if (out_tile != add_tile(scalar_to_tile(1), scalar_to_tile(2))) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Output tile does not match expected result"));
                    $fatal(-1);
                end
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 0) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Stop token is not 0"));
                    $fatal(-1);
                end
                bm.send.ack();
            endaction 
            noAction;
            noAction;
            action 
                let tile3 = scalar_to_tile(5);
                let tile4 = scalar_to_tile(3);
                
                let msg1 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile3, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                let msg2 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile tile4, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message1 <= tagged Valid msg1;
                input_message2 <= tagged Valid msg2;
                `DEBUG_BINARYMAP_DISPLAY(("Put input messages in"));
            endaction 
            noAction;
            noAction;
            action 
                let x = bm.send.dataout();
                `DEBUG_BINARYMAP_DISPLAY(("Output message: ", fshow(x)));
                let out_tile = tpl_1(x.Valid.body.Tag_Inner).Tag_Tile;
                if (out_tile != add_tile(scalar_to_tile(5), scalar_to_tile(3))) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Output tile does not match expected result (5+3=8)"));
                    $fatal(-1);
                end
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 1) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Stop token is not 1"));
                    $fatal(-1);
                end
                bm.send.ack();
            endaction 
            noAction;
            noAction;
            action 
                if (isValid(input_message1) || isValid(input_message2)) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Input messages are Valid, but they should be invalidated"));
                    $fatal(-1);
                end
            endaction 
            action 
                `DEBUG_BINARYMAP_DISPLAY(("SUCCESS: BinaryMap unit passed all tests"));
            endaction 
        endseq 
    );
endmodule

