
import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/Promote.bsv"

module mkPromoteSmokeTest (Test);
    let p <- mkPromote(0);

    rule fin;
        test_success();
    endrule
endmodule

module mkPromoteTest (Test); 
    let p <- mkPromote(0);

    Wire#(Maybe#(ChannelMessage)) output_message <- mkDWire(tagged Invalid);
    Maybe#(ReconfigurableMetaUnitConfig) intermediate_config = tagged Invalid;
    Reg#(Maybe#(ChannelMessage)) input_message <- mkReg(tagged Invalid);

    rule stage_output;
        output_message <= p.send.dataout();
    endrule

    rule send_input if (isValid(input_message));
        p.recv.datain(input_message.Valid);
    endrule

    rule ack_input if (p.recv.accept());
        input_message <= tagged Invalid;
    endrule

    Maybe#(ReconfigurableMetaUnitConfig) initial_config = tagged Valid tagged Tag_Promote PromoteConfig {
        input_idx: 0,
        output_idx: 0,
        rank: 1
    };

    // 0th input:
    let cmsg_st_0 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    // Expected 0th output:
    let cmsg_st_0_expected = ChannelMessage {
        // Stop token should not be incremented, stage counter should be incremented by number of pipeline stages (1)
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 1, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    // First input: 
    let cmsg_st_1 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 1, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    // Expected first output: 
    let cmsg_st_1_expected = ChannelMessage {
        // Stop token should be incremented by 1, stage counter should be incremented by number of pipeline stages (1) 
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 2, 1, 0), 
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let cmsg_st_2 = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 3, 0, 1),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    let cmsg_st_2_expected = ChannelMessage {
        // Stop token should be incremented by 1, stage counter should be incremented by number of pipeline stages (1), end token should be kept the same
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 4, 1, 1),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 },
        ctr: 0
    };

    mkAutoFSM(
        seq 
            action 
                input_message <= tagged Valid cmsg_st_0;
            endaction 
            repeat(2) noAction;
            action 
                if (isValid(output_message)) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Output message is Valid, even through unit is not configured"));
                    test_failure();
                end
            endaction 
            action 
                let x <- p.set_new_config(initial_config);
                `DEBUG_PROMOTE_DISPLAY(("Configured Promote"));
            endaction 
            action 
                p.set_default_config();
                `DEBUG_PROMOTE_DISPLAY(("Set default config"));
            endaction 

            await(isValid(p.send.dataout()));
            action 
                let x = p.send.dataout();
                if (x != tagged Valid cmsg_st_0_expected) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Output message is not as expected."));
                    `DEBUG_PROMOTE_DISPLAY(("Expected: ", fshow(tagged Valid cmsg_st_0_expected)));
                    `DEBUG_PROMOTE_DISPLAY(("Actual: ", fshow(x)));
                    test_failure();
                end else begin 
                    `DEBUG_PROMOTE_DISPLAY(("First output is as expected"));
                end 
                p.send.ack();
            endaction 
            
            action
                input_message <= tagged Valid cmsg_st_1;
            endaction

            await(isValid(p.send.dataout()));
            action 
                let x = p.send.dataout();
                if (x != tagged Valid cmsg_st_1_expected) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Output message is not as expected."));
                    `DEBUG_PROMOTE_DISPLAY(("Expected: ", fshow(tagged Valid cmsg_st_1_expected)));
                    `DEBUG_PROMOTE_DISPLAY(("Actual: ", fshow(x)));
                    test_failure();
                end else begin 
                    `DEBUG_PROMOTE_DISPLAY(("Second output is as expected"));
                end 
                p.send.ack();
            endaction
            
            action 
                input_message <= tagged Valid cmsg_st_2;
            endaction 

            await(isValid(p.send.dataout()));
            action 
                let x = p.send.dataout();
                if (x != tagged Valid cmsg_st_2_expected) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Output message is not as expected."));
                    `DEBUG_PROMOTE_DISPLAY(("Expected: ", fshow(tagged Valid cmsg_st_2_expected)));
                    `DEBUG_PROMOTE_DISPLAY(("Actual: ", fshow(x)));
                    test_failure();
                end else begin 
                    `DEBUG_PROMOTE_DISPLAY(("Third output is as expected"));
                end 
                p.send.ack();
            endaction 

            action 
                if (isValid(input_message)) begin
                    `DEBUG_PROMOTE_DISPLAY(("ERROR: Input message is Valid, but it should be invalidated"));
                    test_failure();
                end
            endaction 

            action 
                `DEBUG_PROMOTE_DISPLAY(("SUCCESS: Promote unit passed all tests"));
                test_success();
            endaction 
        endseq 
    );
endmodule 