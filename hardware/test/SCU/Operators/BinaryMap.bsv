
import Types::*;
import Vector::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/BinaryMap.bsv"

module mkBinaryMapSmokeTest (Test);
    let bm <- mkBinaryMap(add_bf16, 0);
endmodule

module mkBinaryMapTest (Test); 
    let bm <- mkBinaryMap(add_bf16, 0);

    let dummy_message1 = ChannelMessage {
        body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
    };

    let dummy_message2 = ChannelMessage {
        body: tagged Tag_Data tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
    };

    Wire#(Maybe#(ChannelMessageBits)) output_message <- mkDWire(tagged Invalid);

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
        bm.recv[0].datain(pack(input_message1.Valid));
    endrule

    rule send_input2 if (isValid(input_message2));
        bm.recv[1].datain(pack(input_message2.Valid));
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
                    test_failure();
                end
            endaction 
            action 
                let x <- bm.set_new_config_raw(initial_config);
                `DEBUG_BINARYMAP_DISPLAY(("Configured BinaryMap"));
            endaction 
            noAction;
            action 
                let tile1 = scalar_to_tile(1);
                let tile2 = scalar_to_tile(2);
                let expected = add_tile(tile1, tile2);
                
                let msg1 = ChannelMessage {
                    body: tagged Tag_Data tuple4(tagged Tag_Tile tile1, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                let msg2 = ChannelMessage {
                    body: tagged Tag_Data tuple4(tagged Tag_Tile tile2, 0, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message1 <= tagged Valid msg1;
                input_message2 <= tagged Valid msg2;
            endaction 
            noAction;
            noAction;
            action 
                let x = bm.send.dataout();
                ChannelMessage xm = unpack(fromMaybe(?, x));
                `DEBUG_BINARYMAP_DISPLAY(("Output message: ", fshow(x)));
                let out_tile = tpl_1(x.Valid.body.Tag_Data).Tag_Tile;
                if (out_tile != add_tile(scalar_to_tile(1), scalar_to_tile(2))) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Output tile does not match expected result"));
                    test_failure();
                end
                let st = tpl_2(x.Valid.body.Tag_Data);
                if (st != 0) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Stop token is not 0"));
                    test_failure();
                end
                bm.send.ack();
            endaction 
            noAction;
            noAction;
            action 
                let tile3 = scalar_to_tile(5);
                let tile4 = scalar_to_tile(3);
                
                let msg1 = ChannelMessage {
                    body: tagged Tag_Data tuple4(tagged Tag_Tile tile3, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                let msg2 = ChannelMessage {
                    body: tagged Tag_Data tuple4(tagged Tag_Tile tile4, 1, 0, 0),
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
                ChannelMessage xm = unpack(fromMaybe(?, x));
                `DEBUG_BINARYMAP_DISPLAY(("Output message: ", fshow(x)));
                let out_tile = tpl_1(x.Valid.body.Tag_Data).Tag_Tile;
                if (out_tile != add_tile(scalar_to_tile(5), scalar_to_tile(3))) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Output tile does not match expected result (5+3=8)"));
                    test_failure();
                end
                let st = tpl_2(x.Valid.body.Tag_Data);
                if (st != 1) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Stop token is not 1"));
                    test_failure();
                end
                bm.send.ack();
            endaction 
            noAction;
            noAction;
            action 
                if (isValid(input_message1) || isValid(input_message2)) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Input messages are Valid, but they should be invalidated"));
                    test_failure();
                end
            endaction 
            action 
                `DEBUG_BINARYMAP_DISPLAY(("SUCCESS: BinaryMap unit passed all tests"));
            endaction 
        endseq 
    );
endmodule

// `skip_stop_token_check`: combine two operands whose stop tokens DISAGREE and
// keep input 0's tokens on the output, without the strict-match `$fatal`.
//
// This is the mode FlashAttention's `exp_term = exp(score - m_next)` needs.
// `score` is a real per-step source that closes a level at every KV-tile
// boundary; `m_next` is a Scan `next` tap carrying only the loop's per-step
// tokens. They legitimately disagree, and `score`'s tokens are the ones the
// rest of the pipeline (the `P@V` matmul against a V stream that closes the
// same levels) must see. `tokens_from_input_1` cannot express it -- that keeps
// input 1's tokens -- and `SUB_BF16` is not commutative, so the operands
// cannot be swapped to put the trusted one at index 1.
module mkBinaryMapSkipStopTokenCheckTest (Test);
    let bm <- mkBinaryMap(add_bf16, 0);

    Wire#(Maybe#(ChannelMessageBits)) output_message <- mkDWire(tagged Invalid);

    Vector#(2, UInt#(TLog#(NUM_PORTS))) input_idx_vec = ?;
    input_idx_vec[0] = 0;
    input_idx_vec[1] = 1;

    Maybe#(BinaryMapConfig) initial_config = tagged Valid BinaryMapConfig {
        opc: ADD_BF16,
        input_idx: input_idx_vec,
        output_idx: 0,
        tokens_from_input_1: False,
        skip_stop_token_check: True
    };

    Reg#(Maybe#(ChannelMessage)) input_message1 <- mkReg(tagged Invalid);
    Reg#(Maybe#(ChannelMessage)) input_message2 <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= bm.send.dataout();
    endrule

    rule send_input1 if (isValid(input_message1));
        bm.recv[0].datain(pack(input_message1.Valid));
    endrule

    rule send_input2 if (isValid(input_message2));
        bm.recv[1].datain(pack(input_message2.Valid));
    endrule

    rule ack_input1 if (bm.recv[0].accept());
        input_message1 <= tagged Invalid;
    endrule

    rule ack_input2 if (bm.recv[1].accept());
        input_message2 <= tagged Invalid;
    endrule

    mkAutoFSM(
        seq
            action
                let x <- bm.set_new_config_raw(initial_config);
                `DEBUG_BINARYMAP_DISPLAY(("Configured BinaryMap with skip_stop_token_check"));
            endaction
            noAction;
            // st1 = 1 (input 0 closes a level here), st2 = 0. Under the strict
            // check this pair is a `$fatal`; the run reaching the next step at
            // all is half the assertion.
            action
                let tile1 = scalar_to_tile(4);
                let tile2 = scalar_to_tile(6);
                let msg1 = ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile tile1, 1, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                let msg2 = ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile tile2, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_CU }, pid: 0 }
                };
                input_message1 <= tagged Valid msg1;
                input_message2 <= tagged Valid msg2;
            endaction
            noAction;
            noAction;
            action
                let x = bm.send.dataout();
                ChannelMessage xm = unpack(fromMaybe(?, x));
                `DEBUG_BINARYMAP_DISPLAY(("Output message: ", fshow(x)));
                if (!isValid(x)) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: no output for mismatched stop tokens"));
                    test_failure();
                end
                let out_tile = tpl_1(xm.body.Tag_Data).Tag_Tile;
                if (out_tile != add_tile(scalar_to_tile(4), scalar_to_tile(6))) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: Output tile does not match expected result (4+6=10)"));
                    test_failure();
                end
                let st = tpl_2(xm.body.Tag_Data);
                if (st != 1) begin
                    `DEBUG_BINARYMAP_DISPLAY(("ERROR: expected input 0's stop token (1) on the output, got ", fshow(st)));
                    test_failure();
                end
                bm.send.ack();
            endaction
            action
                `DEBUG_BINARYMAP_DISPLAY(("SUCCESS: BinaryMap skip_stop_token_check passed"));
            endaction
        endseq
    );
endmodule
