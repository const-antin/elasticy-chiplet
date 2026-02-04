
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
                    test_failure();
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
                    test_failure();
                end
                let st = tpl_2(x.Valid.body.Tag_Inner);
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
                    test_failure();
                end
                let st = tpl_2(x.Valid.body.Tag_Inner);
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

