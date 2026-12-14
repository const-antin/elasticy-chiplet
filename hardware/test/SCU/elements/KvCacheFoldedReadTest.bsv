package KvCacheFoldedReadTest;

// ============================================================================
// KvCacheRead: the multi-physical tile fold, as a differential test.
//
// WHY THIS FILE EXISTS
// The FlashAttention layer that drains and the one that deadlocks differ, among
// other things, in the head_dim fold on their two KVRead nodes. Straight from
// the generated configs:
//
//   small (drains, 136,216 cycles)      big (deadlocks, ~22.7k cycles)
//   ---------------------------------   ---------------------------------
//   node A out_shape [0,2,1] str[0,16,1]  node A out_shape [0,2,8] str[0,16,1]
//   node B out_shape [0,1,2] str[0,1,16]  node B out_shape [0,8,2] str[0,1,16]
//
// (example/out/dynamic_combined_elasticy_fa{,_big}/hwsim/graph/PackedConfigs.bsv,
// lines 270/281 and 246/257. trigger_rank 0 and row_offset 257 in all four.)
//
// The `8` is head_dim/tile (128/16 vs 16/16): one logical tile spanning 8
// physical tiles. It takes totalTiles per burst from 2 to 16. The leading
// 0 is NOT the interesting part -- it is a dynamic-axis placeholder, since the
// outer extent comes from the runtime seq_len (ReconfigurableIOUnit.bsv:856,
// :1009).
//
// WHAT THIS TESTS, AND WHAT IT DELIBERATELY DOES NOT
// This asserts a structural invariant only: a request for seq_len bursts of
// totalTiles tiles must produce exactly seq_len*totalTiles tiles and then stop.
// It does NOT assert specific st/t_st values for the folded cases. Hand-deriving
// 48 expected stop levels from dfsim and getting one wrong would produce a
// confident false failure, which is worse than no test. Instead every tile's
// st/t_st is printed, so the folded trace can be diffed against the unfolded
// one -- the two differ only in the fold, which is the whole point.
//
// So: if the folded variants drain here and the unfolded ones do too, KVRead's
// own burst walk is exonerated and the deadlock lives downstream of it. If a
// folded variant hangs, the timeout reports exactly how many tiles escaped
// before it wedged, which localizes it inside the walk. Either outcome is
// informative, which is what makes it worth running.
//
// The active dimensions are placed at indices 1 and 2 to match the real
// configs, NOT at 6/7 like the older tests in KvCacheReadWriteTest.bsv. Where
// the active dims sit relative to the eight-deep walk affects which dim is
// "innermost", so using the real positions is the point of a differential test.
// ============================================================================

import ReconfigurableIOUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import Configs::*;
import StmtFSM::*;
import CommitIfc::*;
import TestBase::*;

// idx and seq_len travel as a resize()'d Tag_Tile, never Tag_Scalar -- see the
// PORT NOTE in KvCacheReadWriteTest.bsv. Sending Tag_Scalar makes the DUT
// silently ignore the request.
function ChannelMessageBits mkIdxTileInner(UInt#(32) v, StopToken st, TileSt tst, GlobalPortID gpid);
    return pack(ChannelMessage{
        body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(v)), st, tst),
        id: gpid
    });
endfunction

function ChannelMessageBits mkEndTokenInner(GlobalPortID gpid);
    return pack(ChannelMessage{ body: tagged Tag_EndToken, id: gpid });
endfunction

// Build an out_shape / stride vector with the two active dims at 1 and 2,
// exactly as vecFromListPad(Cons(0, Cons(a, Cons(b, Nil))), 0) does.
function Vector#(8, UInt#(32)) shape2(Integer d1, Integer d2);
    Vector#(8, UInt#(32)) v = replicate(0);
    v[1] = fromInteger(d1);
    v[2] = fromInteger(d2);
    return v;
endfunction

