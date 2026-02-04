import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import TestBase::*;

`include "src/SCU/Operators/Partition.bsv"

module mkPartitionSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let partition <- mkPartition(stage_position);

    rule fin;
        test_success();
    endrule 
endmodule

module mkPartitionTest (Test);
    Bit#(4) stage_position = 0;
    let partition <- mkPartition(stage_position);

    FIFOF#(ChannelMessage) input_fifo <- mkFIFOF;
    FIFOF#(ChannelMessage) selector_fifo <- mkFIFOF;
    Vector#(PARTITION_NUM_OUTPUTS, FIFOF#(ChannelMessage)) output_fifos <- replicateM(mkFIFOF);

    let inmsg_1 = ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0};
    let inmsg_2 = ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 4, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0};
    let sel_1 = ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 5, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0};
    let sel_2 = ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 1, 0, 0, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0};

    let exp_1 = ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 0, 0, 1, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0};
    let exp_2 = ChannelMessage {body: tagged Tag_Inner tuple4(tagged Tag_Tile 4, 0, 1, 0), id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0}, ctr: 0};
    
    for (Integer i = 0; i < valueOf(PARTITION_NUM_OUTPUTS); i = i + 1) begin
        rule put_output if (partition.send_outputs[i].dataout() matches tagged Valid .msg);
            output_fifos[i].enq(msg);
            partition.send_outputs[i].ack();
        endrule
    end

    mkConnection(input_fifo, partition.recv_inputs);
    mkConnection(selector_fifo, partition.recv_selector);

    mkAutoFSM(seq
        action
            $display("Starting partition test");
        endaction 
        action
            let x <- partition.set_new_config(tagged Valid tagged Tag_Partition PartitionConfig { min_sel_idx: 0, output_idx: cons(tagged Valid 0, cons(tagged Valid 1, cons(tagged Valid 2, cons(tagged Valid 3, nil))))});
            $display("Set config: %s", fshow(x));
        endaction 
        action
            partition.set_default_config();
        endaction 
        action
            $display("Sending input and selector messages");
            input_fifo.enq(inmsg_1);
            selector_fifo.enq(sel_1);
        endaction
        action 
            $display("Output 0: %s", fshow(output_fifos[0].first));
            output_fifos[0].deq();
            if (output_fifos[0].first != exp_1) begin
                $display("ERROR: First output[0] is not as expected");
                test_failure();
            end
            $display("Output 1: %s", fshow(output_fifos[2].first));
            output_fifos[2].deq();
            if (output_fifos[2].first != exp_1) begin
                $display("ERROR: First output[2] is not as expected");
                test_failure();
            end
        endaction 
        action
            input_fifo.enq(inmsg_2);
            selector_fifo.enq(sel_2);
        endaction
        action 
            $display("Output 0: %s", fshow(output_fifos[0].first));
            output_fifos[0].deq();
            if (output_fifos[0].first != exp_2) begin
                $display("ERROR: Second output[0] is not as expected");
                test_failure();
            end
        endaction 
        action 
            if (input_fifo.notEmpty) begin
                $display("ERROR: Input FIFO is not empty");
                test_failure();
            end 
            if (selector_fifo.notEmpty) begin
                $display("ERROR: Selector FIFO is not empty");
                test_failure();
            end

        endaction 
        
        test_success();

    endseq);
endmodule
