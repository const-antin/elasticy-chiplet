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
// Tests for the KvCacheRead / KvCacheWrite IOUnit sub-units (Task 9).
//
// mkKvCacheReadRaggedBurstTest / mkKvCacheReadMultiTileBurstTest exercise
// mkKvCacheRead standalone (manual datain/accept rule pairs against
// FIFOF#(ChannelMessageBits), matching test/SCU/Operators/DeparallelizeTest.bsv's
// pattern -- mkConnection(FIFOF#(ChannelMessage), RecvCommit#(ChannelMessageBits))
// has no matching Connectable instance in this bsc version).
//
// mkKvCacheWriteRepeatCountTest exercises mkKvCacheWrite standalone the same way.
//
// mkKvCacheReadCreditGatingTest / mkKvCacheWriteCreditGatingTest exercise the
// full mkReconfigurableIOUnit wrapper, since offchip_read/write_credit_wanted
// only exist on that top-level interface.
// ============================================================================

function ChannelMessageBits mkScalarInner(UInt#(32) v, StopToken st, EndToken et, TileSt tst, GlobalPortID gpid);
    Scalar s = unpack(truncate(pack(v)));
    return pack(ChannelMessage{
        body: tagged Tag_Inner tuple4(tagged Tag_Scalar s, st, et, tst),
        id: gpid
    });
endfunction

function ChannelMessageBits mkTileInner(Bit#(256) pattern, StopToken st, EndToken et, TileSt tst, GlobalPortID gpid);
    return pack(ChannelMessage{
        body: tagged Tag_Inner tuple4(tagged Tag_Tile pattern, st, et, tst),
        id: gpid
    });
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
module mkKvCacheReadRaggedBurstTest(Test);
    let kv_read <- mkKvCacheRead(0);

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

    KVReadCfg cfg = KVReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
        kv_read.set_new_config(tagged Valid (tagged Tag_KVRead cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        didConfig <= True;
    endrule

    Reg#(Bool) didSend <- mkReg(False);
    rule do_send (didConfig && !didSend);
        // idx=2, co-tagged with st=1, et=1, t_st=1 (per brief).
        idxQ.enq(mkScalarInner(2, 1, 1, 1, ?));
        // seq_len=3 (own st/et/t_st unused by KvCacheRead).
        seqQ.enq(mkScalarInner(3, 0, 0, 0, ?));
        didSend <= True;
    endrule

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule check_output (outQ.notEmpty);
        let bits = outQ.first();
        outQ.deq();
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.*, .st, .et, .tst}: begin
                let seen_next = seen + 1;
                $display("[KvCacheReadRaggedBurstTest] tile#%0d st=%0d et=%0d tst=%0d", seen_next, st, et, tst);
                if (seen_next < 3) begin
                    if (st != 1 || et != 0 || tst != 0) begin
                        $display("ERROR: non-final ragged address at tile#%0d: got (st=%0d et=%0d tst=%0d) want (st=1 et=0 tst=0)",
                            seen_next, st, et, tst);
                        test_failure_with_code(1);
                    end
                end else if (seen_next == 3) begin
                    if (st != 3 || et != 1 || tst != 2) begin
                        $display("ERROR: final tile not promoted correctly: got (st=%0d et=%0d tst=%0d) want (st=3 et=1 tst=2)",
                            st, et, tst);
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
module mkKvCacheReadMultiTileBurstTest(Test);
    let kv_read <- mkKvCacheRead(0);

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

    KVReadCfg cfg = KVReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
        kv_read.set_new_config(tagged Valid (tagged Tag_KVRead cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        didConfig <= True;
    endrule

    Reg#(Bool) didSend <- mkReg(False);
    rule do_send (didConfig && !didSend);
        // idx co-tagged st=3, et=1, t_st=2; seq_len=2 -> 2 bursts x 4 tiles = 8 tiles.
        idxQ.enq(mkScalarInner(5, 3, 1, 2, ?));
        seqQ.enq(mkScalarInner(2, 0, 0, 0, ?));
        didSend <= True;
    endrule

    // Expected (st, et, t_st) per tile across 2 bursts of 4 (row-major over a
    // 2x2 grid, dim6 outer / dim7 inner), following dfsim kv_cache.rs +
    // address_readers.rs::emit_dynamic_burst (see mkKvCacheReadRaggedBurstTest's
    // header for the formulas). Base walk st = [0,1,0,2] per burst; lt_stop = 0
    // and every tile is "in the last logical tile" (both active dims are inner),
    // trigger_rank = 0, req = (st 3, et 1, t_st 2).
    //   burst 1 (non-final address): folds (input_st, input_t_st) = (0, 0)
    //     -> st [0,1,0, 2+0-0=2], t_st 0 everywhere, et 0.
    //   burst 2 (final address):     folds (3+1, 2+1) = (4, 3)
    //     -> st [0,1,0, 2+4-0=6], t_st = 0+3-0 = 3 on every tile of the final
    //        logical tile, et = 1 on the very last tile only.
    Vector#(8, StopToken) expSt = replicate(0);
    Vector#(8, EndToken)  expEt = replicate(0);
    Vector#(8, TileSt)    expTst = replicate(0);
    expSt[0] = 0; expSt[1] = 1; expSt[2] = 0; expSt[3] = 2;
    expSt[4] = 0; expSt[5] = 1; expSt[6] = 0; expSt[7] = 6;
    expEt[7] = 1;
    expTst[4] = 3; expTst[5] = 3; expTst[6] = 3; expTst[7] = 3;

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule check_output (outQ.notEmpty);
        let bits = outQ.first();
        outQ.deq();
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.*, .st, .et, .tst}: begin
                $display("[KvCacheReadMultiTileBurstTest] tile#%0d st=%0d et=%0d tst=%0d", seen, st, et, tst);
                if (seen < 8) begin
                    if (st != expSt[seen] || et != expEt[seen] || tst != expTst[seen]) begin
                        $display("ERROR: tile#%0d mismatch: got (st=%0d et=%0d tst=%0d) want (st=%0d et=%0d tst=%0d)",
                            seen, st, et, tst, expSt[seen], expEt[seen], expTst[seen]);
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
module mkKvCacheReadRaggedStopBumpTest(Test);
    let kv_read <- mkKvCacheRead(0);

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

    KVReadCfg cfg = KVReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
        kv_read.set_new_config(tagged Valid (tagged Tag_KVRead cfg), StreamID{ id: 0, compute_type: ComputeType_IO });
        didConfig <= True;
    endrule

    Reg#(Bool) didSend <- mkReg(False);
    rule do_send (didConfig && !didSend);
        // idx=4 tagged st=0, et=1, t_st=0; seq_len=3 -> 3 ragged addresses.
        idxQ.enq(mkScalarInner(4, 0, 1, 0, ?));
        seqQ.enq(mkScalarInner(3, 0, 0, 0, ?));
        didSend <= True;
    endrule

    Reg#(UInt#(32)) seen <- mkReg(0);
    rule check_output (outQ.notEmpty);
        let bits = outQ.first();
        outQ.deq();
        ChannelMessage cm = unpack(bits);
        case (cm.body) matches
            tagged Tag_Inner {.*, .st, .et, .tst}: begin
                let seen_next = seen + 1;
                $display("[KvCacheReadRaggedStopBumpTest] tile#%0d st=%0d et=%0d tst=%0d", seen_next, st, et, tst);
                if (seen_next < 3) begin
                    if (st != 2 || et != 0 || tst != 0) begin
                        $display("ERROR: non-last ragged address #%0d must NOT be bumped: got (st=%0d et=%0d tst=%0d) want (st=2 et=0 tst=0)",
                            seen_next, st, et, tst);
                        test_failure_with_code(1);
                    end
                end else if (seen_next == 3) begin
                    if (st != 3 || et != 1 || tst != 1) begin
                        $display("ERROR: last ragged address must be bumped by one: got (st=%0d et=%0d tst=%0d) want (st=3 et=1 tst=1)",
                            st, et, tst);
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
// KvCacheWrite: repeat_count=2 per-head write beats. One (idx, seq_len)
// request is consumed exactly once (idx_used pulses once for the pair), then
// exactly repeat_count wdata tiles are accepted before have_request resets
// -- observed indirectly via a 3rd wdata tile NOT being accepted until a
// fresh idx/seq_len pair arrives.
// ============================================================================
module mkKvCacheWriteRepeatCountTest(Test);
    let kv_write <- mkKvCacheWrite(0);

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

    KVWriteCfg cfg = KVWriteCfg{
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
            kv_write.set_new_config(tagged Valid (tagged Tag_KVWrite cfg));
        endaction
        delay(5); // let the init rule open the backing file
        action
            idxQ.enq(mkScalarInner(1, 0, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkScalarInner(5, 0, 0, 0, ?));
        endaction
        delay(5);
        checkEq("idx/seq_len accept count after first request", idxAcceptCount, 1);
        action
            wdataQ.enq(mkTileInner(256'h1, 0, 0, 0, ?));
        endaction
        delay(3);
        action
            wdataQ.enq(mkTileInner(256'h2, 0, 0, 0, ?));
        endaction
        delay(3);
        checkEq("wdata accept count after 2 write beats", wdataAcceptCount, 2);
        action
            // Should NOT be accepted: have_request has already reset after
            // repeat_count=2 beats, and no fresh idx/seq_len has arrived.
            wdataQ.enq(mkTileInner(256'h3, 0, 0, 0, ?));
        endaction
        delay(10);
        checkEq("wdata accept count must stay at 2 while no active request", wdataAcceptCount, 2);
        action
            if (!wdataQ.notEmpty) begin
                $display("ERROR: 3rd wdata tile was dequeued despite no active request");
                test_failure_with_code(1);
            end
        endaction
        // Feed a fresh idx/seq_len pair; the pending 3rd wdata tile (plus a
        // 4th, to exercise the new repeat_count=2 window fully) should now
        // be accepted.
        action
            idxQ.enq(mkScalarInner(9, 0, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkScalarInner(1, 0, 0, 0, ?));
        endaction
        delay(5);
        checkEq("idx/seq_len accept count after second request", idxAcceptCount, 2);
        checkEq("wdata accept count after pending 3rd tile consumed", wdataAcceptCount, 3);
        action
            wdataQ.enq(mkTileInner(256'h4, 0, 0, 0, ?));
        endaction
        delay(5);
        checkEq("wdata accept count after 4th tile (2nd beat of 2nd request)", wdataAcceptCount, 4);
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
module mkKvCacheWriteLateRequestEndTokenTest(Test);
    let kv_write <- mkKvCacheWrite(0);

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
    // 0.hex). repeat_count=1: one write beat per request.
    KVWriteCfg cfg = KVWriteCfg{
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
            kv_write.set_new_config(tagged Valid (tagged Tag_KVWrite cfg));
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
            wdataQ.enq(mkTileInner(256'hbeef, 0, 1, 0, ?));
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
            idxQ.enq(mkScalarInner(3, 0, 0, 0, ?));
        endaction
        action
            seqQ.enq(mkScalarInner(1, 0, 0, 0, ?));
        endaction
        delay(10);
        checkEq("the pending end-of-stream tile must be written once the request lands", wdataAcceptCount, 1);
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
module mkKvCacheReadCreditGatingTest(Test);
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

    KVReadCfg cfg = KVReadCfg{
        output_idx: 0,
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
            dut.set_new_config(tagged Valid (tagged Tag_KVRead cfg), my_sid);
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
            ins[0].enq(mkScalarInner(7, 1, 1, 1, msg_id));
        endaction
        action
            ins[1].enq(mkScalarInner(2, 0, 0, 0, msg_id));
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
module mkKvCacheWriteCreditGatingTest(Test);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);

    StreamID my_sid = StreamID{ id: 1, compute_type: ComputeType_IO };
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid GlobalPortID{ sid: my_sid, pid: 0 });

    let dut <- mkReconfigurableIOUnit(ins, outs, my_id, 0);

    rule grant_wr;
        dut.offchip_write_credit_grant(True);
    endrule

    KVWriteCfg cfg = KVWriteCfg{
        idx_in_idx: 0,
        seq_len_in_idx: 1,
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
            dut.set_new_config(tagged Valid (tagged Tag_KVWrite cfg), my_sid);
        endaction
        delay(5);
        action
            if (!dut.offchip_write_credit_wanted()) begin
                $display("ERROR: expected offchip_write_credit_wanted()==True before request");
                test_failure_with_code(1);
            end
        endaction
        action
            ins[0].enq(mkScalarInner(3, 0, 0, 0, msg_id));
        endaction
        action
            ins[1].enq(mkScalarInner(1, 0, 0, 0, msg_id));
        endaction
        delay(5);
        action
            // et=1 on the wdata tile itself triggers KvCacheWrite's end-token-ack.
            ins[2].enq(mkTileInner(256'h1234, 0, 1, 0, msg_id));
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
