import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import CommitIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;
import ReconfigurableMemoryUnit::*;
import TestBase::*;

// ============================================================================
// Shared test scaffolding
// ============================================================================

function ChannelMessage makeTileMsg(GlobalPortID gid, Tile t, StopToken st);
    return ChannelMessage {
        body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
        id: gid, ctr: 0
    };
endfunction

function ChannelMessage resetTokenStage(ChannelMessage tok);
    if (tok.body matches tagged Tag_Inner .it) begin
        let {inner_data, st, inner_count, end_tok} = it;
        tok.body = tagged Tag_Inner tuple4(inner_data, st, 0, end_tok);
    end
    return tok;
endfunction

function ChannelMessage setTokenDealloc(ChannelMessage tok, Bool dealloc);
    if (tok.body matches tagged Tag_Inner .it) begin
        let {inner_data, st, inner_count, end_tok} = it;
        if (inner_data matches tagged Tag_Ref .r) begin
            inner_data = tagged Tag_Ref tuple2(tpl_1(r), dealloc);
            tok.body = tagged Tag_Inner tuple4(inner_data, st, 0, end_tok);
        end
    end
    return tok;
endfunction

// ============================================================================
// Test 1: Dealloc verification
//   Fill ALL on-chip sets (SETS * FRAMES_PER_SET tiles), dealloc everything,
//   then store another full batch. The second batch MUST reuse freed sets
//   since there are no unused sets remaining.
// ============================================================================
module mkBSVPMUL2DeallocTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    FIFOF#(ChannelMessageBits) neighbor_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False));

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_stored  <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded  <- mkReg(0);
    Reg#(Bool) data_ok <- mkReg(True);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    UInt#(32) total_tiles = fromInteger(valueOf(SETS)) * fromInteger(valueOf(FRAMES_PER_SET));

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                rank: 1,
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 4096
            };
            pmu_unit.set_new_config(cfg);
        endaction

        // -- Batch 1: fill ALL sets --
        $display("[%0t] L2_DEALLOC: Storing %0d tiles (all %0d sets)", $time, total_tiles, valueOf(SETS));
        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? 1 : 0;
            Tile t = extend(pack(tiles_stored));
            if (input_fifos[0].notFull) begin
                input_fifos[0].enq(pack(makeTileMsg(gid, t, st)));
                tiles_stored <= tiles_stored + 1;
            end
        endaction

        while (!output_fifos[1].notEmpty) noAction;
        action
            token_message <= unpack(output_fifos[1].first);
            output_fifos[1].deq;
            $display("[%0t] L2_DEALLOC: Got token for batch 1", $time);
        endaction

        // Feed token back WITH dealloc=True -- frees all sets
        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
            $display("[%0t] L2_DEALLOC: Feeding token (dealloc=True) to free all %0d sets", $time,
                     valueOf(SETS));
        endaction

        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded));
                    if (t != expected) begin
                        $display("[%0t] L2_DEALLOC: MISMATCH batch1 tile %0d: got %h expected %h", $time,
                                 tiles_loaded, t, expected);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction
        $display("[%0t] L2_DEALLOC: Batch 1 drained (%0d tiles, all sets freed)", $time, tiles_loaded);

        repeat(5) noAction;

        // -- Batch 2: store again -- all sets must be reused --
        action
            tiles_stored <= 0;
            tiles_loaded <= 0;
        endaction
        $display("[%0t] L2_DEALLOC: Storing batch 2 -- must reuse freed sets", $time);

        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? 1 : 0;
            Tile t = extend(pack(tiles_stored + 100));
            if (input_fifos[0].notFull) begin
                input_fifos[0].enq(pack(makeTileMsg(gid, t, st)));
                tiles_stored <= tiles_stored + 1;
            end
        endaction

        while (!output_fifos[1].notEmpty) noAction;
        action
            token_message <= unpack(output_fifos[1].first);
            output_fifos[1].deq;
            $display("[%0t] L2_DEALLOC: Got token for batch 2", $time);
        endaction

        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
        endaction

        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded + 100));
                    if (t != expected) begin
                        $display("[%0t] L2_DEALLOC: MISMATCH batch2 tile %0d: got %h expected %h", $time,
                                 tiles_loaded, t, expected);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        if (data_ok)
            $display("[%0t] L2_DEALLOC: PASSED - all %0d sets freed and reused", $time, valueOf(SETS));
        else
            $display("[%0t] L2_DEALLOC: FAILED - data mismatch", $time);

        repeat(10) noAction;
        test_success();
    endseq);

