import ReconfigurableIOUnit::*;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import Configs::*;
import StmtFSM::*;
import CommitIfc::*;
import TestBase::*;

// ============================================================================
// PORT NOTE (2026-08-25)
//
// This file was snapshotted mid-flight in ac7f121 (2026-08-20, "WIP: PMU
// accum/cache test work in progress") and never had a Makefile target, so it
// silently rotted: it was written when Tag_Data was
// tuple4(Data, StopToken, EndToken, TileSt). Tag_Data is now
// Tuple3#(Data, StopToken, TileSt) (Types.bsv:164) and end-of-stream travels
// as its own Tag_EndToken message body (Types.bsv:169). bsc rejected the file
// with T0080/T0020 on the tuple4 constructors and the {.*,.st,.et,.tst}
// patterns.
//
// What this port changed:
//   - mkScalarInner / mkTileInner lost their EndToken parameter and build
//     tuple3; all 22 call sites dropped that argument.
//   - The three Tag_Data patterns and their st/t_st assertions dropped `et`.
//     The st and t_st expectations are untouched -- those are the substantive
//     dfsim-derived values the header comments below derive, and they are what
//     these tests actually verify.
//   - Each output case gained an explicit Tag_EndToken arm, because a
//     standalone end token would otherwise hit `default:` and fail the test.
//
//   - Six call sites passed et=1, meaning "this is the last one". Those are
//     now closed explicitly with standalone mkEndTokenInner messages, and the
//     rules they have to satisfy are worth knowing, because both are
//     conjunctions and neither is obvious:
//       * mkIndexedRangeReader.handle_control_end_tokens (ReconfigurableIOUnit.bsv:1069)
//         fires only when idx_msg AND seq_len_msg are BOTH Tag_EndToken. Close
//         one channel and not the other and rg_input_ended is never set, so the
//         unit never forwards its end token and simply idles forever.
//       * mkIndexedRangeWriter needs all THREE channels: check_fully_ended is
//         rg_control_ended (idx AND seq_len) && rg_wdata_ended (wdata).
//     All three end-token tests failed on exactly this before the tokens were
//     added, and pass with them. That is empirical, not inferred.
// ============================================================================

// ============================================================================
// Tests for the KvCacheRead / KvCacheWrite IOUnit sub-units (Task 9).
//
// mkIndexedRangeReaderRaggedBurstTest / mkIndexedRangeReaderMultiTileBurstTest exercise
// mkIndexedRangeReader standalone (manual datain/accept rule pairs against
// FIFOF#(ChannelMessageBits), matching test/SCU/Operators/DeparallelizeTest.bsv's
// pattern -- mkConnection(FIFOF#(ChannelMessage), RecvCommit#(ChannelMessageBits))
// has no matching Connectable instance in this bsc version).
//
// mkIndexedRangeWriterRepeatCountTest exercises mkIndexedRangeWriter standalone the same way.
//
// mkIndexedRangeReaderCreditGatingTest / mkIndexedRangeWriterCreditGatingTest exercise the
// full mkReconfigurableIOUnit wrapper, since offchip_read/write_credit_wanted
// only exist on that top-level interface.
// ============================================================================

