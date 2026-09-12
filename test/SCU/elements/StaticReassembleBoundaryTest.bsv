import Types::*;
import Parameters::*;
import Configs::*;
import Vector::*;
import CommitIfc::*;
import FIFOF::*;
import StmtFSM::*;
import TestBase::*;
import ReconfigurableIOUnit::*;
import StepDeparallelize::*;
import Rotate::*;
import PromoteOuter::*;

// StaticReassemble lowers to a clipped merge followed by final-boundary
// restoration. Two two-tile streams become one four-tile stream.
module mkStaticReassembleBoundaryTest(Test);
    let left <- mkAR_Linear(0);
    let right <- mkAR_Linear(1);
    let merge <- mkStepDeparallelize(0);
    let rotate <- mkRotate(0);
    let promote <- mkPromoteOuter(0);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);
    rule tick; cycle <= cycle + 1; endrule
    rule timeout if (cycle > 300);
        $display("ERROR: StaticReassemble boundary test timed out, received=%0d", received);
        test_failure();
    endrule
    // The merge dynamically indexes all physical receive wires. Tie off
    // unused lanes, and retain an ended lane's terminal value while the
    // other lane drains, as the production input FIFO interfaces do.
    ChannelMessageBits end_msg = pack(ChannelMessage {body: tagged Tag_EndToken,
        id: GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0}});
    Reg#(Bool) left_ended <- mkReg(False);
    Reg#(Bool) right_ended <- mkReg(False);
    for (Integer k = 2; k < valueOf(NUM_PORTS); k = k + 1) begin
        rule tie_off; merge.recv[k].datain(end_msg); endrule
    end
    rule send_left;
        if (left_ended) merge.recv[0].datain(end_msg);
        else if (left.send_data.dataout() matches tagged Valid .msg) merge.recv[0].datain(msg);
    endrule
    rule ack_left if (merge.recv[0].accept() && !left_ended);
        if (left.send_data.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_EndToken) left_ended <= True;
        end
        left.send_data.ack();
    endrule
    rule send_right;
        if (right_ended) merge.recv[1].datain(end_msg);
        else if (right.send_data.dataout() matches tagged Valid .msg) merge.recv[1].datain(msg);
    endrule
    rule ack_right if (merge.recv[1].accept() && !right_ended);
        if (right.send_data.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_EndToken) right_ended <= True;
        end
        right.send_data.ack();
    endrule
    rule send_merge;
        if (merge.send.dataout() matches tagged Valid .msg) rotate.recv.datain(msg);
    endrule
    rule ack_merge if (rotate.recv.accept()); merge.send.ack(); endrule
    // Rotate provides the one-element lookahead through the group input
    // FIFOs in production. Retain those queues in this standalone harness.
    FIFOF#(ChannelMessageBits) first_lane <- mkSizedFIFOF(2);
    FIFOF#(ChannelMessageBits) second_lane <- mkSizedFIFOF(2);
    rule buffer_first;
        if (rotate.send_1.dataout() matches tagged Valid .msg) begin
            first_lane.enq(msg); rotate.send_1.ack();
        end
    endrule
    rule buffer_second;
        if (rotate.send_2.dataout() matches tagged Valid .msg) begin
            second_lane.enq(msg); rotate.send_2.ack();
        end
    endrule
    rule send_first; promote.recv_1.datain(first_lane.first); endrule
    rule send_second; promote.recv_2.datain(second_lane.first); endrule
    rule ack_first if (promote.recv_1.accept()); first_lane.deq(); endrule
    rule ack_second if (promote.recv_2.accept()); second_lane.deq(); endrule
    rule drain if (cycle % 3 == 0);
        if (promote.send.dataout() matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_Data {.data, .st, .tst}) begin
                StopToken expected = received == 3 ? 3 : 2;
                if (received >= 4 || st != expected) begin
                    $display("ERROR: merged tile %0d expected st=%0d got %0d", received, expected, st);
                    test_failure();
                end
                received <= received + 1;
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (received != 4) test_failure();
                done <= True;
            end
            promote.send.ack();
        end
    endrule
    mkAutoFSM(seq
        action
            Vector#(8, UInt#(32)) shape = replicate(0);
            shape[0] = 2; shape[1] = 1; shape[2] = 1;
            Vector#(8, UInt#(32)) stride = replicate(0); stride[0] = 1;
            let cfg = tagged Valid tagged Tag_AR_Linear AR_LinearCfg {
                output_idx: 0, tensor_shape: shape, out_shape: shape, stride: stride,
                transposed: False, file_path_id: 0, ragged: replicate(False), ragged_file_path_id: -1
            };
            left.set_new_config(cfg, StreamID {id: 0, compute_type: ComputeType_IO});
            right.set_new_config(cfg, StreamID {id: 1, compute_type: ComputeType_IO});
            Vector#(NUM_PORTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) lanes = replicate(tagged Invalid);
            lanes[0] = tagged Valid 0; lanes[1] = tagged Valid 1;
            let a <- merge.set_new_config(tagged Valid tagged Tag_StepDeparallelize StepDeparallelizeConfig {
                input_idx: lanes,
                output_idx: 0, par_factor: 2, rank: 2, switch_cycles: replicate(1)
            });
            let b <- rotate.set_new_config(tagged Valid tagged Tag_Rotate RotateConfig {
                input_idx: 0, output_idx: cons(0, cons(1, nil))
            });
            let c <- promote.set_new_config(tagged Valid tagged Tag_PromoteOuter PromoteOuterConfig {
                input_idx: cons(0, cons(1, nil)), output_idx: 0
            });
        endaction
        await(done);
        test_success();
    endseq);
endmodule