// ----------------------------------------------------------------------------
// Shared body. `expectedTiles` must equal seq_len * (d1*d2).
// ----------------------------------------------------------------------------
// `throttle` models a backpressuring consumer: output is accepted only one
// cycle in `throttle`. throttle=1 accepts every cycle (the free-running case).
// This matters because the real layer measures CONS_STALL at 72% of cycles on
// both KVRead nodes -- a walk that is correct when drained greedily can still
// be wrong when it has to hold state across a stall, and the free-running case
// never exercises that.
module mkFoldedReadBody#(Integer d1, Integer d2, Integer sd1, Integer sd2,
                         Integer seq_len, Integer expectedTiles,
                         Integer throttle, String label)(Test);

    let kv_read <- mkIndexedRangeReader(0);

    FIFOF#(ChannelMessageBits) idxQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ <- mkSizedFIFOF(4);

    rule pump_idx if (idxQ.notEmpty);
        kv_read.recv_idx.datain(idxQ.first);
    endrule
    rule ack_idx if (kv_read.recv_idx.accept());
        idxQ.deq();
    endrule

    rule pump_seq if (seqQ.notEmpty);
        kv_read.recv_seq_len.datain(seqQ.first);
    endrule
    rule ack_seq if (kv_read.recv_seq_len.accept());
        seqQ.deq();
    endrule

    // Counted and traced rather than buffered: the folded cases emit 48 tiles,
    // and a too-small output FIFO would itself look like a stall.
    Reg#(UInt#(32)) seen     <- mkReg(0);
    Reg#(UInt#(32)) ends     <- mkReg(0);
    Reg#(Bool)      bad_body <- mkReg(False);

    Reg#(UInt#(32)) thr_ctr <- mkReg(0);
    rule thr_tick;
        thr_ctr <= (thr_ctr + 1) % fromInteger(throttle);
    endrule

    rule drain_output if (thr_ctr == 0
                          &&& kv_read.send_data.dataout() matches tagged Valid .msg);
        kv_read.send_data.ack();
        ChannelMessage cm = unpack(msg);
        case (cm.body) matches
            tagged Tag_Data {.*, .st, .tst}: begin
                $display("[%s] tile#%0d st=%0d t_st=%0d", label, seen + 1, st, tst);
                seen <= seen + 1;
            end
            tagged Tag_EndToken: begin
                $display("[%s] end token after %0d tile(s)", label, seen);
                ends <= ends + 1;
            end
            default: begin
                $display("ERROR [%s]: unexpected message body kind", label);
                bad_body <= True;
            end
        endcase
    endrule

    IndexedRangeReadCfg cfg = IndexedRangeReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        len_in_idx: 1,
        tensor_shape: shape2(d1, d2),
        out_shape:    shape2(d1, d2),
        stride:       shape2(sd1, sd2),
        transposed: False,
        file_path_id: -1,
        trigger_rank: 0,      // as in all four real configs
        row_offset: 257       // ditto
    };

    mkAutoFSM(seq
        action
            $display("[%s] out_shape=[0,%0d,%0d] stride=[0,%0d,%0d] seq_len=%0d -> expect %0d tiles",
                     label, d1, d2, sd1, sd2, seq_len, expectedTiles);
            $display("[%s] consumer throttle: accept 1 cycle in %0d", label, throttle);
            kv_read.set_new_config(tagged Valid (tagged Tag_IndexedRangeRead cfg),
                                   StreamID{ id: 0, compute_type: ComputeType_IO });
        endaction
        delay(5);
        action
            idxQ.enq(mkIdxTileInner(1, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkIdxTileInner(fromInteger(seq_len), 0, 0, ?));
        endaction

        // The load-bearing wait. If the fold wedges the walk, this never
        // completes and the timeout rule reports how far it got.
        await(seen >= fromInteger(expectedTiles));

        // Close both channels -- handle_control_end_tokens needs idx AND
        // seq_len to be Tag_EndToken together.
        action
            idxQ.enq(mkEndTokenInner(?));
        endaction
        action
            seqQ.enq(mkEndTokenInner(?));
        endaction
        delay(200);

        action
            $display("[%s] RESULT tiles=%0d (want %0d) end_tokens=%0d",
                     label, seen, expectedTiles, ends);
            if (bad_body) begin
                $display("ERROR [%s]: saw an unexpected body kind", label);
                test_failure_with_code(1);
            end else if (seen != fromInteger(expectedTiles)) begin
                $display("ERROR [%s]: emitted %0d tiles, want %0d", label, seen, expectedTiles);
                test_failure_with_code(1);
            end else
                test_success();
        endaction
    endseq);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 60000);
        $display("ERROR [%s]: TIMEOUT with %0d of %0d tiles emitted, %0d end tokens.",
                 label, seen, expectedTiles, ends);
        $display("ERROR [%s]: a partial count here localizes the wedge inside the burst walk.", label);
        test_failure_with_code(1);
    endrule
endmodule

// ---------------------------------------------------------------------------
// The four real shapes. seq_len = 3 throughout, so expected tile counts are
// 3*totalTiles: unfolded 3*2 = 6, folded 3*16 = 48.
// ---------------------------------------------------------------------------

// --- small / drains: totalTiles = 2 -------------------------------------
(* synthesize *)
module mkKvReadUnfoldedATest(Test);   // out_shape [0,2,1] stride [0,16,1]
    let t <- mkFoldedReadBody(2, 1, 16, 1, 3, 6, 1, "unfoldedA");
    return t;
endmodule

(* synthesize *)
module mkKvReadUnfoldedBTest(Test);   // out_shape [0,1,2] stride [0,1,16]
    let t <- mkFoldedReadBody(1, 2, 1, 16, 3, 6, 1, "unfoldedB");
    return t;
endmodule

