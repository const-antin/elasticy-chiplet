import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import DebugFlags::*;
import TestBase::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Connectable::*;

`include "src/DebugFlags.bsv"
`include "src/SCU/Operators/Flatten.bsv"

module mkFlattenSmokeTest (Test);
    let f <- mkFlatten(0);
    rule fin;
        test_success();
    endrule 
endmodule

module mkFlattenTest (Test); 
    let f <- mkFlatten(0);

    let dummy_message = ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0),
        id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
    };

    let input_fifo <- mkPipelineFIFOF;

    mkConnection(f.recv, input_fifo);

    Maybe#(ReconfigurableMetaUnitConfig) initial_config = tagged Valid tagged Tag_Flatten FlattenConfig {
        input_idx: 0,
        output_idx: 0,
        rank: 1
    };

    Maybe#(ReconfigurableMetaUnitConfig) intermediate_config = tagged Invalid;

    mkAutoFSM(
        seq 
            action 
                input_fifo.enq(dummy_message);
            endaction  
            noAction;
            noAction;
            action 
                if (f.send.dataout() matches tagged Valid .x) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Output message is Valid, even through unit is not configured"));
                    test_failure();
                end
            endaction 
            action 
                let x <- f.set_new_config(initial_config);
                `DEBUG_FLATTEN_DISPLAY(("Configured Flatten"));
            endaction 
            action 
                f.set_default_config();
            endaction 
            await(isValid(f.send.dataout()));
            action 
                let x = f.send.dataout();
                `DEBUG_FLATTEN_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 0) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Stop token is not 0, but it should just pass through (st < rank)"));
                    test_failure();
                end
                f.send.ack();
            endaction 
            action 
                let cmsg_st_1 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 1, 0, 0),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
                input_fifo.enq(cmsg_st_1);
            endaction 
            await(isValid(f.send.dataout()));
            action 
                let x = f.send.dataout();
                `DEBUG_FLATTEN_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 0) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Stop token is not 0, but it should flatten to 0 (st == rank)"));
                    `DEBUG_FLATTEN_DISPLAY(("st: ", fshow(st)));
                    test_failure();
                end
                f.send.ack();
            endaction
            action 
                let cmsg_st_2 = ChannelMessage {
                    body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 3, 0, 1),
                    id: GlobalPortID { sid: StreamID { id: 0, compute_type: ComputeType_MU }, pid: 0 }
                };
                input_fifo.enq(cmsg_st_2);
            endaction 
            await(isValid(f.send.dataout()));
            action 
                let x = f.send.dataout();
                `DEBUG_FLATTEN_DISPLAY(("Output message: ", fshow(x)));
                let st = tpl_2(x.Valid.body.Tag_Inner);
                if (st != 2) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Stop token is not 2, but it should flatten to 2 (st > rank)"));
                    `DEBUG_FLATTEN_DISPLAY(("st: ", fshow(st)));
                    test_failure();
                end
                f.send.ack();
            endaction 
            action 
                if (input_fifo.notEmpty) begin
                    `DEBUG_FLATTEN_DISPLAY(("ERROR: Input message is Valid, but it should be invalidated"));
                    test_failure();
                end
            endaction 
            action 
                `DEBUG_FLATTEN_DISPLAY(("SUCCESS: Flatten unit passed all tests"));
                test_success();
            endaction 
        endseq 
    );
endmodule