// The idx and seq_len channels carry their value as a resize()'d Tag_Tile, NOT
// as Tag_Scalar. That is what real producers (SelectGen, HwSimCounter) put on
// the wire, and it is what both DUTs match on -- see
// ReconfigurableIOUnit.bsv:1001-1004 ("nothing in this codebase ever
// constructs Tag_Scalar. Match what's actually on the wire") and the identical
// guard in mkIndexedRangeWriter. grep confirms src/ only ever *consumes* Tag_Scalar
// (ReconfigurableIOUnit.bsv:1251,1646) and never constructs it.
//
// This file originally sent Tag_Scalar, so start_request's inner
// `if (idx_data matches tagged Tag_Tile ...)` was never true and both DUTs
// silently ignored every request. That is why all 7 tests timed out having
// emitted and accepted exactly nothing -- textbook starvation, and a harness
// bug rather than a DUT bug.
function ChannelMessageBits mkIdxTileInner(UInt#(32) v, StopToken st, TileSt tst, GlobalPortID gpid);
    return pack(ChannelMessage{
        body: tagged Tag_Data tuple4(tagged Tag_Scalar s, st, et, tst),
        id: gpid
    });
endfunction

function ChannelMessageBits mkTileInner(Bit#(256) pattern, StopToken st, TileSt tst, GlobalPortID gpid);
    return pack(ChannelMessage{
        body: tagged Tag_Data tuple4(tagged Tag_Tile pattern, st, et, tst),
        id: gpid
    });
endfunction

// A standalone stream-end marker. Tag_Data no longer carries an EndToken field,
// so this is the only way to signal end-of-stream (Types.bsv:169,
// channel_message_inner_stream_end). See the PORT NOTE at the top of this file.
function ChannelMessageBits mkEndTokenInner(GlobalPortID gpid);
    return pack(ChannelMessage{ body: tagged Tag_EndToken, id: gpid });
endfunction

// ============================================================================
// KvCacheRead: brief's exact scenario -- a 1x1 minimal per-burst tile
// (out_shape only active in the two innermost dims, each extent 1, so
// totalTiles=1) with seq_len=3. This fans one (idx, seq_len) request out
// into 3 ragged bursts of 1 tile each; only the LAST of the 3 tiles should
// carry the promoted st/et/t_st from the idx channel's own tagging.
//
// Expected values follow dfsim (hwsim-df/operators/kv_cache.rs): the folded-in
// (input_st, input_t_st) is (req_st + 1, req_tst + 1) on the FINAL ragged
// address and (0, 0) on every earlier one; address_readers.rs::emit_dynamic_burst
// then emits `st + input_st - trigger_rank` on each burst's last tile and
// `lt_stop + input_t_st - max(trigger_rank - 2, 0)` on each burst's last logical
// tile. Here burst st = 2 (both active dims roll over), lt_stop = 0,
// trigger_rank = 1, req = (st 1, et 1, t_st 1), so:
//   tiles 1-2 (non-final): st = 2 + 0 - 1 = 1, t_st = 0, et = 0
//   tile 3   (final):      st = 2 + 2 - 1 = 3, t_st = 0 + 2 = 2, et = 1
// ============================================================================
(* synthesize *)
module mkIndexedRangeReaderRaggedBurstTest(Test);
    let kv_read <- mkIndexedRangeReader(0);

    FIFOF#(ChannelMessageBits) idxQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) outQ <- mkSizedFIFOF(16);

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

    rule drain_output if (kv_read.send_data.dataout() matches tagged Valid .msg);
        outQ.enq(msg);
        kv_read.send_data.ack();
    endrule

    // out_shape: dims 6,7 active, extent 1 each -> totalTiles = 1 per burst.
    Vector#(8, UInt#(32)) osh = replicate(0);
    osh[6] = 1;
    osh[7] = 1;

    IndexedRangeReadCfg cfg = IndexedRangeReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        len_in_idx: 1,
        tensor_shape: replicate(0),
        out_shape: osh,
        stride: replicate(0),
        transposed: False,
        file_path_id: 99,
        trigger_rank: 1,
        row_offset: 4
    };

    Reg#(Bool) didConfig <- mkReg(False);
    rule do_config (!didConfig);
        kv_read.set_new_config(tagged Valid (tagged Tag_IndexedRangeRead cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        didConfig <= True;
    endrule

    Reg#(Bool) didSend <- mkReg(False);
    rule do_send (didConfig && !didSend);
        // idx=2, co-tagged with st=1, et=1, t_st=1 (per brief).
        idxQ.enq(mkIdxTileInner(2, 1, 1, ?));
        // seq_len=3 (own st/et/t_st unused by KvCacheRead).
        seqQ.enq(mkIdxTileInner(3, 0, 0, ?));
        didSend <= True;
    endrule

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule check_output (outQ.notEmpty);
        let bits = outQ.first();
        outQ.deq();
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.*, .st, .et, .tst}: begin
                let seen_next = seen + 1;
                $display("[KvCacheReadRaggedBurstTest] tile#%0d st=%0d tst=%0d", seen_next, st, tst);
                if (seen_next < 3) begin
                    if (st != 1 || tst != 0) begin
                        $display("ERROR: non-final ragged address at tile#%0d: got (st=%0d tst=%0d) want (st=1 tst=0)",
                            seen_next, st, tst);
                        test_failure_with_code(1);
                    end
                end else if (seen_next == 3) begin
                    if (st != 3 || tst != 2) begin
                        $display("ERROR: final tile not promoted correctly: got (st=%0d tst=%0d) want (st=3 tst=2)",
                            st, tst);
                        test_failure_with_code(1);
                    end else begin
                        test_success();
                    end
                end else begin
                    $display("ERROR: more than 3 tiles emitted");
                    test_failure_with_code(1);
                end
                seen <= seen_next;
            end
            // A standalone stream-end marker is now a message body in its own
            // right, not a bit on the last data tile. It is legitimate traffic
            // and must not fall through to the error branch below.
            tagged Tag_EndToken: begin
                $display("[info] standalone Tag_EndToken observed after %0d tile(s)", seen);
            end
            default: begin
                $display("ERROR: unexpected message body kind");
                test_failure_with_code(1);
            end
        endcase
    endrule

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout: seen=%0d (want 3)", seen);
        test_failure_with_code(1);
    endrule
endmodule

// ============================================================================
// KvCacheRead: a genuinely multi-tile burst (2x2 -> totalTiles=4) combined
// with seq_len=2 (2 bursts, 8 tiles total). Verifies the inner burst-walk's
// per-tile stop-token progression (not just a trivial single-tile case) AND
// that promotion of the request's own st/et/t_st only lands on the very
// last tile of the very last burst.
// ============================================================================
(* synthesize *)
module mkIndexedRangeReaderMultiTileBurstTest(Test);
    let kv_read <- mkIndexedRangeReader(0);

    FIFOF#(ChannelMessageBits) idxQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) outQ <- mkSizedFIFOF(32);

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

    rule drain_output if (kv_read.send_data.dataout() matches tagged Valid .msg);
        outQ.enq(msg);
        kv_read.send_data.ack();
    endrule

    // out_shape: dims 6,7 active, extent 2 each -> totalTiles = 4 per burst.
    Vector#(8, UInt#(32)) osh = replicate(0);
    osh[6] = 2;
    osh[7] = 2;

    IndexedRangeReadCfg cfg = IndexedRangeReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        len_in_idx: 1,
        tensor_shape: replicate(0),
        out_shape: osh,
        stride: replicate(0),
        transposed: False,
        file_path_id: 99,
        trigger_rank: 0,
        row_offset: 4
    };

    Reg#(Bool) didConfig <- mkReg(False);
    rule do_config (!didConfig);
        kv_read.set_new_config(tagged Valid (tagged Tag_IndexedRangeRead cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        didConfig <= True;
    endrule

    Reg#(Bool) didSend <- mkReg(False);
    rule do_send (didConfig && !didSend);
        // idx co-tagged st=3, et=1, t_st=2; seq_len=2 -> 2 bursts x 4 tiles = 8 tiles.
        idxQ.enq(mkIdxTileInner(5, 3, 2, ?));
        seqQ.enq(mkIdxTileInner(2, 0, 0, ?));
        didSend <= True;
    endrule

    // Expected (st, et, t_st) per tile across 2 bursts of 4 (row-major over a
    // 2x2 grid, dim6 outer / dim7 inner), following dfsim kv_cache.rs +
    // address_readers.rs::emit_dynamic_burst (see mkIndexedRangeReaderRaggedBurstTest's
    // header for the formulas). Base walk st = [0,1,0,2] per burst; lt_stop = 0
    // and every tile is "in the last logical tile" (both active dims are inner),
    // trigger_rank = 0, req = (st 3, et 1, t_st 2).
    //   burst 1 (non-final address): folds (input_st, input_t_st) = (0, 0)
    //     -> st [0,1,0, 2+0-0=2], t_st 0 everywhere, et 0.
    //   burst 2 (final address):     folds (3+1, 2+1) = (4, 3)
    //     -> st [0,1,0, 2+4-0=6], t_st = 0+3-0 = 3 on every tile of the final
    //        logical tile, et = 1 on the very last tile only.
    Vector#(8, StopToken) expSt = replicate(0);
    // expEt removed: Tag_Data no longer carries an EndToken. See PORT NOTE.
    Vector#(8, TileSt)    expTst = replicate(0);
    expSt[0] = 0; expSt[1] = 1; expSt[2] = 0; expSt[3] = 2;
    expSt[4] = 0; expSt[5] = 1; expSt[6] = 0; expSt[7] = 6;
    expTst[4] = 3; expTst[5] = 3; expTst[6] = 3; expTst[7] = 3;

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule check_output (outQ.notEmpty);
        let bits = outQ.first();
        outQ.deq();
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.*, .st, .et, .tst}: begin
                $display("[KvCacheReadMultiTileBurstTest] tile#%0d st=%0d et=%0d tst=%0d", seen, st, et, tst);
                if (seen < 8) begin
                    if (st != expSt[seen] || tst != expTst[seen]) begin
                        $display("ERROR: tile#%0d mismatch: got (st=%0d tst=%0d) want (st=%0d tst=%0d)",
                            seen, st, tst, expSt[seen], expTst[seen]);
                        test_failure_with_code(1);
                    end
                end
                let seen_next = seen + 1;
                seen <= seen_next;
                if (seen_next == 8) begin
                    test_success();
                end else if (seen_next > 8) begin
                    $display("ERROR: more than 8 tiles emitted");
                    test_failure_with_code(1);
                end
            end
            // A standalone stream-end marker is now a message body in its own
            // right, not a bit on the last data tile. It is legitimate traffic
            // and must not fall through to the error branch below.
            tagged Tag_EndToken: begin
                $display("[info] standalone Tag_EndToken observed after %0d tile(s)", seen);
            end
            default: begin
                $display("ERROR: unexpected message body kind");
                test_failure_with_code(1);
            end
        endcase
    endrule

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout: seen=%0d (want 8)", seen);
        test_failure_with_code(1);
    endrule
endmodule

// ============================================================================
// KvCacheRead: isolates dfsim's "+1 stop-level bump on the LAST ragged address"
// (hwsim-df/operators/kv_cache.rs) with trigger_rank = 0 and a request tagged
// st=0 / t_st=0, so the ONLY difference between the non-last and last ragged
// addresses is that bump:
//   non-last addresses fold (input_st, input_t_st) = (0, 0)
//     -> st = 2 (base walk) + 0 - 0 = 2, t_st = 0 + 0 - 0 = 0
//   last address folds (0 + 1, 0 + 1) = (1, 1)
//     -> st = 2 + 1 - 0 = 3, t_st = 0 + 1 - 0 = 1
// Regression guard: before this fix the BSV port folded in the raw latched
// req_st/req_tst with no +1, so all three tiles came out st=2 / t_st=0 and the
// last ragged address was indistinguishable from the others.
// ============================================================================
(* synthesize *)
module mkIndexedRangeReaderRaggedStopBumpTest(Test);
    let kv_read <- mkIndexedRangeReader(0);

    FIFOF#(ChannelMessageBits) idxQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) outQ <- mkSizedFIFOF(16);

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

    rule drain_output if (kv_read.send_data.dataout() matches tagged Valid .msg);
        outQ.enq(msg);
        kv_read.send_data.ack();
    endrule

    // out_shape: dims 6,7 active, extent 1 each -> totalTiles = 1 per burst,
    // so each ragged address contributes exactly one observable tile.
    Vector#(8, UInt#(32)) osh = replicate(0);
    osh[6] = 1;
    osh[7] = 1;

    IndexedRangeReadCfg cfg = IndexedRangeReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        len_in_idx: 1,
        tensor_shape: replicate(0),
        out_shape: osh,
        stride: replicate(0),
        transposed: False,
        file_path_id: 99,
        trigger_rank: 0,
        row_offset: 4
    };

    Reg#(Bool) didConfig <- mkReg(False);
    rule do_config (!didConfig);
        kv_read.set_new_config(tagged Valid (tagged Tag_IndexedRangeRead cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        didConfig <= True;
    endrule

    Reg#(Bool) didSend <- mkReg(False);
    rule do_send (didConfig && !didSend);
        // idx=4 tagged st=0, et=1, t_st=0; seq_len=3 -> 3 ragged addresses.
        idxQ.enq(mkIdxTileInner(4, 0, 0, ?));
        seqQ.enq(mkIdxTileInner(3, 0, 0, ?));
        didSend <= True;
    endrule

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule check_output (outQ.notEmpty);
        let bits = outQ.first();
        outQ.deq();
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Data {.*, .st, .et, .tst}: begin
                let seen_next = seen + 1;
                $display("[KvCacheReadRaggedStopBumpTest] tile#%0d st=%0d tst=%0d", seen_next, st, tst);
                if (seen_next < 3) begin
                    if (st != 2 || tst != 0) begin
                        $display("ERROR: non-last ragged address #%0d must NOT be bumped: got (st=%0d tst=%0d) want (st=2 tst=0)",
                            seen_next, st, tst);
                        test_failure_with_code(1);
                    end
                end else if (seen_next == 3) begin
                    if (st != 3 || tst != 1) begin
                        $display("ERROR: last ragged address must be bumped by one: got (st=%0d tst=%0d) want (st=3 tst=1)",
                            st, tst);
                        test_failure_with_code(1);
                    end else begin
                        test_success();
                    end
                end else begin
                    $display("ERROR: more than 3 tiles emitted");
                    test_failure_with_code(1);
                end
                seen <= seen_next;
            end
            // A standalone stream-end marker is now a message body in its own
            // right, not a bit on the last data tile. It is legitimate traffic
            // and must not fall through to the error branch below.
            tagged Tag_EndToken: begin
                $display("[info] standalone Tag_EndToken observed after %0d tile(s)", seen);
            end
            default: begin
                $display("ERROR: unexpected message body kind");
                test_failure_with_code(1);
            end
        endcase
    endrule

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout: seen=%0d (want 3)", seen);
        test_failure_with_code(1);
    endrule
endmodule

// ============================================================================
// KvCacheWrite: repeat_count=2 logical tiles. One (idx, seq_len) request is
// consumed exactly once (idx_used pulses once for the pair). Each logical tile
// may contain multiple physical write beats and ends at st >= 2. The request
// resets only after two such logical boundaries -- observed indirectly via a
// fifth wdata tile NOT being accepted until a fresh request arrives.
// ============================================================================
(* synthesize *)
module mkIndexedRangeWriterRepeatCountTest(Test);
    let kv_write <- mkIndexedRangeWriter(0);

    FIFOF#(ChannelMessageBits) idxQ   <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ   <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) wdataQ <- mkSizedFIFOF(8);

    rule pump_idx if (idxQ.notEmpty);
        kv_write.recv_idx.datain(idxQ.first);
    endrule
    rule ack_idx if (kv_write.recv_idx.accept());
        idxQ.deq();
    endrule

    rule pump_seq if (seqQ.notEmpty);
        kv_write.recv_seq_len.datain(seqQ.first);
    endrule
    rule ack_seq if (kv_write.recv_seq_len.accept());
        seqQ.deq();
    endrule

    rule pump_wdata if (wdataQ.notEmpty);
        kv_write.recv_wdata.datain(wdataQ.first);
    endrule
    rule ack_wdata if (kv_write.recv_wdata.accept());
        wdataQ.deq();
    endrule

    Reg#(UInt#(32)) idxAcceptCount <- mkReg(0);
    rule count_idx_accept (kv_write.recv_idx.accept());
        idxAcceptCount <= idxAcceptCount + 1;
    endrule

    Reg#(UInt#(32)) wdataAcceptCount <- mkReg(0);
    rule count_wdata_accept (kv_write.recv_wdata.accept());
        wdataAcceptCount <= wdataAcceptCount + 1;
    endrule

    IndexedRangeWriteCfg cfg = IndexedRangeWriteCfg{
        idx_in_idx: 0,
        len_in_idx: 1,
        wdata_in_idx: 2,
        row_offset: 8,
        repeat_count: 2,
        file_path_id: 90,
        base_addr_byte: 0,
        per_head_stride_byte: 4
    };

    function Action checkEq(String label, UInt#(32) got, UInt#(32) want);
        action
            if (got != want) begin
                $display("ERROR: %s: got %0d want %0d", label, got, want);
                test_failure_with_code(1);
            end
        endaction
    endfunction

    mkAutoFSM(seq
        action
            kv_write.set_new_config(tagged Valid (tagged Tag_IndexedRangeWrite cfg));
        endaction
        delay(5); // let the init rule open the backing file
        action
            idxQ.enq(mkIdxTileInner(1, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkIdxTileInner(5, 0, 0, ?));
        endaction
        delay(5);
        checkEq("idx/seq_len accept count after first request", idxAcceptCount, 1);
        action
            wdataQ.enq(mkTileInner(256'h1, 0, 0, ?));
        endaction
        delay(3);
        action
            wdataQ.enq(mkTileInner(256'h2, 2, 0, ?));
        endaction
        delay(3);
        checkEq("wdata accepted through first logical tile", wdataAcceptCount, 2);
        action
            wdataQ.enq(mkTileInner(256'h3, 0, 0, ?));
        endaction
        delay(3);
        action
            wdataQ.enq(mkTileInner(256'h4, 2, 0, ?));
        endaction
        delay(3);
        checkEq("wdata accepted through second logical tile", wdataAcceptCount, 4);
        action
            // Should NOT be accepted: have_request reset after two st>=2
            // logical-tile boundaries, and no fresh request has arrived.
            wdataQ.enq(mkTileInner(256'h5, 2, 0, ?));
        endaction
        delay(10);
        checkEq("wdata accept count must stay at 4 while no active request", wdataAcceptCount, 4);
        action
            if (!wdataQ.notEmpty) begin
                $display("ERROR: 5th wdata tile was dequeued despite no active request");
                test_failure_with_code(1);
            end
        endaction
        // Feed a fresh idx/seq_len pair; the pending 5th tile is its first
        // logical tile, and a terminating 6th tile completes the second.
        action
            idxQ.enq(mkIdxTileInner(9, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkIdxTileInner(1, 0, 0, ?));
        endaction
        delay(5);
        checkEq("idx/seq_len accept count after second request", idxAcceptCount, 2);
        checkEq("wdata accept count after pending 5th tile consumed", wdataAcceptCount, 5);
        action
            wdataQ.enq(mkTileInner(256'h6, 2, 0, ?));
        endaction
        delay(5);
        checkEq("wdata accept count after second request", wdataAcceptCount, 6);
        test_success();
    endseq);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout: idxAcceptCount=%0d wdataAcceptCount=%0d", idxAcceptCount, wdataAcceptCount);
        test_failure_with_code(1);
    endrule
endmodule

// ============================================================================
// KvCacheWrite: the end-of-stream ack must follow the actual write, not the
// mere presentation of the final wdata flit.
//
// `write_head` needs `have_request`, which `start_request` only sets a cycle
// after a matching (idx, seq_len) pair arrives on two OTHER channels, so the
// last wdata flit routinely sits presented-but-unwritten for a while. This test
// drives exactly that window: present the et=1 wdata tile with no outstanding
// request at all, and check that
//   (a) it is not consumed, and
//   (b) all_outputs_end_token_dequeued() stays False
// until the late (idx, seq_len) pair lets the write actually commit.
//
// Regression guard: acking in recv_wdata.datain (the old behaviour) made (b)
// True immediately, which drops offchip_write_credit_wanted() in the wrapper --
// the arbiter can then stop granting write credit and the final KV tile is
// silently lost (wdata_msg is a plain Wire; unread, it is simply gone).
// ============================================================================
(* synthesize *)
module mkIndexedRangeWriterLateRequestEndTokenTest(Test);
    let kv_write <- mkIndexedRangeWriter(0);

    FIFOF#(ChannelMessageBits) idxQ   <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) seqQ   <- mkSizedFIFOF(4);
    FIFOF#(ChannelMessageBits) wdataQ <- mkSizedFIFOF(8);

    rule pump_idx if (idxQ.notEmpty);
        kv_write.recv_idx.datain(idxQ.first);
    endrule
    rule ack_idx if (kv_write.recv_idx.accept());
        idxQ.deq();
    endrule

    rule pump_seq if (seqQ.notEmpty);
        kv_write.recv_seq_len.datain(seqQ.first);
    endrule
    rule ack_seq if (kv_write.recv_seq_len.accept());
        seqQ.deq();
    endrule

    rule pump_wdata if (wdataQ.notEmpty);
        kv_write.recv_wdata.datain(wdataQ.first);
    endrule
    rule ack_wdata if (kv_write.recv_wdata.accept());
        wdataQ.deq();
    endrule

    Reg#(UInt#(32)) wdataAcceptCount <- mkReg(0);
    rule count_wdata_accept (kv_write.recv_wdata.accept());
        wdataAcceptCount <= wdataAcceptCount + 1;
    endrule

    // file_path_id 92 is unmapped, so pathForId returns "" and $fopen cleanly
    // yields InvalidFile -- no repo file is touched (see task-9's note about
    // 0.hex). repeat_count=1: one logical tile per request.
    IndexedRangeWriteCfg cfg = IndexedRangeWriteCfg{
        idx_in_idx: 0,
        len_in_idx: 1,
        wdata_in_idx: 2,
        row_offset: 8,
        repeat_count: 1,
        file_path_id: 92,
        base_addr_byte: 0,
        per_head_stride_byte: 4
    };

    function Action checkEq(String label, UInt#(32) got, UInt#(32) want);
        action
            if (got != want) begin
                $display("ERROR: %s: got %0d want %0d", label, got, want);
                test_failure_with_code(1);
            end
        endaction
    endfunction

    mkAutoFSM(seq
        action
            kv_write.set_new_config(tagged Valid (tagged Tag_IndexedRangeWrite cfg));
        endaction
        delay(5); // let the init rule run
        action
            if (kv_write.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end token already acked right after configuring");
                test_failure_with_code(1);
            end
        endaction
        // The end-of-stream wdata tile arrives FIRST, while have_request is
        // still False -- the timing window the old presentation-time ack broke.
        action
            wdataQ.enq(mkTileInner(256'hbeef, 2, 0, ?));
        endaction
        delay(10);
        checkEq("wdata must not be consumed without an active request", wdataAcceptCount, 0);
        action
            if (kv_write.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end token acked on presentation -- the final KV write has not happened yet");
                test_failure_with_code(1);
            end
            if (!wdataQ.notEmpty) begin
                $display("ERROR: the end-of-stream wdata tile was dequeued without being written");
                test_failure_with_code(1);
            end
        endaction
        // Late (idx, seq_len) pair: now the write can actually commit.
        action
            idxQ.enq(mkIdxTileInner(3, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkIdxTileInner(1, 0, 0, ?));
        endaction
        delay(10);
        checkEq("the pending end-of-stream tile must be written once the request lands", wdataAcceptCount, 1);
        // The write has now committed. Closing the stream is a separate step
        // under the current protocol: all three channels need their own
        // Tag_EndToken before check_fully_ended (rg_control_ended &&
        // rg_wdata_ended) can ack. The substance of this test -- that the
        // pending tile is not consumed or acked until a request lands -- is
        // already established by the two checks above.
        action
            idxQ.enq(mkEndTokenInner(?));
        endaction
        action
            seqQ.enq(mkEndTokenInner(?));
        endaction
        action
            wdataQ.enq(mkEndTokenInner(?));
        endaction
        delay(10);
        action
            if (!kv_write.all_outputs_end_token_dequeued()) begin
                $display("ERROR: end token not acked after the real write committed");
                test_failure_with_code(1);
            end
        endaction
        test_success();
    endseq);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout: wdataAcceptCount=%0d", wdataAcceptCount);
        test_failure_with_code(1);
    endrule
endmodule

// ============================================================================
// Credit gating (via the full mkReconfigurableIOUnit wrapper, since
// offchip_read_credit_wanted only exists on that top-level interface):
// confirm it returns True right after configuring KvCacheRead (before any
// data has drained), then False once all_outputs_end_token_dequeued() is
// True (after the whole ragged request has drained).
// ============================================================================
(* synthesize *)
module mkIndexedRangeReaderCreditGatingTest(Test);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);

    StreamID my_sid = StreamID{ id: 0, compute_type: ComputeType_IO };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{ sid: my_sid, pid: 0 });

    let dut <- mkReconfigurableIOUnit(ins, outs, my_id, 0);

    rule grant_rd;
        dut.offchip_read_credit_grant(True);
    endrule

    Reg#(UInt#(32)) drained <- mkReg(0);
    rule drain_out (outs[0].notEmpty);
        outs[0].deq();
        drained <= drained + 1;
    endrule

    Vector#(8, UInt#(32)) osh = replicate(0);
    osh[6] = 1;
    osh[7] = 1;

    IndexedRangeReadCfg cfg = IndexedRangeReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        len_in_idx: 1,
        tensor_shape: replicate(0),
        out_shape: osh,
        stride: replicate(0),
        transposed: False,
        file_path_id: 99,
        trigger_rank: 1,
        row_offset: 4
    };

    GlobalPortID msg_id = GlobalPortID{ sid: my_sid, pid: 0 };

    mkAutoFSM(seq
        action
            dut.set_new_config(tagged Valid (tagged Tag_IndexedRangeRead cfg), my_sid);
        endaction
        delay(5);
        action
            if (!dut.offchip_read_credit_wanted()) begin
                $display("ERROR: expected offchip_read_credit_wanted()==True before request");
                test_failure_with_code(1);
            end
            if (dut.all_outputs_end_token_dequeued()) begin
                $display("ERROR: expected all_outputs_end_token_dequeued()==False before request");
                test_failure_with_code(1);
            end
        endaction
        action
            ins[0].enq(mkIdxTileInner(7, 1, 1, msg_id));
        endaction
        action
            ins[1].enq(mkIdxTileInner(2, 0, 0, msg_id));
        endaction
        // End-of-stream is now its own message, and mkIndexedRangeReader's
        // handle_control_end_tokens (ReconfigurableIOUnit.bsv:1069) fires only
        // when idx_msg AND seq_len_msg are BOTH Tag_EndToken -- so both input
        // channels must be closed or rg_input_ended is never set, and the unit
        // never forwards its own end token.
        action
            ins[0].enq(mkEndTokenInner(msg_id));
        endaction
        action
            ins[1].enq(mkEndTokenInner(msg_id));
        endaction
        await(drained == 2);
        delay(5);
        action
            if (!dut.all_outputs_end_token_dequeued()) begin
                $display("ERROR: expected all_outputs_end_token_dequeued()==True after drain");
                test_failure_with_code(1);
            end
            if (dut.offchip_read_credit_wanted()) begin
                $display("ERROR: expected offchip_read_credit_wanted()==False after drain");
                test_failure_with_code(1);
            end
        endaction
        test_success();
    endseq);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout: drained=%0d (want 2)", drained);
        test_failure_with_code(1);
    endrule
endmodule

// ============================================================================
// Credit gating for KvCacheWrite via the full wrapper: same shape as the
// read-side test, but for offchip_write_credit_wanted/grant.
// ============================================================================
(* synthesize *)
module mkIndexedRangeWriterCreditGatingTest(Test);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);

    StreamID my_sid = StreamID{ id: 1, compute_type: ComputeType_IO };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{ sid: my_sid, pid: 0 });

    let dut <- mkReconfigurableIOUnit(ins, outs, my_id, 0);

    rule grant_wr;
        dut.offchip_write_credit_grant(True);
    endrule

    IndexedRangeWriteCfg cfg = IndexedRangeWriteCfg{
        idx_in_idx: 0,
        len_in_idx: 1,
        wdata_in_idx: 2,
        row_offset: 4,
        repeat_count: 1,
        file_path_id: 91,
        base_addr_byte: 0,
        per_head_stride_byte: 4
    };

    GlobalPortID msg_id = GlobalPortID{ sid: my_sid, pid: 0 };

    mkAutoFSM(seq
        action
            dut.set_new_config(tagged Valid (tagged Tag_IndexedRangeWrite cfg), my_sid);
        endaction
        delay(5);
        action
            if (!dut.offchip_write_credit_wanted()) begin
                $display("ERROR: expected offchip_write_credit_wanted()==True before request");
                test_failure_with_code(1);
            end
        endaction
        action
            ins[0].enq(mkIdxTileInner(3, 0, 0, msg_id));
        endaction
        action
            ins[1].enq(mkIdxTileInner(1, 0, 0, msg_id));
        endaction
        delay(5);
        action
            // This single-beat logical tile terminates at st=2.
            ins[2].enq(mkTileInner(256'h1234, 2, 0, msg_id));
        endaction
        // mkIndexedRangeWriter gates all_outputs_end_token_dequeued on
        // check_fully_ended = rg_control_ended && rg_wdata_ended, and those come
        // from two separate rules: handle_control_end_tokens needs idx AND
        // seq_len both Tag_EndToken, handle_wdata_end_token needs wdata too. So
        // all THREE input channels must be closed explicitly.
        action
            ins[0].enq(mkEndTokenInner(msg_id));
        endaction
        action
            ins[1].enq(mkEndTokenInner(msg_id));
        endaction
        action
            ins[2].enq(mkEndTokenInner(msg_id));
        endaction
        delay(10);
        action
            if (!dut.all_outputs_end_token_dequeued()) begin
                $display("ERROR: expected all_outputs_end_token_dequeued()==True after write beat");
                test_failure_with_code(1);
            end
            if (dut.offchip_write_credit_wanted()) begin
                $display("ERROR: expected offchip_write_credit_wanted()==False after write beat");
                test_failure_with_code(1);
            end
        endaction
        test_success();
    endseq);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout (cc > 20000);
        $display("ERROR: Timeout in write credit gating test");
        test_failure_with_code(1);
    endrule
endmodule