// --- big / deadlocks: totalTiles = 16, the head_dim fold ------------------
(* synthesize *)
module mkKvReadFoldedATest(Test);     // out_shape [0,2,8] stride [0,16,1]
    let t <- mkFoldedReadBody(2, 8, 16, 1, 3, 48, 1, "foldedA");
    return t;
endmodule

(* synthesize *)
module mkKvReadFoldedBTest(Test);     // out_shape [0,8,2] stride [0,1,16]
    let t <- mkFoldedReadBody(8, 2, 1, 16, 3, 48, 1, "foldedB");
    return t;
endmodule

// ---------------------------------------------------------------------------
// Same shapes, but with a backpressuring consumer (accept 1 cycle in 7). The
// real nodes sit at CONS_STALL ~72%, so this is much closer to the condition
// under which the big layer actually wedges than the free-running case above.
// ---------------------------------------------------------------------------

(* synthesize *)
module mkKvReadUnfoldedAThrottledTest(Test);
    let t <- mkFoldedReadBody(2, 1, 16, 1, 3, 6, 7, "unfoldedA/thr7");
    return t;
endmodule

(* synthesize *)
module mkKvReadFoldedAThrottledTest(Test);
    let t <- mkFoldedReadBody(2, 8, 16, 1, 3, 48, 7, "foldedA/thr7");
    return t;
endmodule

(* synthesize *)
module mkKvReadFoldedBThrottledTest(Test);
    let t <- mkFoldedReadBody(8, 2, 1, 16, 3, 48, 7, "foldedB/thr7");
    return t;
endmodule

// ---------------------------------------------------------------------------
// Contract test for the non-Tag_Tile payload path.
//
// start_request's guard only requires Tag_Data, so a request carrying any other
// Data variant reaches the body and is dropped: request_accepted is never sent
// and the unit never starts. This pins that as the *known* behaviour rather
// than an accident, because it is a silent failure -- it is what made every
// test of this node time out having emitted nothing, and it looks exactly like
// starvation from outside. ReconfigurableIOUnit.bsv's else-branch now logs it,
// but only when DEBUG_RECONFIGURABLEIOUNIT != 0, and that flag ships as 0.
// This test therefore asserts the observable consequence, which is unaffected
// by the flag.
// ---------------------------------------------------------------------------
function ChannelMessageBits mkScalarPayload(UInt#(32) v, GlobalPortID gpid);
    Scalar sc = unpack(truncate(pack(v)));
    return pack(ChannelMessage{
        body: tagged Tag_Data tuple3(tagged Tag_Scalar sc, 0, 0),
        id: gpid
    });
endfunction

(* synthesize *)
module mkKvReadNonTilePayloadIgnoredTest(Test);
    let kv_read <- mkIndexedRangeReader(0);

    FIFOF#(ChannelMessageBits) idxQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ <- mkSizedFIFOF(4);

    rule pump_idx if (idxQ.notEmpty);
        kv_read.recv_idx.datain(idxQ.first);
    endrule
    rule ack_idx if (kv_read.recv_idx.accept());
        idxQ.deq();
    endrule
    rule pump_seq if (seqQ.notEmpty);
        kv_read.recv_seq_len.datain(seqQ.first);
    endrule
    rule ack_seq if (kv_read.recv_seq_len.accept());
        seqQ.deq();
    endrule

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule drain_output if (kv_read.send_data.dataout() matches tagged Valid .msg);
        kv_read.send_data.ack();
        ChannelMessage cm = unpack(msg);
        if (cm.body matches tagged Tag_Data {.*, .st, .tst}) begin
            $display("[nonTile] UNEXPECTED tile st=%0d t_st=%0d", st, tst);
            seen <= seen + 1;
        end
    endrule

    IndexedRangeReadCfg cfg = IndexedRangeReadCfg{
        output_idx: 0, idx_in_idx: 0, len_in_idx: 1,
        tensor_shape: shape2(2, 1), out_shape: shape2(2, 1), stride: shape2(16, 1),
        transposed: False, file_path_id: -1, trigger_rank: 0, row_offset: 257
    };

    mkAutoFSM(seq
        action
            kv_read.set_new_config(tagged Valid (tagged Tag_IndexedRangeRead cfg),
                                   StreamID{ id: 0, compute_type: ComputeType_IO });
        endaction
        delay(5);
        action
            idxQ.enq(mkScalarPayload(1, ?));
        endaction
        action
            seqQ.enq(mkScalarPayload(3, ?));
        endaction
        delay(1000);
        action
            if (seen != 0) begin
                $display("ERROR [nonTile]: emitted %0d tile(s) from a Tag_Scalar request; the DUT is documented to require Tag_Tile", seen);
                test_failure_with_code(1);
            end else begin
                $display("[nonTile] confirmed: a Tag_Scalar request is silently ignored (0 tiles in 1000 cycles)");
                test_success();
            end
        endaction
    endseq);
endmodule

endpackage
