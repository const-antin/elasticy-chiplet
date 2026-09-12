import Types::*;
import Parameters::*;
import Configs::*;
import Vector::*;
import StmtFSM::*;
import TestBase::*;

import ReconfigurableIOUnit::*;
`include "src/SCU/Operators/Flatten.bsv"

// A source invocation wraps a [16,1,1,1,1] tensor. Removing that
// invocation must preserve the batch's final boundary, under backpressure.
module mkARLinearInvocationBoundaryTest(Test);
    let reader <- mkAR_Linear(0);
    let flatten <- mkFlatten(0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    rule tick;
        cycles <= cycles + 1;
        if (cycles > 200) begin
            $display("ERROR: invocation boundary test timed out");
            test_failure();
        end
    endrule
    rule forward_data;
        if (reader.send_data.dataout() matches tagged Valid .bits)
            flatten.recv.datain(bits);
    endrule
    rule acknowledge_data if (flatten.recv.accept());
        reader.send_data.ack();
    endrule
    rule drain if (cycles % 3 == 0);
        if (flatten.send.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_Data {.data, .st, .tst}) begin
                StopToken expected = received == 15 ? 5 : 4;
                if (received >= 16 || st != expected) begin
                    $display("ERROR: tile %0d expected stop %0d got %0d", received, expected, st);
                    test_failure();
                end
                received <= received + 1;
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (received != 16) begin
                    $display("ERROR: expected 16 tiles got %0d", received);
                    test_failure();
                end
                done <= True;
            end
            flatten.send.ack();
        end
    endrule
    mkAutoFSM(seq
        action
            Vector#(8, UInt#(32)) shape = replicate(0);
            shape[0] = 1; shape[1] = 16;
            shape[2] = 1; shape[3] = 1; shape[4] = 1; shape[5] = 1;
            Vector#(8, UInt#(32)) stride = replicate(0);
            stride[1] = 1;
            reader.set_new_config(tagged Valid tagged Tag_AR_Linear AR_LinearCfg {
                output_idx: 0, tensor_shape: shape, out_shape: shape, stride: stride,
                transposed: False, file_path_id: 0, ragged: replicate(False), ragged_file_path_id: -1
            }, StreamID {id: 0, compute_type: ComputeType_IO});
            let unused <- flatten.set_new_config(tagged Valid tagged Tag_Flatten FlattenConfig {
                input_idx: 0, output_idx: 0, rank: 5
            });
        endaction
        await(done);
        test_success();
    endseq);
endmodule
