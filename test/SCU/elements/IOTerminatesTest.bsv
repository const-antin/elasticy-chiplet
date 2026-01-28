import Types::*;
import Parameters::*;
import Configs::*;
import Vector::*;
import List::*;
import StmtFSM::*;
import TestBase::*;
import Connectable::*;

`include "src/DebugFlags.bsv"
`include "src/SCU/elements/ReconfigurableIOUnit.bsv"

typedef 1024 NUM_EXPECTED_OUTPUTS;

(* synthesize *)
module mkIOTerminatesTest(Test);

    Vector#(8, UInt#(32)) tensor_shape = replicate(0);
    tensor_shape[0] = 128;
    tensor_shape[1] = 1;
    tensor_shape[2] = 1;
    tensor_shape[3] = 8;
    Vector#(8, UInt#(32)) out_shape = replicate(0);
    out_shape[0] = 128;
    out_shape[1] = 1;
    out_shape[2] = 1;
    out_shape[3] = 8;
    Vector#(8, UInt#(32)) stride = replicate(0);
    stride[0] = 8;
    stride[1] = 8;
    stride[2] = 16;
    stride[3] = 1;

    Maybe#(ReconfigurableIOUnitConfig) io_cfg = tagged Valid tagged Tag_AR_Linear AR_LinearCfg{ 
        output_idx: fromInteger(0), 
        tensor_shape: tensor_shape, 
        out_shape: out_shape, 
        stride: stride, 
        transposed: True, 
        file_path_id: fromInteger(3),
        id: GlobalPortID{ sid: StreamID{ id:1, compute_type: ComputeType_IO }, pid: 1 }
        };
    
    Bit#(4) stage_position = 0;
    let ar_linear <- mkAR_Linear(stage_position);
    

    Reg#(UInt#(64)) got_outputs <- mkReg(0);
    FIFOF#(ChannelMessage) output_fifo <- mkPipelineFIFOF;

    rule put if (ar_linear.send_data.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        ar_linear.send_data.ack();
    endrule 

    rule drain;
        if (output_fifo.notEmpty) begin
            let out <- toGet(output_fifo).get();
            got_outputs <= got_outputs + 1;
        end
    endrule 

    let fsm <- mkAutoFSM(
        seq
            action 
                let _ <- ar_linear.set_new_config(io_cfg);
            endaction 
            action 
                ar_linear.set_default_config();
            endaction 
            await(got_outputs == fromInteger(valueOf(NUM_EXPECTED_OUTPUTS)));
            repeat(1024) noAction;
            action 
                if (got_outputs != fromInteger(valueOf(NUM_EXPECTED_OUTPUTS))) begin
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("ERROR: Expected ", fromInteger(valueOf(NUM_EXPECTED_OUTPUTS)), " outputs, but got ", fshow(got_outputs)));
                    test_failure();
                end else begin
                    `DEBUG_RECONFIGURABLEIOUNIT_DISPLAY(("SUCCESS: Expected ", fromInteger(valueOf(NUM_EXPECTED_OUTPUTS)), " outputs, got at least", fshow(got_outputs)));
                    test_success();
                end
            endaction 
        endseq
    );
endmodule 

      