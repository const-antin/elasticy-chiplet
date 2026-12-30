package PMUMultiHopDepth4SpillTest;

// ============================================================================
// mkPMUMultiHopDepth4SpillTest -- 5-PMU 4-Hop Neighbor Spill & >512-Page Refill
//
// Compile with: -D PMU_BFS_DEPTH=4
//
// Geometry: 5 PMUs on row y = 0:
//   (0,0) [Hop 4] <-> (1,0) [Hop 3] <-> (2,0) [Hop 2] <-> (3,0) [Hop 1] <-> (4,0) [Hot Spiller]
//
// Each PMU owns SETS = 128 on-chip SRAM pages * 8 frames = 1,024 tiles.
// Default workload spills 4,608 tiles (576 pages!) into one rank-2 chunk on
// hot PMU (4,0) before emitting the chunk token:
//   - Exceeds 3-PMU (BFS_DEPTH=2) capacity (3,072 tiles), forcing >= 1,536 tiles
//     onto Hop 3 (1,0) and Hop 4 (0,0) with ZERO off-chip reads or writes.
//   - Exceeds the 512-entry (4,096-tile) client Active Link-TLB (576 > 512),
//     exercising seamless Donor BankPageFooter Link-TLB refill across 4 hops!
//   - Optional +tiles3584 tests 448 pages (3,584 tiles, 3-4 hops, <= 512 TLB).
//   - Optional +repeat2 replays the 576-page chain twice (9,216 output tiles).
// ============================================================================

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Connectable::*;
import GetPut::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import ReconfigurableMemoryUnit::*;
import NeighborInterconnect::*;

(* synthesize *)
module mkPMUMultiHopDepth4SpillTest(Empty);
    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);

    // 5 PMUs at coordinates (0,0), (1,0), (2,0), (3,0), (4,0)
    Vector#(5, Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits))) in_p  <- replicateM(replicateM(mkUGSizedFIFOF(8192)));
    Vector#(5, Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits))) out_p <- replicateM(replicateM(mkBypassFIFOF));
    Vector#(5, Reg#(Maybe#(GlobalPortID))) id_p <- replicateM(mkReg(tagged Invalid));

    // Direction bitmask: bit 2 = W (-x), bit 3 = E (+x)
    function Vector#(4, Bool) dirFlagsForX(Integer x);
        Bit#(4) m = 0;
        if (x > 0) m[2] = 1'b1; // W neighbor exists
        if (x < 4) m[3] = 1'b1; // E neighbor exists
        return unpack(m);
    endfunction

    let pmu0 <- mkMemoryUnit(in_p[0], out_p[0], id_p[0], 0, 0, 0, dirFlagsForX(0));
    let pmu1 <- mkMemoryUnit(in_p[1], out_p[1], id_p[1], 1, 0, 0, dirFlagsForX(1));
    let pmu2 <- mkMemoryUnit(in_p[2], out_p[2], id_p[2], 2, 0, 0, dirFlagsForX(2));
    let pmu3 <- mkMemoryUnit(in_p[3], out_p[3], id_p[3], 3, 0, 0, dirFlagsForX(3));
    let pmu4 <- mkMemoryUnit(in_p[4], out_p[4], id_p[4], 4, 0, 0, dirFlagsForX(4));

    Vector#(5, MemoryUnit) pmus = cons(pmu0, cons(pmu1, cons(pmu2, cons(pmu3, cons(pmu4, nil)))));

    // Connect W(2) of pmu[i+1] <-> E(3) of pmu[i] across all 6 spill control channels
    for (Integer i = 0; i < 4; i = i + 1) begin
        mkConnection(pmus[i+1].pmu_out_req_space[2], pmus[i].pmu_in_req_space[3]);
        mkConnection(pmus[i].pmu_out_req_space[3],   pmus[i+1].pmu_in_req_space[2]);
        mkConnection(pmus[i+1].pmu_out_rsp_space[2], pmus[i].pmu_in_rsp_space[3]);
        mkConnection(pmus[i].pmu_out_rsp_space[3],   pmus[i+1].pmu_in_rsp_space[2]);
        mkConnection(pmus[i+1].pmu_out_dealloc[2],   pmus[i].pmu_in_dealloc[3]);
        mkConnection(pmus[i].pmu_out_dealloc[3],     pmus[i+1].pmu_in_dealloc[2]);
        mkConnection(pmus[i+1].pmu_out_upd[2],       pmus[i].pmu_in_upd[3]);
        mkConnection(pmus[i].pmu_out_upd[3],         pmus[i+1].pmu_in_upd[2]);
        mkConnection(pmus[i+1].pmu_out_req_data[2],  pmus[i].pmu_in_req_data[3]);
        mkConnection(pmus[i].pmu_out_req_data[3],    pmus[i+1].pmu_in_req_data[2]);
        mkConnection(pmus[i+1].pmu_out_accum_ack[2], pmus[i].pmu_in_accum_ack[3]);
        mkConnection(pmus[i].pmu_out_accum_ack[3],   pmus[i+1].pmu_in_accum_ack[2]);
    end

    // 5x1 NeighborMesh crossbar NoC for PMUNocBits payloads & load replies
    NeighborMeshIfc#(5, 1) mesh <- mkNeighborMesh;
    Vector#(5, FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(16));

    // Per-hop telemetry indexed by Manhattan hop distance from hot PMU (4,0):
    // hop 1 = (3,0), hop 2 = (2,0), hop 3 = (1,0), hop 4 = (0,0)
    Vector#(5, Reg#(UInt#(32))) hop_stores      <- replicateM(mkReg(0));
    Vector#(5, Reg#(UInt#(32))) hop_loads       <- replicateM(mkReg(0));
    Reg#(UInt#(32))             footer_pref_rsp <- mkReg(0);
    Reg#(UInt#(32))             offchip_rd_used <- mkReg(0);
    Reg#(UInt#(32))             offchip_wr_used <- mkReg(0);

    for (Integer i = 0; i < 5; i = i + 1) begin
        mkConnection(toGet(noc_dst[i]), pmus[i].pmu_noc_in);

        rule inject_to_mesh;
            let b <- pmus[i].pmu_noc_out.get();
            PMUNocMsg m = unpack(b);
            if (i == 4 && !m.is_load && m.operation == NocData) begin
                UInt#(32) tx = zeroExtend(m.hdr.target_x);
                if (tx < 4) begin
                    UInt#(32) hop = 4 - tx;
                    hop_stores[hop] <= hop_stores[hop] + 1;
                end
            end
            mesh.inject[0][i].put(b);
        endrule

        rule eject_from_mesh;
            let b <- mesh.eject[0][i].get();
            PMUNocMsg m = unpack(b);
            if (i == 4 && m.is_load) begin
                if (m.operation == NocClose) begin
                    footer_pref_rsp <= footer_pref_rsp + 1;
                end else begin
                    UInt#(32) ox = zeroExtend(m.hdr.origin_x);
                    if (ox < 4) begin
                        UInt#(32) hop = 4 - ox;
                        hop_loads[hop] <= hop_loads[hop] + 1;
                    end
                end
            end
            noc_dst[i].enq(b);
        endrule
    end

    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    // Off-chip credits are monitored and strictly asserted ZERO across all 5 PMUs!
    (* no_implicit_conditions, fire_when_enabled *)
    rule monitor_offchip_credits;
        UInt#(32) rd_inc = 0;
        UInt#(32) wr_inc = 0;
        for (Integer i = 0; i < 5; i = i + 1) begin
            pmus[i].offchip_read_credit_grant(False);
            pmus[i].offchip_write_credit_grant(False);
            if (pmus[i].offchip_read_credit_wanted())  rd_inc = rd_inc + 1;
            if (pmus[i].offchip_write_credit_wanted()) wr_inc = wr_inc + 1;
        end
        offchip_rd_used <= offchip_rd_used + rd_inc;
        offchip_wr_used <= offchip_wr_used + wr_inc;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    Reg#(Bool)     use_repeat2    <- mkReg(False);
    Reg#(UInt#(32)) count         <- mkReg(4608);
    Reg#(UInt#(32)) total_expect  <- mkReg(4608);
    Reg#(UInt#(32)) sent          <- mkReg(0);
    Reg#(UInt#(32)) received      <- mkReg(0);
    Reg#(Bool)      saw_end       <- mkReg(False);

    Reg#(UInt#(32)) write_first_cc <- mkReg(0);
    Reg#(UInt#(32)) write_last_cc  <- mkReg(0);
    Reg#(UInt#(32)) read_first_cc  <- mkReg(0);
    Reg#(UInt#(32)) read_last_cc   <- mkReg(0);
    Reg#(UInt#(32)) prev_out_cc    <- mkReg(0);
    Reg#(UInt#(32)) gaps_gt1       <- mkReg(0);

    // Loop hot PMU token_out (port 0) back into token_in (port 1) for single-pass;
    // when use_repeat2 is set, internal repeat replays internally so drain reference.
    rule loop_or_drain_hot_token;
        let tok = out_p[4][0].first();
        out_p[4][0].deq();
        if (!use_repeat2) begin
            in_p[4][1].enq(tok);
        end
    endrule

    // Drain unused outputs on donor PMUs 0..3
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule drain_donor_tok;  out_p[i][0].deq(); endrule
        rule drain_donor_data; out_p[i][1].deq(); endrule
    end

    rule drain_hot_data;
        ChannelMessage cm = unpack(out_p[4][1].first());
        out_p[4][1].deq();
        if (cm.body matches tagged Tag_Data {.inner, .st, .*}
            &&& inner matches tagged Tag_Tile .t) begin
            UInt#(32) idx_in_pass = received % count;
            Tile expected_t = extend(pack(idx_in_pass ^ 32'hA5A5_0000));
            StopToken expected_st =
                (idx_in_pass + 1 == count)
                    ? (use_repeat2 ? ((received + 1 == total_expect) ? 3 : 2) : 2)
                    : ((idx_in_pass % 16 == 15) ? 1 : 0);
            if (received >= total_expect || t != expected_t || st != expected_st) begin
                $display("FAIL MULTIHOP_DEPTH4_SPILL output=%0d idx=%0d: got_t=%h got_st=%0d exp_t=%h exp_st=%0d",
                         received, idx_in_pass, t, st, expected_t, expected_st);
                $finish(1);
            end
            if (received == 0) begin
                read_first_cc <= cycle_ctr;
            end else if (cycle_ctr - prev_out_cc > 1) begin
                gaps_gt1 <= gaps_gt1 + 1;
            end
            prev_out_cc  <= cycle_ctr;
            read_last_cc <= cycle_ctr;
            received     <= received + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (saw_end || received != total_expect) begin
                $display("FAIL MULTIHOP_DEPTH4_SPILL premature/duplicate EndToken at received=%0d expected=%0d",
                         received, total_expect);
                $finish(1);
            end
            saw_end <= True;
        end else begin
            $display("FAIL MULTIHOP_DEPTH4_SPILL unexpected output message tag");
            $finish(1);
        end
    endrule

    rule watchdog (cycle_ctr == 250000);
        $display("FAIL MULTIHOP_DEPTH4_SPILL timeout at cc=%0d: sent=%0d received=%0d/%0d hop_stores=[%0d,%0d,%0d,%0d] hop_loads=[%0d,%0d,%0d,%0d] oc_rd=%0d oc_wr=%0d",
                 cycle_ctr, sent, received, total_expect,
                 hop_stores[1], hop_stores[2], hop_stores[3], hop_stores[4],
                 hop_loads[1], hop_loads[2], hop_loads[3], hop_loads[4],
                 offchip_rd_used, offchip_wr_used);
        $finish(1);
    endrule

    function ReconfigurableMemoryUnitConfig mkSourceCfg(UInt#(16) hint, Bool rep2);
        return tagged Tag_Bufferize BufferizeConfig {
            size_hint: hint,
            passthrough: False,
            rank: 2,
            data_input_idx: 0,
            token_input_idx: 1,
            token_output_idx: 0,
            data_output_idx: 1,
            storage_limit: 4,
            evict_priority: tagged Valid 4,
            accum_rank: tagged Invalid,
            repeat_cfg: RepeatConfig {
                count: rep2 ? 2 : 0,
                rank: 2,
                promotes: rep2
            },
            parallel: tagged Invalid,
            accum_reduces_t_st_level: False,
            token_promotes_t_st_level: False
        };
    endfunction

    ReconfigurableMemoryUnitConfig donor_cfg = tagged Tag_Bufferize BufferizeConfig {
        size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 16,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    mkAutoFSM(seq
        action
            if (valueOf(BFS_DEPTH) < 4) begin
                $fatal(1, "FAIL MULTIHOP_DEPTH4_SPILL requires -D PMU_BFS_DEPTH=4 (compiled BFS_DEPTH=%0d)",
                       valueOf(BFS_DEPTH));
            end
            let t3584 <- $test$plusargs("tiles3584");
            let rep2  <- $test$plusargs("repeat2");
            UInt#(32) n_tiles = t3584 ? 3584 : 4608;
            count        <= n_tiles;
            use_repeat2  <= rep2;
            total_expect <= rep2 ? (n_tiles * 2) : n_tiles;
            $display("MULTIHOP_DEPTH4_SPILL_START bfs_depth=%0d tiles=%0d pages=%0d repeat2=%0d",
                     valueOf(BFS_DEPTH), n_tiles, n_tiles >> 3, rep2);
        endaction

        action
            for (Integer i = 0; i < 4; i = i + 1) begin
                id_p[i] <= tagged Valid gid;
                pmus[i].set_new_config(tagged Valid donor_cfg);
            end
            id_p[4] <= tagged Valid gid;
            pmus[4].set_new_config(tagged Valid mkSourceCfg(truncate(count), use_repeat2));
        endaction

        while (sent < count) action
            if (sent == 0) write_first_cc <= cycle_ctr;
            write_last_cc <= cycle_ctr;
            UInt#(32) idx = sent;
            StopToken st = (idx + 1 == count) ? 2 : ((idx % 16 == 15) ? 1 : 0);
            Tile t = extend(pack(idx ^ 32'hA5A5_0000));
            in_p[4][0].enq(pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0),
                id: gid
            }));
            sent <= sent + 1;
        endaction

        in_p[4][0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));

        await(saw_end);
        repeat (200) noAction;

        action
            if (offchip_rd_used != 0 || offchip_wr_used != 0) begin
                $fatal(1, "FAIL MULTIHOP_DEPTH4_SPILL used offchip: rd_wanted=%0d wr_wanted=%0d",
                       offchip_rd_used, offchip_wr_used);
            end
            if (hop_stores[3] == 0 || hop_loads[3] == 0) begin
                $fatal(1, "FAIL MULTIHOP_DEPTH4_SPILL did not spill/read Hop 3 (1,0): stores=%0d loads=%0d",
                       hop_stores[3], hop_loads[3]);
            end
            if (count > 4096 && (hop_stores[4] == 0 || hop_loads[4] == 0)) begin
                $fatal(1, "FAIL MULTIHOP_DEPTH4_SPILL did not spill/read Hop 4 (0,0) for %0d tiles: stores=%0d loads=%0d",
                       count, hop_stores[4], hop_loads[4]);
            end
            UInt#(32) wr_span = (write_last_cc >= write_first_cc) ? (write_last_cc - write_first_cc + 1) : 1;
            UInt#(32) rd_span = (read_last_cc  >= read_first_cc)  ? (read_last_cc  - read_first_cc  + 1) : 1;
            $display("MULTIHOP_DEPTH4_SPILL_HOPS hop1_st=%0d hop2_st=%0d hop3_st=%0d hop4_st=%0d hop1_ld=%0d hop2_ld=%0d hop3_ld=%0d hop4_ld=%0d footer_pref=%0d",
                     hop_stores[1], hop_stores[2], hop_stores[3], hop_stores[4],
                     hop_loads[1], hop_loads[2], hop_loads[3], hop_loads[4], footer_pref_rsp);
            $display("PASS MULTIHOP_DEPTH4_SPILL tiles=%0d drained=%0d wr_cycles=%0d rd_cycles=%0d gaps_gt1=%0d total_cycles=%0d",
                     count, received, wr_span, rd_span, gaps_gt1, cycle_ctr);
            $finish(0);
        endaction
    endseq);
endmodule

endpackage
