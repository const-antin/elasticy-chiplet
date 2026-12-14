import ReconfigurableIOUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import Configs::*;
import FShow::*;
import TestBase::*;
import SpecialFIFOs::*;
import CommitIfc::*;

// == mkAR_Const: a config-literal burst source ==
//
// AR_Const emits `count` copies of one compile-time literal tile and then
// stops -- no file, no off-chip read. Its real use is supplying a Scan's
// per-invocation `ctr_max` when the compiler knew that trip count as a
// Literal, one copy per loop invocation per Select control context.
//
// Two properties are worth pinning down, and neither had any test before:
//
//  1. `count` copies, not one. Emitting a single copy starved every context
//     after the first, wedging any multi-invocation or multi-physical-tile-state
//     Scan whose ctr came from a Literal.
//
//  2. ONE standalone Tag_EndToken after the whole burst -- not one per copy.
//     The burst is a single stream of `count` tiles, so a consumer that
//     treats each token as a stream end (Select's own trigger/ctr_max
//     drains do exactly that) would otherwise see `count` stream ends.
//
// The two emitting rules discriminate on `sent_count < total_count` versus
// `>=` in their PREDICATES rather than in their bodies, which is what keeps
// bsc able to prove them exclusive -- see the sibling bug fixed in
// TakeLast.bsv, where an in-body tag test left two rules with identical
// predicates and one silently blocked the other.
module mkARConstTest (Test);
    let dut <- mkAR_Const(0);

    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_IO};

    Tile literal = 7;
    UInt#(16) burst = 3;

    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);
    rule drain if (dut.send_data.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        dut.send_data.ack();
    endrule

    // Without this, an under-emitting burst (the exact regression property 1
    // guards) would stall the FSM on a never-arriving tile and hang the sim
    // instead of failing. Fail loudly instead.
    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule watchdog if (cycle > 2000);
        $display("ERROR: watchdog fired -- AR_Const never completed its burst plus end token");
        test_failure();
    endrule

    function Action checkTile(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (cm.body matches tagged Tag_Data .t) begin
                if (tpl_1(t) != tagged Tag_Tile literal) begin
                    $display("ERROR [%s]: expected the config literal tile, got: ", label, fshow(tpl_1(t)));
                    test_failure();
                end
            end else begin
                $display("ERROR [%s]: expected a data tile, got: ", label, fshow(cm.body));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    function Action checkEnd(String label);
        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR [%s]: expected the burst's single trailing end token, got: ", label, fshow(cm.body));
                test_failure();
            end
            output_fifo.deq();
        endaction
    endfunction

    mkAutoFSM(seq
        action
            dut.set_new_config(tagged Valid tagged Tag_AR_Const AR_ConstCfg {
                output_idx: 0,
                value: literal,
                count: burst
            }, my_sid);
        endaction

        delay(60);

        checkTile("copy 0");
        checkTile("copy 1");
        checkTile("copy 2");

        // Exactly one token closes the whole burst.
        checkEnd("burst end");

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: AR_Const kept emitting after its burst and end token -- a per-copy end token or a runaway source");
                test_failure();
            end
            if (!dut.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag not set after the terminal token was acked");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule

// count=1 is the degenerate case the old single-emission behaviour happened
// to get right, kept as a guard so a fix for `count` copies can't regress it.
// count=0 is normalised to 1 by set_new_config, so this covers both.
module mkARConstSingleTest (Test);
    let dut <- mkAR_Const(0);

    StreamID my_sid = StreamID {id: 0, compute_type: ComputeType_IO};
    Tile literal = 42;

    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(8);
    rule drain if (dut.send_data.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        dut.send_data.ack();
    endrule

    Reg#(UInt#(32)) cycle <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule watchdog if (cycle > 2000);
        $display("ERROR: watchdog fired -- count=1 burst never produced its tile plus token");
        test_failure();
    endrule

    mkAutoFSM(seq
        action
            dut.set_new_config(tagged Valid tagged Tag_AR_Const AR_ConstCfg {
                output_idx: 0,
                value: literal,
                count: 1
            }, my_sid);
        endaction

        delay(40);

        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_Data .* ? True : False)) begin
                $display("ERROR: expected one data tile first, got: ", fshow(cm.body));
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            ChannelMessage cm = unpack(output_fifo.first);
            if (!(cm.body matches tagged Tag_EndToken ? True : False)) begin
                $display("ERROR: expected the trailing end token, got: ", fshow(cm.body));
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: count=1 burst emitted more than one tile plus one token");
                test_failure();
            end
            if (!dut.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end-token-dequeued flag not set");
                test_failure();
            end
        endaction

        test_success();
    endseq);
endmodule
