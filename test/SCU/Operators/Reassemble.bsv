
import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import CommitIfc::*;
import Configs::*;
import FShow::*;
import StmtFSM::*;
import TestBase::*;

`include "src/SCU/Operators/Reassemble.bsv"

module mkReassembleSmokeTest (Test);
    let r <- mkReassemble(0);

    rule fin;
        `DEBUG_REASSEMBLE_DISPLAY(("SUCCESS"));
        test_success();
    endrule
endmodule

// Exercises the multi-hot sequential lock-and-drain rewrite: a single
// selector tile with TWO set bits (global bits 0 and 2, which resolve via
// idx_lo/idx_hi/partition_indices to local ports 0 and 1 respectively) must
// be processed in ascending bit order -- port 0 drained fully to its own
// hold_rank boundary before port 1 is even looked at -- with each port's
// boundary flit promoted by st_add = sel_st - hold_rank + 1, matching
// dfsim's hwsim-df/operators/reassemble.rs per-port lock-and-drain
// semantics. It also checks that all_outputs_end_token_dequeued() does NOT
// fire just because the first drained port delivered its own End -- it must
// wait until every configured port has ended.
module mkReassembleTest (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_sel if (sel_fifo.notEmpty);
        r.recv_selector.datain(sel_fifo.first);
    endrule
    rule ack_sel if (r.recv_selector.accept());
        sel_fifo.deq();
    endrule

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (input_fifo[i].notEmpty);
            r.recv_inputs[i].datain(input_fifo[i].first);
        endrule
        rule ack_input if (r.recv_inputs[i].accept());
            input_fifo[i].deq();
        endrule
    end

    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    // idx_lo=0, idx_hi=3, num_inputs=2, partition_indices[0]=2 -> bucket 0
    // (global bits [0,1]) maps to local port 0, bucket 1 (global bits [2,3])
    // maps to local port 1.
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    partition_indices[0] = 2;

    // hold_rank=1: a flit with st=0 is mid-tile (not yet a boundary); a flit
    // with st=1 is the per-port boundary. sel_st=5 -> st_add = 5 - 1 + 1 = 5,
    // so the promoted boundary st should read 1 + 5 = 6.
    StopToken hold_rank = 1;
    StopToken sel_st = 5;
    StopToken expected_boundary_st = 1 + 5;

    mkAutoFSM(seq
        action
            r.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                input_idx: replicate(tagged Invalid),
                output_idx: 0,
                num_inputs: 2,
                sel_fifo_idx: 0,
                idx_lo: 0,
                idx_hi: 3,
                partition_indices: partition_indices,
                hold_rank: hold_rank
            });
        endaction

        // One multi-hot selector tile selecting global bits {0, 2}.
        action
            Bit#(128) mask = (128'b1 << 0) | (128'b1 << 2);
            sel_fifo.enq(mkMsg(tagged Tag_Tile zeroExtend(mask), sel_st, 0));
        endaction

        // Port 0's two flits ONLY, for now: mid-tile, then its own
        // boundary+End. Port 1's flits are deliberately withheld until
        // after the intermediate all_outputs_end_token_dequeued() check
        // below -- if they were enqueued up front, the whole selector mask
        // (both bits) would drain within the same delay() window and the
        // "port 1 still pending" hardware state this test wants to observe
        // would never actually exist at the point it's checked.
        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(10), 0, 0));
        endaction
        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(11), 1, 1));
        endaction

        delay(20);

        // Ascending-bit-order requirement: port 0's two flits come out FIRST.
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 1 (port0 mid-tile): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(10)) begin
                $display("ERROR: expected port0's first tile (10)"); test_failure();
            end
            if (st != 0 || et != 0) begin
                $display("ERROR: expected unpromoted st=0/et=0 for non-boundary flit, got st=%d et=%d", st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 2 (port0 boundary): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(11)) begin
                $display("ERROR: expected port0's second tile (11)"); test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1 for port0 boundary, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output before port1 has even been fed any data");
                test_failure();
            end
        endaction

        // Port 0 alone has ended -- the unit must NOT yet report done, since
        // port 1's own End hasn't arrived (in fact port 1 hasn't been fed
        // any data at all yet). Regression check for the "first et=1
        // forwarded == whole unit done" bug that the naive single-flag
        // design would have had for multi-hot masks.
        action
            if (r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() fired after only port 0 ended (port 1 still pending)");
                test_failure();
            end
        endaction

        // Now feed port 1's two flits: mid-tile, then its own boundary+End.
        action
            input_fifo[1].enq(mkMsg(tagged Tag_Tile scalar_to_tile(20), 0, 0));
        endaction
        action
            input_fifo[1].enq(mkMsg(tagged Tag_Tile scalar_to_tile(21), 1, 1));
        endaction

        delay(20);

        // Ascending-bit-order requirement continued: port 1's two flits next.
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 3 (port1 mid-tile): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(20)) begin
                $display("ERROR: expected port1's first tile (20)"); test_failure();
            end
            if (st != 0 || et != 0) begin
                $display("ERROR: expected unpromoted st=0/et=0 for non-boundary flit, got st=%d et=%d", st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction
        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("Reassemble out 4 (port1 boundary): st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(21)) begin
                $display("ERROR: expected port1's second tile (21)"); test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1 for port1 boundary, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output after both ports drained");
                test_failure();
            end
        endaction

        // Now that BOTH ports have delivered their own End, the unit must
        // report done.
        action
            if (!r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() did not fire after both ports ended");
                test_failure();
            end
        endaction

        action
            `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble multi-hot test passed all checks ==="));
            test_success();
        endaction
    endseq);
endmodule

// Regression test for findLocalInputPort conflating "bucket 0 matched" with
// "out of range / no match". This Reassemble covers only global bits [2,3]
// (idx_lo=2, idx_hi=3, a single bucket -> local port 0); a selector mask
// with bit 0 set (which belongs to some OTHER Reassemble sharing this same
// global selector) must be dropped, NOT spuriously routed to local port 0.
// Port 0's input FIFO is loaded with exactly ONE real flit for the one
// legitimate bit (bit 2). Before the fix, findLocalInputPort returned
// plain `0` (not Maybe) both when bucket 0 matched and when nothing did, so
// the foreign bit 0 would ALSO lock onto and drain port 0 first -- with
// only one flit ever enqueued on port 0, that first (spurious) drain would
// consume the real flit for the foreign bit, and the second (legitimate)
// lock-and-drain for bit 2 would then stall forever waiting for a second
// port-0 flit that is never sent: a hang, not just a wrong value. The fixed
// module must instead drop the foreign bit and emit exactly one output
// (the real one, for bit 2).
module mkReassembleForeignBitTest (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_sel if (sel_fifo.notEmpty);
        r.recv_selector.datain(sel_fifo.first);
    endrule
    rule ack_sel if (r.recv_selector.accept());
        sel_fifo.deq();
    endrule

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (input_fifo[i].notEmpty);
            r.recv_inputs[i].datain(input_fifo[i].first);
        endrule
        rule ack_input if (r.recv_inputs[i].accept());
            input_fifo[i].deq();
        endrule
    end

    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    // idx_lo=2, idx_hi=3, num_inputs=1 -> the single bucket [2,3] is local
    // port 0. Global bit 0 is outside this range entirely.
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    StopToken hold_rank = 1;
    StopToken sel_st = 5;
    StopToken expected_boundary_st = 1 + 5;

    mkAutoFSM(seq
        action
            r.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                input_idx: replicate(tagged Invalid),
                output_idx: 0,
                num_inputs: 1,
                sel_fifo_idx: 0,
                idx_lo: 2,
                idx_hi: 3,
                partition_indices: partition_indices,
                hold_rank: hold_rank
            });
        endaction

        // Selector mask with a FOREIGN bit (0, outside [2,3]) and one
        // legitimate bit (2, -> local port 0).
        action
            Bit#(128) mask = (128'b1 << 0) | (128'b1 << 2);
            sel_fifo.enq(mkMsg(tagged Tag_Tile zeroExtend(mask), sel_st, 0));
        endaction

        // Exactly ONE real flit for local port 0 (boundary+end). If the
        // foreign bit spuriously locked onto port 0 too, this single flit
        // would be consumed by that spurious drain and the legitimate
        // drain for bit 2 would then hang waiting for a second flit that
        // never arrives.
        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(99), 1, 1));
        endaction

        delay(20);

        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("ForeignBitTest out: st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(99)) begin
                $display("ERROR: expected the real port0 tile (99), foreign bit corrupted routing");
                test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected extra output -- foreign bit must not have produced anything");
                test_failure();
            end
        endaction

        action
            `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble foreign-bit test passed ==="));
            test_success();
        endaction
    endseq);
endmodule

// Regression test for the "configured port that is never selected"
// completion hole. This Reassemble is configured with num_inputs=2 (ports
// 0 and 1), but only port 0's bucket (global bit 0) is EVER selected by any
// selector mask over the whole config lifetime -- port 1's bucket (global
// bits [2,3]) is never referenced and local port 1 is never fed any data,
// so its bit in the ack()-driven rg_ports_ended tracking can never be set.
// Before the fix, all_outputs_end_token_dequeued() depended solely on that
// per-port-ended bitmask matching every configured port, so this scenario
// would hang forever (and, since ReconfigurableMetaUnit.bsv ANDs this unit's
// completion into the MU-wide done signal, hang the whole MU). The fixed
// module must still report done once the selector's own final flit
// (sel_et=1 on the only mask it ever sends) has been latched and that
// mask's bits are fully drained.
module mkReassembleNeverSelectedPortTest (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_sel if (sel_fifo.notEmpty);
        r.recv_selector.datain(sel_fifo.first);
    endrule
    rule ack_sel if (r.recv_selector.accept());
        sel_fifo.deq();
    endrule

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (input_fifo[i].notEmpty);
            r.recv_inputs[i].datain(input_fifo[i].first);
        endrule
        rule ack_input if (r.recv_inputs[i].accept());
            input_fifo[i].deq();
        endrule
    end

    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    // Same bucket shape as mkReassembleTest (port0 = bits [0,1], port1 =
    // bits [2,3]), but port1's bits are never selected below.
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    partition_indices[0] = 2;
    StopToken hold_rank = 1;
    StopToken sel_st = 5;
    StopToken expected_boundary_st = 1 + 5;

    mkAutoFSM(seq
        action
            r.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                input_idx: replicate(tagged Invalid),
                output_idx: 0,
                num_inputs: 2,
                sel_fifo_idx: 0,
                idx_lo: 0,
                idx_hi: 3,
                partition_indices: partition_indices,
                hold_rank: hold_rank
            });
        endaction

        // The ONLY selector mask this config lifetime ever sends: bit 0
        // only (port 1's bits never appear), with sel_et=1 marking it as
        // the selector channel's own final flit.
        action
            Bit#(128) mask = (128'b1 << 0);
            sel_fifo.enq(mkMsg(tagged Tag_Tile zeroExtend(mask), sel_st, 1));
        endaction

        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(7), 1, 1));
        endaction

        delay(20);

        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("NeverSelectedPortTest out: st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(7)) begin
                $display("ERROR: expected port0's only tile (7)"); test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        // The whole point of this test: port 1 was configured but never
        // selected, so its rg_ports_ended bit can never be set -- yet the
        // unit must still report done, because the selector itself ended
        // and its one-and-only mask is now fully drained.
        action
            if (!r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() never fired for a never-selected configured port -- this would hang the whole MU");
                test_failure();
            end
        endaction

        action
            `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble never-selected-port test passed ==="));
            test_success();
        endaction
    endseq);
endmodule

// Regression test for a premature-completion bug found in review: an
// earlier attempt at the "selector ended + mask empty" completion check
// latched a ONE-CYCLE-DELAYED "was idle with an empty mask" flag instead of
// testing the live condition. That flag can only ever be true on the cycle
// immediately following a selector fetch (the only idle+empty-mask state
// `compute` could reach at all under that earlier design), which is
// precisely the cycle a non-empty mask has JUST been populated and its
// (real, still-undrained) port is about to be locked -- not the cycle
// everything is actually done. That bug would make
// all_outputs_end_token_dequeued() fire while the final selector tile's
// data is still in flight, on every well-formed graph (any graph's last
// selector tile has et=1), risking the SCU reconfiguring/tearing down the
// group mid-stream and silently dropping data.
//
// This test is a single-port config (so lock-acquisition happens
// immediately after the selector fetch, with nothing else to interleave)
// whose one-and-only selector mask has et=1 (the final tile). Port 0's
// data is deliberately withheld for several cycles after the selector is
// enqueued: during that gap, `compute` should have already fetched the
// mask and locked onto port 0 (since locking doesn't require any actual
// data), so the unit is genuinely NOT idle (rg_locked is Valid, waiting on
// its port) even though rg_sel_ended is already True. If
// all_outputs_end_token_dequeued() reports True during that gap, the
// premature-completion bug is back.
module mkReassembleNoPrematureCompletionTest (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_sel if (sel_fifo.notEmpty);
        r.recv_selector.datain(sel_fifo.first);
    endrule
    rule ack_sel if (r.recv_selector.accept());
        sel_fifo.deq();
    endrule

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (input_fifo[i].notEmpty);
            r.recv_inputs[i].datain(input_fifo[i].first);
        endrule
        rule ack_input if (r.recv_inputs[i].accept());
            input_fifo[i].deq();
        endrule
    end

    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    function Tuple3#(Data, StopToken, EndToken) extractDSE(ChannelMessageBits bits);
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.d, .st, .et, .*}: return tuple3(d, st, et);
            default: return tuple3(?, ?, ?);
        endcase
    endfunction

    // Single bucket [0,3] -> local port 0 only.
    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    StopToken hold_rank = 1;
    StopToken sel_st = 5;
    StopToken expected_boundary_st = 1 + 5;

    mkAutoFSM(seq
        action
            r.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                input_idx: replicate(tagged Invalid),
                output_idx: 0,
                num_inputs: 1,
                sel_fifo_idx: 0,
                idx_lo: 0,
                idx_hi: 3,
                partition_indices: partition_indices,
                hold_rank: hold_rank
            });
        endaction

        // The one-and-only selector mask this config lifetime ever sends,
        // with sel_et=1 marking it as the selector channel's own final
        // flit -- but port 0's data is deliberately NOT enqueued yet.
        action
            Bit#(128) mask = (128'b1 << 0);
            sel_fifo.enq(mkMsg(tagged Tag_Tile zeroExtend(mask), sel_st, 1));
        endaction

        // Give the unit time to fetch the mask and lock onto port 0 (both
        // of which require no actual data -- see the mask-advance branch in
        // Reassemble.bsv) before checking. The premature-completion bug
        // this regression-tests latches all_outputs_end_token_dequeued()
        // sticky-True almost immediately after the selector fetch (well
        // within this gap) and it never clears itself, so checking once at
        // the end of the withholding period is exactly as effective at
        // catching it as checking every individual cycle would be.
        delay(8);
        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected output before port0 was ever fed any data");
                test_failure();
            end
            if (r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: PREMATURE all_outputs_end_token_dequeued()==True while port0's final-tile data is still in flight");
                test_failure();
            end
        endaction

        // Now feed port 0's one real flit: its own boundary+End.
        action
            input_fifo[0].enq(mkMsg(tagged Tag_Tile scalar_to_tile(42), 1, 1));
        endaction

        delay(20);

        action
            let {d, st, et} = extractDSE(output_fifo.first);
            $display("NoPrematureCompletionTest out: st=%d et=%d", st, et);
            if (d != tagged Tag_Tile scalar_to_tile(42)) begin
                $display("ERROR: expected port0's only tile (42)"); test_failure();
            end
            if (st != expected_boundary_st || et != 1) begin
                $display("ERROR: expected promoted st=%d/et=1, got st=%d et=%d", expected_boundary_st, st, et);
                test_failure();
            end
            output_fifo.deq();
        endaction

        // Only now, after port 0's data has actually drained, must the unit
        // report done.
        action
            if (!r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() did not fire after port0's data actually drained");
                test_failure();
            end
        endaction

        action
            `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble no-premature-completion test passed ==="));
            test_success();
        endaction
    endseq);
endmodule

// Regression test for a secondary hang identified alongside the
// premature-completion bug above: with the old mkWire-backed
// select_message, `compute` could only ever fire on a cycle that satisfied
// branch A, branch B, or "a fresh selector tile arrived" -- so if the
// FINAL selector tile's own mask were all-zero (no bits set, only its
// et=1 marking the end of the selector channel), `compute` would never
// again have a reason to fire once that all-zero fetch's own cycle passed,
// and the completion latch would never be set: a hang, even with this
// task's own fix, unless replacing select_message's Wire with a
// mkDWire-backed Maybe (which lets `compute` fire on every cycle
// regardless of selector traffic) also incidentally closes this case.
// This configures a single port that's never selected via a mask that is
// never anything but all-zero (its one and only flit has et=1 and no bits
// set), and asserts completion is still eventually observed.
module mkReassembleEmptyFinalMaskTest (Test);
    let r <- mkReassemble(0);

    let default_id = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};

    function ChannelMessageBits mkMsg(Data d, StopToken st, EndToken et);
        return pack(ChannelMessage {body: tagged Tag_Inner tuple4(d, st, et, 0), id: default_id});
    endfunction

    FIFOF#(ChannelMessageBits) sel_fifo <- mkSizedFIFOF(4);
    Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits)) input_fifo <- replicateM(mkSizedFIFOF(8));
    FIFOF#(ChannelMessageBits) output_fifo <- mkSizedFIFOF(16);

    rule send_sel if (sel_fifo.notEmpty);
        r.recv_selector.datain(sel_fifo.first);
    endrule
    rule ack_sel if (r.recv_selector.accept());
        sel_fifo.deq();
    endrule

    for (Integer i = 0; i < valueOf(REASSEMBLE_MAX_NUM_INPUTS); i = i + 1) begin
        rule send_input if (input_fifo[i].notEmpty);
            r.recv_inputs[i].datain(input_fifo[i].first);
        endrule
        rule ack_input if (r.recv_inputs[i].accept());
            input_fifo[i].deq();
        endrule
    end

    rule drain_output if (r.send.dataout() matches tagged Valid .msg);
        output_fifo.enq(msg);
        r.send.ack();
    endrule

    Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partition_indices = replicate(0);
    StopToken hold_rank = 1;
    StopToken sel_st = 5;

    mkAutoFSM(seq
        action
            r.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                input_idx: replicate(tagged Invalid),
                output_idx: 0,
                num_inputs: 1,
                sel_fifo_idx: 0,
                idx_lo: 0,
                idx_hi: 3,
                partition_indices: partition_indices,
                hold_rank: hold_rank
            });
        endaction

        // The one-and-only selector flit: an ALL-ZERO mask (no bits set at
        // all) with et=1 -- the selector channel's own final flit carries
        // no work whatsoever.
        action
            Bit#(128) mask = 0;
            sel_fifo.enq(mkMsg(tagged Tag_Tile zeroExtend(mask), sel_st, 1));
        endaction

        delay(15);

        action
            if (output_fifo.notEmpty) begin
                $display("ERROR: unexpected output -- the only selector tile ever sent selected nothing");
                test_failure();
            end
            if (!r.all_outputs_end_token_dequeued()) begin
                $display("ERROR: all_outputs_end_token_dequeued() never fired for an all-zero final selector mask -- this would hang the whole MU");
                test_failure();
            end
        endaction

        action
            `DEBUG_REASSEMBLE_DISPLAY(("=== SUCCESS: Reassemble empty-final-mask test passed ==="));
            test_success();
        endaction
    endseq);
endmodule
