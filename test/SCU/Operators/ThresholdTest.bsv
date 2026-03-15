import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import ConfigReg::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/Threshold.bsv"

module mkThresholdSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let th <- mkThreshold(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

module mkThresholdTest (Test);
    Bit#(4) stage_position = 0;
    let th <- mkThreshold(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, 0, 0), id: default_id, ctr: 0});
    endfunction

    FIFOF#(ChannelMessageBits) input_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) data_out_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) pred_out_fifo <- mkSizedFIFOF(8);

    rule send_input if (input_fifo.notEmpty);
        th.recv.datain(input_fifo.first);
    endrule

    rule ack_input if (th.recv.accept());
        input_fifo.deq();
    endrule

    rule drain_data if (th.send_data.dataout() matches tagged Valid .msg);
        data_out_fifo.enq(msg);
        th.send_data.ack();
    endrule

    rule drain_pred if (th.send_pred.dataout() matches tagged Valid .msg);
        pred_out_fifo.enq(msg);
        th.send_pred.ack();
    endrule

    function Data extractData(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .cnt, .et}: return d;
            default: return ?;
        endcase
    endfunction

    mkAutoFSM(seq
        action
            let x <- th.set_new_config(tagged Valid tagged Tag_Threshold ThresholdConfig {
                input_idx: 0,
                data_output_idx: 0,
                pred_output_idx: 1,
                rank: 1,
                threshold: 4
            });
        endaction
        action th.set_default_config(); endaction

        // Group 1: 3 items st=0, then 1 item st=1 (rank boundary)
        // Count at boundary = 3+1 = 4 >= threshold=4 => over => bitmask=2
        action input_fifo.enq(mkMsg(tagged Tag_Tile 10, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 20, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 30, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 40, 1)); endaction

        delay(30);

        // Drain 4 data outputs
        action data_out_fifo.deq(); endaction
        action data_out_fifo.deq(); endaction
        action data_out_fifo.deq(); endaction
        action
            let d = extractData(data_out_fifo.first);
            $display("Data out 4: %s", fshow(d));
            if (d != tagged Tag_Tile 40) begin
                $display("ERROR: expected data 40, got %s", fshow(d));
                test_failure();
            end
            data_out_fifo.deq();
        endaction

        // Check pred: should be bitmask=2 (over threshold)
        action
            let pred_d = extractData(pred_out_fifo.first);
            $display("Pred out 1: %s (expect Tag_Tile 2)", fshow(pred_d));
            if (pred_d != tagged Tag_Tile 2) begin
                $display("ERROR: expected bitmask=2 (over threshold), got %s", fshow(pred_d));
                test_failure();
            end
            pred_out_fifo.deq();
        endaction

        // Group 2: 1 item st=0, then 1 with st=1
        // Count = 1+1 = 2 < 4 => under => bitmask=1
        action input_fifo.enq(mkMsg(tagged Tag_Tile 50, 0)); endaction
        action input_fifo.enq(mkMsg(tagged Tag_Tile 60, 1)); endaction

        delay(30);

        action data_out_fifo.deq(); endaction
        action data_out_fifo.deq(); endaction

        action
            let pred_d = extractData(pred_out_fifo.first);
            $display("Pred out 2: %s (expect Tag_Tile 1)", fshow(pred_d));
            if (pred_d != tagged Tag_Tile 1) begin
                $display("ERROR: expected bitmask=1 (under threshold), got %s", fshow(pred_d));
                test_failure();
            end
            pred_out_fifo.deq();
        endaction

        test_success();
    endseq);
endmodule
