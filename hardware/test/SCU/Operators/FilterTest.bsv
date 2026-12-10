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

// The stream end is a standalone Tag_EndToken, forwarded when BOTH inputs
// present one (standard multi-input propagation -- see Filter.bsv's module
// doc), never derived from ctr position. That removes what used to be the
// delicate case: inclusive mode always drops the final pair, so under the
// old inline token NO kept output could carry et=1 and completion had to be
// tracked via the dropped pair. Now the end simply isn't subject to the
// filter predicate at all, and this test asserts it still arrives in that
// exact situation.
module mkFilterTest (Test);
    Bit#(4) stage_position = 0;
    let filt <- mkFilter(stage_position);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkDataMsg(UInt#(16) v, StopToken st);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(v)), st, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkCtrMsg(UInt#(16) ctr);
        return pack(ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile resize(pack(ctr)), 0, et, 0),
            id: default_id
        });
    endfunction

    function ChannelMessageBits mkEnd();
        return pack(ChannelMessage { body: tagged Tag_EndToken, id: default_id });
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

    function Data extractMsg(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.d, .*, .et, .*}: return tuple2(d, et);
            default: return tuple2(?, ?);
        endcase
    endfunction

    function Action checkOutput(UInt#(16) expected_val);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            let d = extractMsg(output_fifo.first);
            if (cm.body matches tagged Tag_EndToken) begin
                $display("ERROR: expected val=%d, got the stream's end token", expected_val);
                test_failure();
            end else if (d != tagged Tag_Tile resize(pack(expected_val))) begin
                $display("ERROR: expected val=%d", expected_val);
                $display("  got: d=", fshow(d));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    function Action checkEnd(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected the trailing end token, got: ", label, fshow(cm.body));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    mkAutoFSM(seq
        // --- Exclusive (inclusive=False), tc=4: drops ctr=0, keeps 1,2,3.
        // Both streams then end with their own message, and Filter forwards
        // a single terminal token after the last kept pair.
        action
            filt.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0,
                ctr_input_idx: 1,
                output_idx: 0,
                inclusive: False,
                tc: 4
            });
        endaction

        action data_fifo.enq(mkDataMsg(10, 0)); ctr_fifo.enq(mkCtrMsg(0)); endaction
        action data_fifo.enq(mkDataMsg(11, 0)); ctr_fifo.enq(mkCtrMsg(1)); endaction
        action data_fifo.enq(mkDataMsg(12, 0)); ctr_fifo.enq(mkCtrMsg(2)); endaction
        action data_fifo.enq(mkDataMsg(13, 0)); ctr_fifo.enq(mkCtrMsg(3)); endaction
        action data_fifo.enq(mkEnd()); ctr_fifo.enq(mkEnd()); endaction

        delay(30);

        checkOutput(11);
        checkOutput(12);
        checkOutput(13);
        checkEnd("exclusive");

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: exclusive filter produced an extra output (ctr=0 should have been dropped)");
                test_failure();
            end
            if (!filt.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag not set after the terminal token was acked");
                test_failure();
            end
        endaction

        // --- Inclusive (inclusive=True), tc=4: drops ctr=3, keeps 0,1,2.
        // The final data pair (ctr=3/data=23) is dropped, as inclusive mode
        // always does. This is the case the old design had to work around;
        // now the terminal token rides no data pair at all, so it still
        // arrives even though the last pair went in the bin.
        action
            filt.set_new_config(tagged Valid tagged Tag_Filter FilterConfig {
                data_input_idx: 0,
                ctr_input_idx: 1,
                output_idx: 0,
                inclusive: True,
                tc: 4
            });
        endaction

        action data_fifo.enq(mkDataMsg(20, 0)); ctr_fifo.enq(mkCtrMsg(0)); endaction
        action data_fifo.enq(mkDataMsg(21, 0)); ctr_fifo.enq(mkCtrMsg(1)); endaction
        action data_fifo.enq(mkDataMsg(22, 0)); ctr_fifo.enq(mkCtrMsg(2)); endaction

        delay(20);

        action
            if (filt.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag set before either stream had ended");
                test_failure();
            end
        endaction

        // The pair that inclusive mode discards, followed by both streams'
        // ends as separate messages.
        action data_fifo.enq(mkDataMsg(23, 0)); ctr_fifo.enq(mkCtrMsg(3)); endaction
        action data_fifo.enq(mkEnd()); ctr_fifo.enq(mkEnd()); endaction

        delay(30);

        checkOutput(20);
        checkOutput(21);
        checkOutput(22);
        checkEnd("inclusive (last data pair dropped)");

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
                $display("ERROR: end-token-dequeued flag not set after the terminal token was acked");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule
