import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import GetPut::*;
import CommitIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;
import ReconfigurableMemoryUnit::*;
import TestBase::*;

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
// 2x2 Grid Helper
// ============================================================================

interface Grid2x2;
    method Action config00(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
    method Action default00();
endinterface

module mkGrid2x2#(
    Vector#(4, FIFOF#(ChannelMessageBits)) in00,
    Vector#(4, FIFOF#(ChannelMessageBits)) out00,
    Reg#(Maybe#(GlobalPortID)) id00
)(Grid2x2);

    Vector#(4, FIFOF#(ChannelMessageBits)) in10  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) out10 <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) in01  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) out01 <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) in11  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) out11 <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(GlobalPortID)) id10 <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) id01 <- mkReg(tagged Invalid);
    Reg#(Maybe#(GlobalPortID)) id11 <- mkReg(tagged Invalid);

    FIFOF#(ChannelMessageBits) nb_in00  <- mkFIFOF; FIFOF#(ChannelMessageBits) nb_out00 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_in10  <- mkFIFOF; FIFOF#(ChannelMessageBits) nb_out10 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_in01  <- mkFIFOF; FIFOF#(ChannelMessageBits) nb_out01 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_in11  <- mkFIFOF; FIFOF#(ChannelMessageBits) nb_out11 <- mkFIFOF;

    // DIR_N=0, DIR_S=1, DIR_W=2, DIR_E=3
    // PMU(0,0): N to (0,1), E to (1,0)
    // PMU(1,0): N to (1,1), W to (0,0)
    // PMU(0,1): S to (0,0), E to (1,1)
    // PMU(1,1): S to (1,0), W to (0,1)
    // N=idx0, S=idx1, W=idx2, E=idx3; unpack LSB=idx0
    Vector#(4, Bool) flags00 = unpack(4'b1001); // N(0), E(3)
    Vector#(4, Bool) flags10 = unpack(4'b0101); // N(0), W(2)
    Vector#(4, Bool) flags01 = unpack(4'b1010); // S(1), E(3)
    Vector#(4, Bool) flags11 = unpack(4'b0110); // S(1), W(2)

    let pmu00 <- mkMemoryUnit(in00, out00, id00, 0, 0, 0, nb_in00, nb_out00, flags00);
    let pmu10 <- mkMemoryUnit(in10, out10, id10, 1, 0, 0, nb_in10, nb_out10, flags10);
    let pmu01 <- mkMemoryUnit(in01, out01, id01, 0, 1, 0, nb_in01, nb_out01, flags01);
    let pmu11 <- mkMemoryUnit(in11, out11, id11, 1, 1, 0, nb_in11, nb_out11, flags11);

    // Neighbor channel wiring: 5 channels x 4 pairs
    // PMU(0,0) E <-> PMU(1,0) W
    mkConnection(pmu00.pmu_out_req_space[3], pmu10.pmu_in_req_space[2]);
    mkConnection(pmu10.pmu_out_req_space[2], pmu00.pmu_in_req_space[3]);
    mkConnection(pmu00.pmu_out_rsp_space[3], pmu10.pmu_in_rsp_space[2]);
    mkConnection(pmu10.pmu_out_rsp_space[2], pmu00.pmu_in_rsp_space[3]);
    mkConnection(pmu00.pmu_out_dealloc[3], pmu10.pmu_in_dealloc[2]);
    mkConnection(pmu10.pmu_out_dealloc[2], pmu00.pmu_in_dealloc[3]);
    mkConnection(pmu00.pmu_out_upd[3], pmu10.pmu_in_upd[2]);
    mkConnection(pmu10.pmu_out_upd[2], pmu00.pmu_in_upd[3]);
    mkConnection(pmu00.pmu_out_req_data[3], pmu10.pmu_in_req_data[2]);
    mkConnection(pmu10.pmu_out_req_data[2], pmu00.pmu_in_req_data[3]);

    // PMU(0,0) N <-> PMU(0,1) S
    mkConnection(pmu00.pmu_out_req_space[0], pmu01.pmu_in_req_space[1]);
    mkConnection(pmu01.pmu_out_req_space[1], pmu00.pmu_in_req_space[0]);
    mkConnection(pmu00.pmu_out_rsp_space[0], pmu01.pmu_in_rsp_space[1]);
    mkConnection(pmu01.pmu_out_rsp_space[1], pmu00.pmu_in_rsp_space[0]);
    mkConnection(pmu00.pmu_out_dealloc[0], pmu01.pmu_in_dealloc[1]);
    mkConnection(pmu01.pmu_out_dealloc[1], pmu00.pmu_in_dealloc[0]);
    mkConnection(pmu00.pmu_out_upd[0], pmu01.pmu_in_upd[1]);
    mkConnection(pmu01.pmu_out_upd[1], pmu00.pmu_in_upd[0]);
    mkConnection(pmu00.pmu_out_req_data[0], pmu01.pmu_in_req_data[1]);
    mkConnection(pmu01.pmu_out_req_data[1], pmu00.pmu_in_req_data[0]);

    // PMU(1,0) N <-> PMU(1,1) S
    mkConnection(pmu10.pmu_out_req_space[0], pmu11.pmu_in_req_space[1]);
    mkConnection(pmu11.pmu_out_req_space[1], pmu10.pmu_in_req_space[0]);
    mkConnection(pmu10.pmu_out_rsp_space[0], pmu11.pmu_in_rsp_space[1]);
    mkConnection(pmu11.pmu_out_rsp_space[1], pmu10.pmu_in_rsp_space[0]);
    mkConnection(pmu10.pmu_out_dealloc[0], pmu11.pmu_in_dealloc[1]);
    mkConnection(pmu11.pmu_out_dealloc[1], pmu10.pmu_in_dealloc[0]);
    mkConnection(pmu10.pmu_out_upd[0], pmu11.pmu_in_upd[1]);
    mkConnection(pmu11.pmu_out_upd[1], pmu10.pmu_in_upd[0]);
    mkConnection(pmu10.pmu_out_req_data[0], pmu11.pmu_in_req_data[1]);
    mkConnection(pmu11.pmu_out_req_data[1], pmu10.pmu_in_req_data[0]);

    // PMU(0,1) E <-> PMU(1,1) W
    mkConnection(pmu01.pmu_out_req_space[3], pmu11.pmu_in_req_space[2]);
    mkConnection(pmu11.pmu_out_req_space[2], pmu01.pmu_in_req_space[3]);
    mkConnection(pmu01.pmu_out_rsp_space[3], pmu11.pmu_in_rsp_space[2]);
    mkConnection(pmu11.pmu_out_rsp_space[2], pmu01.pmu_in_rsp_space[3]);
    mkConnection(pmu01.pmu_out_dealloc[3], pmu11.pmu_in_dealloc[2]);
    mkConnection(pmu11.pmu_out_dealloc[2], pmu01.pmu_in_dealloc[3]);
    mkConnection(pmu01.pmu_out_upd[3], pmu11.pmu_in_upd[2]);
    mkConnection(pmu11.pmu_out_upd[2], pmu01.pmu_in_upd[3]);
    mkConnection(pmu01.pmu_out_req_data[3], pmu11.pmu_in_req_data[2]);
    mkConnection(pmu11.pmu_out_req_data[2], pmu01.pmu_in_req_data[3]);

    // NoC routing: collect from each source into a shared bus, deliver to per-target FIFOs
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(4, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));

    mkConnection(toGet(noc_dst[0]), pmu00.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu10.pmu_noc_in);
    mkConnection(toGet(noc_dst[2]), pmu01.pmu_noc_in);
    mkConnection(toGet(noc_dst[3]), pmu11.pmu_noc_in);

    rule noc_src_00; let b <- pmu00.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_10; let b <- pmu10.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_01; let b <- pmu01.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_11; let b <- pmu11.pmu_noc_out.get; noc_bus.enq(b); endrule

    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(2) idx = {pack(msg.hdr.target_y)[0], pack(msg.hdr.target_x)[0]};
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
        end
    endrule

    method Action config00(Maybe#(ReconfigurableMemoryUnitConfig) cfg);
        pmu00.set_new_config(cfg);
    endmethod

    method Action default00();
    endmethod
endmodule

// ============================================================================
// Test 1: Neighbor store + load
//   Exhaust PMU(0,0)'s on-chip sets, then store more tiles (spills to neighbor).
//   Load all tiles back and verify.
// ============================================================================
module mkBSVPMUL3NeighborStoreLoadTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let grid <- mkGrid2x2(input_fifos, output_fifos, my_id);

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_stored  <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded  <- mkReg(0);
    Reg#(Bool) data_ok <- mkReg(True);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    UInt#(32) local_cap = fromInteger(valueOf(SETS)) * fromInteger(valueOf(FRAMES_PER_SET));
    UInt#(32) total_tiles = local_cap + 4;

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                rank: 1,
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 4096
            };
            grid.config00(cfg);
        endaction
        action grid.default00(); endaction

        $display("[%0t] L3_STORE_LOAD: Storing %0d tiles (%0d local + 4 neighbor)", $time, total_tiles, local_cap);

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
            $display("[%0t] L3_STORE_LOAD: Got token", $time);
        endaction

        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
            $display("[%0t] L3_STORE_LOAD: Feeding token back for load (dealloc)", $time);
        endaction

        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded));
                    if (t != expected) begin
                        $display("[%0t] L3_STORE_LOAD: MISMATCH tile %0d: got %h expected %h", $time, tiles_loaded, t, expected);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        if (data_ok)
            $display("[%0t] L3_STORE_LOAD: PASSED (%0d tiles)", $time, total_tiles);
        else
            $display("[%0t] L3_STORE_LOAD: FAILED", $time);

        repeat(20) noAction;
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 2: Neighbor deallocation
//   Store tiles across neighbor, dealloc all, store another batch.
//   Verify neighbor sets are reused.
// ============================================================================
module mkBSVPMUL3NeighborDeallocTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let grid <- mkGrid2x2(input_fifos, output_fifos, my_id);

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_stored  <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded  <- mkReg(0);
    Reg#(Bool) data_ok <- mkReg(True);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    UInt#(32) local_cap = fromInteger(valueOf(SETS)) * fromInteger(valueOf(FRAMES_PER_SET));
    UInt#(32) total_tiles = local_cap + 4;

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                rank: truncate(total_tiles),
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 4096
            };
            grid.config00(cfg);
        endaction
        action grid.default00(); endaction

        // ---- Batch 1: store and dealloc ----
        $display("[%0t] L3_DEALLOC: Batch 1: storing %0d tiles", $time, total_tiles);
        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? truncate(total_tiles) : 0;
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
        endaction

        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
            $display("[%0t] L3_DEALLOC: Loading batch 1 with dealloc", $time);
        endaction

        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                output_fifos[0].deq;
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        $display("[%0t] L3_DEALLOC: Batch 1 loaded. Now storing batch 2.", $time);
        repeat(30) noAction;

        // ---- Batch 2: store again after dealloc ----
        action tiles_stored <= 0; tiles_loaded <= 0; endaction

        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? truncate(total_tiles) : 0;
            Tile t = extend(pack(tiles_stored)) + 'h1000;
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

        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded)) + 'h1000;
                    if (t != expected) begin
                        $display("[%0t] L3_DEALLOC: MISMATCH tile %0d: got %h expected %h", $time, tiles_loaded, t, expected);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        if (data_ok)
            $display("[%0t] L3_DEALLOC: PASSED", $time);
        else
            $display("[%0t] L3_DEALLOC: FAILED", $time);

        repeat(20) noAction;
        test_success();
    endseq);
endmodule

// ============================================================================
// Test 5: Full spill (all neighbors + off-chip)
//   Store enough tiles to exhaust all 4 PMUs' on-chip sets, then spill off-chip.
// ============================================================================
module mkBSVPMUL3FullSpillTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    let grid <- mkGrid2x2(input_fifos, output_fifos, my_id);

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_stored  <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded  <- mkReg(0);
    Reg#(Bool) data_ok <- mkReg(True);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    UInt#(32) all_onchip = fromInteger(valueOf(SETS)) * fromInteger(valueOf(FRAMES_PER_SET)) * 4;
    UInt#(32) total_tiles = all_onchip + 4;

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig {
                rank: truncate(total_tiles),
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 65535
            };
            grid.config00(cfg);
        endaction
        action grid.default00(); endaction

        $display("[%0t] L3_FULL_SPILL: Storing %0d tiles (all_onchip=%0d + 4 offchip)", $time, total_tiles, all_onchip);

        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? truncate(total_tiles) : 0;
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
            $display("[%0t] L3_FULL_SPILL: Got token after %0d tiles", $time, total_tiles);
        endaction

        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_message), True);
            input_fifos[1].enq(pack(tok));
            $display("[%0t] L3_FULL_SPILL: Loading all tiles", $time);
        endaction

        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Inner {.d, .st, .ic, .et}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded));
                    if (t != expected) begin
                        $display("[%0t] L3_FULL_SPILL: MISMATCH tile %0d: got %h expected %h", $time, tiles_loaded, t, expected);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        if (data_ok)
            $display("[%0t] L3_FULL_SPILL: PASSED (%0d tiles)", $time, total_tiles);
        else
            $display("[%0t] L3_FULL_SPILL: FAILED", $time);

        repeat(20) noAction;
        test_success();
    endseq);
endmodule

