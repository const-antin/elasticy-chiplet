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
        body: tagged Tag_Data tuple4(tagged Tag_Tile t, st, 0, 0),
        id: gid
    };
endfunction

function ChannelMessage resetTokenStage(ChannelMessage tok);
    if (tok.body matches tagged Tag_Data .it) begin
        let {inner_data, st, end_tok, t_st} = it;
        tok.body = tagged Tag_Data tuple4(inner_data, st, end_tok, t_st);
    end
    return tok;
endfunction

function ChannelMessage setTokenDealloc(ChannelMessage tok, Bool dealloc);
    if (tok.body matches tagged Tag_Data .it) begin
        let {inner_data, st, end_tok, t_st} = it;
        if (inner_data matches tagged Tag_Ref .r) begin
            inner_data = tagged Tag_Ref tuple2(tpl_1(r), dealloc);
            tok.body = tagged Tag_Data tuple4(inner_data, st, end_tok, t_st);
        end
    end
    return tok;
endfunction

// ============================================================================
// Eviction test: neighbor spill at rank 2, then local store at rank 1
//
// Setup: 2 PMUs connected E<->W only (PMU(0,0) and PMU(1,0)).
//
// Phase 1: PMU(1,0) stores 2*local_cap tiles at rank 2.
//   - First local_cap tiles fill PMU(1,0)'s on-chip (128 sets).
//   - Next local_cap tiles spill entirely to PMU(0,0) (the only neighbor),
//     filling all 128 of PMU(0,0)'s on-chip sets with rank 2 data.
//   - The neighbor eviction chain on PMU(0,0) gets populated with rank 2 entries.
//
// Phase 2: PMU(0,0) stores local_cap tiles at rank 1.
//   - PMU(0,0)'s freelist is empty (all sets used by neighbor data).
//   - First allocation goes off-chip.
//   - start_eviction fires: rank 2 > 1 = rg_rank, evicts rank 2 data off-chip,
//     giving the freed on-chip set to PMU(0,0)'s rank 1 stream.
//   - Load all tiles back and verify data integrity.
// ============================================================================

(* synthesize *)
module mkEvictTest(Test);

    // PMU(0,0) - victim: will store at rank 1, should evict rank 2 neighbor data
    Vector#(4, FIFOF#(ChannelMessageBits)) in00  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) out00 <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) id00 <- mkReg(tagged Invalid);
    FIFOF#(ChannelMessageBits) nb_in00  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out00 <- mkFIFOF;

    // PMU(1,0) - spiller: stores at rank 2, overflows into PMU(0,0)
    Vector#(4, FIFOF#(ChannelMessageBits)) in10  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) out10 <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) id10 <- mkReg(tagged Invalid);
    FIFOF#(ChannelMessageBits) nb_in10  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out10 <- mkFIFOF;

    Vector#(4, Bool) flags00 = unpack(4'b1000); // E(3) only
    Vector#(4, Bool) flags10 = unpack(4'b0100); // W(2) only

    let pmu00 <- mkMemoryUnit(in00, out00, id00, 0, 0, 0, nb_in00, nb_out00, flags00);
    let pmu10 <- mkMemoryUnit(in10, out10, id10, 1, 0, 0, nb_in10, nb_out10, flags10);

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

    // NoC routing between 2 PMUs
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(2, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));

    mkConnection(toGet(noc_dst[0]), pmu00.pmu_noc_in);
    mkConnection(toGet(noc_dst[1]), pmu10.pmu_noc_in);

    rule noc_src_00; let b <- pmu00.pmu_noc_out.get; noc_bus.enq(b); endrule
    rule noc_src_10; let b <- pmu10.pmu_noc_out.get; noc_bus.enq(b); endrule

    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        Bit#(1) idx = pack(msg.hdr.target_x)[0];
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
        end
    endrule

    // Test state
    Reg#(ChannelMessage) token_msg <- mkRegU;
    Reg#(UInt#(32)) tiles_stored <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded <- mkReg(0);
    Reg#(Bool) data_ok <- mkReg(True);

    // Self-terminating watchdog. Eviction wedges are the failure mode this test
    // exists to catch, and a silent hang is much harder to read than a loud one.
    Reg#(UInt#(32)) watchdog <- mkReg(0);
    rule tick;
        watchdog <= watchdog + 1;
        if (watchdog > 3000000) begin
            $display("EVICT: FAILED -- TIMEOUT after %0d cycles (stored=%0d loaded=%0d)",
                     watchdog, tiles_stored, tiles_loaded);
            test_failure();
            $finish(1);
        end
    endrule


    GlobalPortID gid_spiller = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };
    GlobalPortID gid_victim = GlobalPortID {
        sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0
    };

    UInt#(32) local_cap = fromInteger(valueOf(SETS)) * fromInteger(valueOf(FRAMES_PER_SET));
    UInt#(32) total_spill = local_cap * 2;
    UInt#(32) total_victim = local_cap;

    mkAutoFSM(seq
        // ============================================================
        // Phase 1: PMU(1,0) stores at rank 2 -- fills local + neighbor
        // ============================================================
        action
            id10 <= tagged Valid gid_spiller;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                passthrough: False,
                rank: 2,
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 65535,
                evict_priority: tagged Invalid,
                accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: True },
                parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
            };
            let _st <- pmu10.set_new_config(cfg);
        endaction

        $display("[%0t] EVICT: Phase 1 -- storing %0d tiles on PMU(1,0) at rank 2", $time, total_spill);

        while (tiles_stored < total_spill) action
            StopToken st = (tiles_stored == total_spill - 1) ? 2 : 0;
            Tile t = extend(pack(tiles_stored));
            if (in10[0].notFull) begin
                in10[0].enq(pack(makeTileMsg(gid_spiller, t, st)));
                tiles_stored <= tiles_stored + 1;
            end
        endaction

        while (!out10[1].notEmpty) noAction;
        action
            out10[1].deq;
            $display("[%0t] EVICT: PMU(1,0) token received -- data resident, not deallocated", $time);
        endaction

        repeat(30) noAction;

        // ============================================================
        // Phase 2: PMU(0,0) stores at rank 1 -- should trigger eviction
        // ============================================================
        action
            tiles_stored <= 0;
            id00 <= tagged Valid gid_victim;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                passthrough: False,
                rank: 1,
                data_input_idx: 0, token_input_idx: 1,
                token_output_idx: 1, data_output_idx: 0,
                storage_limit: 65535,
                evict_priority: tagged Invalid,
                accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
            };
            let _st <- pmu00.set_new_config(cfg);
        endaction

        $display("[%0t] EVICT: Phase 2 -- storing %0d tiles on PMU(0,0) at rank 1 (should evict rank 2)",
                 $time, total_victim);

        while (tiles_stored < total_victim) action
            StopToken st = (tiles_stored == total_victim - 1) ? 1 : 0;
            Tile t = extend(pack(tiles_stored)) + 'hBEEF;
            if (in00[0].notFull) begin
                in00[0].enq(pack(makeTileMsg(gid_victim, t, st)));
                tiles_stored <= tiles_stored + 1;
            end
        endaction

        while (!out00[1].notEmpty) noAction;
        action
            token_msg <= unpack(out00[1].first);
            out00[1].deq;
            $display("[%0t] EVICT: PMU(0,0) token received -- loading data back", $time);
        endaction

        // Feed token back with dealloc to read all tiles
        action
            ChannelMessage tok = setTokenDealloc(resetTokenStage(token_msg), True);
            in00[1].enq(pack(tok));
        endaction

        while (tiles_loaded < total_victim) action
            if (out00[0].notEmpty) begin
                ChannelMessage msg = unpack(out00[0].first);
                out00[0].deq;
                if (msg.body matches tagged Tag_Data {.d, .st, .et, .*}
                    &&& d matches tagged Tag_Tile .t) begin
                    Tile expected = extend(pack(tiles_loaded)) + 'hBEEF;
                    if (t != expected) begin
                        $display("[%0t] EVICT: MISMATCH tile %0d: got %h expected %h",
                                 $time, tiles_loaded, t, expected);
                        data_ok <= False;
                    end
                end
                tiles_loaded <= tiles_loaded + 1;
            end
        endaction

        // Print stats for both PMUs
        action pmu10.print_stats(); endaction
        action pmu00.print_stats(); endaction

        // The original version $display'd FAILED and then called test_success()
        // unconditionally, so a data mismatch still exited 0 and the test could
        // never gate anything. Make the verdict real.
        action
            if (data_ok && tiles_loaded == total_victim)
                $display("[%0t] EVICT: PASSED -- all %0d tiles verified after eviction",
                         $time, total_victim);
            else begin
                $display("[%0t] EVICT: FAILED -- data_ok=%0d loaded=%0d of %0d",
                         $time, pack(data_ok), tiles_loaded, total_victim);
                test_failure();
                $finish(1);
            end
        endaction

        repeat(20) noAction;
        test_success();
    endseq);

endmodule