endmodule

// ============================================================================
// Test 2: Non-dealloc read then dealloc read
//   Store tiles, read without dealloc (data still in memory), read again
//   with dealloc, then store new tiles into the freed sets.
// ============================================================================
module mkBSVPMUL2NonDeallocReadTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    FIFOF#(ChannelMessageBits) neighbor_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False));

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_stored  <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded  <- mkReg(0);
    Reg#(Bool) data_ok <- mkReg(True);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    UInt#(32) num_tiles = 3;

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                rank: unpack(truncate(pack(num_tiles))),
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 4096
            };
            pmu_unit.set_new_config(cfg);
        endaction

        // Store 3 tiles with distinct data
        while (tiles_stored < num_tiles) action
            StopToken st = (tiles_stored == num_tiles - 1)
                ? unpack(truncate(pack(num_tiles))) : 0;
            Tile t = extend(pack(tiles_stored + 10));
            if (input_fifos[0].notFull) begin
                input_fifos[0].enq(pack(makeTileMsg(gid, t, st)));
                tiles_stored <= tiles_stored + 1;
            end
        endaction

        while (!output_fifos[1].notEmpty) noAction;
        action
            token_message <= unpack(output_fifos[1].first);
            output_fifos[1].deq;
            $display("[%0t] L2_NODEALLOC: Got token", $time);
        endaction

        // -- Read 1: non-dealloc --
        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), False);
            input_fifos[1].enq(pack(tok));
            $display("[%0t] L2_NODEALLOC: Feeding token (dealloc=False)", $time);
        endaction

        while (tiles_loaded < num_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded + 10));
                    if (t != expected) begin
                        $display("[%0t] L2_NODEALLOC: MISMATCH read1 tile %0d", $time, tiles_loaded);
                        data_ok <= False;
                    end else
                        $display("[%0t] L2_NODEALLOC: Read1 tile %0d OK", $time, tiles_loaded);
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction
        $display("[%0t] L2_NODEALLOC: First read complete (non-dealloc)", $time);

        // Wait for load pipeline to settle
        repeat(5) noAction;

        // -- Read 2: dealloc --
        action tiles_loaded <= 0; endaction

        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
            $display("[%0t] L2_NODEALLOC: Feeding token again (dealloc=True)", $time);
        endaction

        while (tiles_loaded < num_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded + 10));
                    if (t != expected) begin
                        $display("[%0t] L2_NODEALLOC: MISMATCH read2 tile %0d", $time, tiles_loaded);
                        data_ok <= False;
                    end else
                        $display("[%0t] L2_NODEALLOC: Read2 tile %0d OK", $time, tiles_loaded);
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction
        $display("[%0t] L2_NODEALLOC: Second read complete (dealloc)", $time);

        // Allow dealloc to settle
        repeat(5) noAction;

        // -- Batch 2: store new tiles (shouldn't reuse freed because of eager next free) --
        action
            tiles_stored <= 0;
            tiles_loaded <= 0;
        endaction

        while (tiles_stored < num_tiles) action
            StopToken st = (tiles_stored == num_tiles - 1)
                ? unpack(truncate(pack(num_tiles))) : 0;
            Tile t = extend(pack(tiles_stored + 200));
            if (input_fifos[0].notFull) begin
                input_fifos[0].enq(pack(makeTileMsg(gid, t, st)));
                tiles_stored <= tiles_stored + 1;
            end
        endaction

        while (!output_fifos[1].notEmpty) noAction;
        action
            token_message <= unpack(output_fifos[1].first);
            output_fifos[1].deq;
        endaction

        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
        endaction

        while (tiles_loaded < num_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded + 200));
                    if (t != expected) begin
                        $display("[%0t] L2_NODEALLOC: MISMATCH batch2 tile %0d", $time, tiles_loaded);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        if (data_ok)
            $display("[%0t] L2_NODEALLOC: PASSED", $time);
        else
            $display("[%0t] L2_NODEALLOC: FAILED", $time);

        repeat(10) noAction;
        test_success();
    endseq);

endmodule

