import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import DebugFlags::*;
import TestBase::*;
import StmtFSM::*;

`include "src/SCU/Operators/Filter.bsv"

module mkFilterSmokeTest (Test);
    Bit#(4) stage_position = 0;
    let filt <- mkFilter(stage_position);

    rule fin;
        test_success();
    endrule
endmodule

// end_token is standard multi-input propagation (data_et && ctr_et), not
// derived from ctr position -- see Filter.bsv's module doc. This matters
// specifically for inclusive mode: it always drops the pair that
// naturally carries both real end tokens, so the actual OUTPUT never
// shows et=1, yet completion must still be tracked correctly.
module mkFilterTest (Test);
    Bit#(4) stage_position = 0;
    let filt <- mkFilter(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkDataMsg(UInt#(16) v, StopToken st, EndToken et);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile resize(pack(v)), st, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMsg(UInt#(16) ctr, EndToken et);
        return pack(ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile resize(pack(ctr)), 0, et, 0),
            id: default_id
        });
    endfunction

    FIFOF#(ChannelMessageBits) data_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) ctr_fifo <- mkSizedFIFOF(8);
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(8);

    rule send_data if (data_fifo.notEmpty);
        filt.recv[0].datain(data_fifo.first);
    endrule
    rule ack_data if (filt.recv[0].accept());
        data_fifo.deq();
    endrule

    rule send_ctr if (ctr_fifo.notEmpty);
        filt.recv[1].datain(ctr_fifo.first);
    endrule
    rule ack_ctr if (filt.recv[1].accept());
        ctr_fifo.deq();
    endrule

    rule drain_output if (filt.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        filt.send.ack();
    endrule

    function Tuple2#(Data, EndToken) extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .*, .et, .*}: return tuple2(d, et);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val, EndToken expected_et);
        action
            let {d, et} = extractMsg(output_fifo.first);
            if (d != tagged Tag_Tile resize(pack(expected_val)) || et != expected_et) begin
                $display("ERROR: expected val=%d et=%d", expected_val, expected_et);
                $display("  got: d=", fshow(d), " et=", fshow(et));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    mkAutoFSM(seq
        // --- Exclusive (inclusive=False), tc=4: drops ctr=0, keeps 1,2,3.
        // The real end lands on ctr=3/data=13 (both data_et and ctr_et=1
        // there, matching how a real upstream stream -- e.g. Counter's own
        // last tile -- would actually be tokened), which is also the last
        // kept pair here, so the output DOES show et=1.
        action
            filt.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0,
                ctr_input_idx: 1,
                output_idx: 0,
                inclusive: False,
                tc: 4
            });
        endaction

        action data_fifo.enq(mkDataMsg(10, 0, 0)); ctr_fifo.enq(mkCtrMsg(0, 0)); endaction
        action data_fifo.enq(mkDataMsg(11, 0, 0)); ctr_fifo.enq(mkCtrMsg(1, 0)); endaction
        action data_fifo.enq(mkDataMsg(12, 0, 0)); ctr_fifo.enq(mkCtrMsg(2, 0)); endaction
        action data_fifo.enq(mkDataMsg(13, 0, 1)); ctr_fifo.enq(mkCtrMsg(3, 1)); endaction

        delay(30);

        checkOutput(11, 0);
        checkOutput(12, 0);
        checkOutput(13, 1);

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: exclusive filter produced an extra output (ctr=0 should have been dropped)");
                test_failure();
            end
            if (!filt.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag not set after the real end was output and acked");
                test_failure();
            end
        endaction

        // --- Inclusive (inclusive=True), tc=4: drops ctr=3, keeps 0,1,2.
        // ctr=3/data=23 (the pair carrying both real end tokens) is
        // dropped -- inclusive mode always drops it -- so NONE of the
        // kept outputs show et=1. Completion must still be tracked via
        // the dropped pair, not the (nonexistent) et=1 output.
        action
            filt.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0,
                ctr_input_idx: 1,
                output_idx: 0,
                inclusive: True,
                tc: 4
            });
        endaction

        action data_fifo.enq(mkDataMsg(20, 0, 0)); ctr_fifo.enq(mkCtrMsg(0, 0)); endaction
        action data_fifo.enq(mkDataMsg(21, 0, 0)); ctr_fifo.enq(mkCtrMsg(1, 0)); endaction
        action data_fifo.enq(mkDataMsg(22, 0, 0)); ctr_fifo.enq(mkCtrMsg(2, 0)); endaction

        delay(20);

        action
            if (filt.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag set before the real end was ever seen");
                test_failure();
            end
        endaction

        action data_fifo.enq(mkDataMsg(23, 0, 1)); ctr_fifo.enq(mkCtrMsg(3, 1)); endaction

        delay(30);

        checkOutput(20, 0);
        checkOutput(21, 0);
        checkOutput(22, 0);

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: inclusive filter produced an extra output (ctr=tc-1 should have been dropped)");
                test_failure();
            end
            if (data_fifo.notEmpty || ctr_fifo.notEmpty) begin
                $display("ERROR: filter left an unconsumed input (the dropped pair must still be consumed)");
                test_failure();
            end
            if (!filt.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag not set after the real end was seen on a dropped pair");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule
