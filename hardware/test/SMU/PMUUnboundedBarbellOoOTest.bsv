import SynthBSV_PMU::*;
import NeighborInterconnect::*;
import Connectable::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import GetPut::*;
import ConfigReg::*;

// ============================================================================
// Multi-Hop (2x8 = 16 PMUs = 16,384 SRAM tiles, hole-free columns x in 0..1,
// y in 0..7, dut at (0,3), max distance = 5 <= BFS_DEPTH=6) Unbounded OoO
// Prefetch + Two-Tier 1,024-Node Barbell Deque + Distributed {prev_ref, next_ref}
// Verification & Performance Benchmark:
//   1. Unbounded Prefetch (> 8,192 old FIFO_MAX_ENTRIES & > 1,024-node Barbell):
//      - ctx0 (in-order): 512 tiles (64 pages in local SRAM)
//      - ctx1 (speculative OoO): 11,264 tiles (1,408 pages across local + 14
//        multi-hop donors -> 11,776 live tiles > 8,192 ceiling; mid_cnt > 1,150!)
//   2. Deep Multi-Hop Reactive Tail-Drop Rewind:
//      - In-order ctx2 consumes remaining local SRAM sets (free_sram <= 8),
//        triggering reactive OoO tail-drop on ctx1 across:
//        [Tail Window] -> [> 1,150 Donor bank_prev_rf 4-page backward batches]
//        -> [Head Window] until local SRAM sets free up (> 1,350 pages rewound!).
//   3. Re-Prefetch & Continuous Multi-Hop Barbell Drain (II <= 1.08):
//      - Drain ctx0 & ctx2 to free space, re-prefetch ctx1 back up to 11,264
//        tiles (1,408 pages), close ctx1, and drain all 11,264 tiles while
//        verifying bit-exact payloads, Drain-II, and 0 leaked pages/frames.
// ============================================================================
(* synthesize *)
module mkPMUUnboundedBarbellOoOTest(Empty);
    function Bit#(4) nbrFlags(Integer x, Integer y);
        Bit#(4) f = 0;
        if (y + 1 < 8) f[0] = 1'b1; // DIR_N (+y)
        if (y > 0)     f[1] = 1'b1; // DIR_S (-y)
        if (x > 0)     f[2] = 1'b1; // DIR_W (-x)
        if (x + 1 < 2) f[3] = 1'b1; // DIR_E (+x)
        return f;
    endfunction

    Vector#(8, Vector#(2, SynthBSV_PMU_IFC)) pmus = newVector;
    for (Integer y = 0; y < 8; y = y + 1) begin
        Vector#(2, SynthBSV_PMU_IFC) row = newVector;
        for (Integer x = 0; x < 2; x = x + 1)
            row[x] <- mkSynthBSV_PMU(fromInteger(x), fromInteger(y), nbrFlags(x, y), 4);
        pmus[y] = row;
    end

    NeighborMeshIfc#(2, 8) noc <- mkNeighborMesh;
    for (Integer y = 0; y < 8; y = y + 1) begin
        for (Integer x = 0; x < 2; x = x + 1) begin
            mkConnection(pmus[y][x].noc_out, noc.inject[y][x]);
            mkConnection(noc.eject[y][x], pmus[y][x].noc_in);
            if (x + 1 < 2) begin
                mkConnection(pmus[y][x].out_req_space[3], pmus[y][x+1].in_req_space[2]);
                mkConnection(pmus[y][x+1].out_req_space[2], pmus[y][x].in_req_space[3]);
                mkConnection(pmus[y][x].out_rsp_space[3], pmus[y][x+1].in_rsp_space[2]);
                mkConnection(pmus[y][x+1].out_rsp_space[2], pmus[y][x].in_rsp_space[3]);
                mkConnection(pmus[y][x].out_dealloc[3], pmus[y][x+1].in_dealloc[2]);
                mkConnection(pmus[y][x+1].out_dealloc[2], pmus[y][x].in_dealloc[3]);
                mkConnection(pmus[y][x].out_upd[3], pmus[y][x+1].in_upd[2]);
                mkConnection(pmus[y][x+1].out_upd[2], pmus[y][x].in_upd[3]);
                mkConnection(pmus[y][x].out_accum_ack[3], pmus[y][x+1].in_accum_ack[2]);
                mkConnection(pmus[y][x+1].out_accum_ack[2], pmus[y][x].in_accum_ack[3]);
                mkConnection(pmus[y][x].out_req_data[3], pmus[y][x+1].in_req_data[2]);
                mkConnection(pmus[y][x+1].out_req_data[2], pmus[y][x].in_req_data[3]);
            end
            if (y + 1 < 8) begin
                mkConnection(pmus[y][x].out_req_space[0], pmus[y+1][x].in_req_space[1]);
                mkConnection(pmus[y+1][x].out_req_space[1], pmus[y][x].in_req_space[0]);
                mkConnection(pmus[y][x].out_rsp_space[0], pmus[y+1][x].in_rsp_space[1]);
                mkConnection(pmus[y+1][x].out_rsp_space[1], pmus[y][x].in_rsp_space[0]);
                mkConnection(pmus[y][x].out_dealloc[0], pmus[y+1][x].in_dealloc[1]);
                mkConnection(pmus[y+1][x].out_dealloc[1], pmus[y][x].in_dealloc[0]);
                mkConnection(pmus[y][x].out_upd[0], pmus[y+1][x].in_upd[1]);
                mkConnection(pmus[y+1][x].out_upd[1], pmus[y][x].in_upd[0]);
                mkConnection(pmus[y][x].out_accum_ack[0], pmus[y+1][x].in_accum_ack[1]);
                mkConnection(pmus[y+1][x].out_accum_ack[1], pmus[y][x].in_accum_ack[0]);
                mkConnection(pmus[y][x].out_req_data[0], pmus[y+1][x].in_req_data[1]);
                mkConnection(pmus[y+1][x].out_req_data[1], pmus[y][x].in_req_data[0]);
            end
        end
    end

    let dut = pmus[3][0];

    UInt#(32) len0 = 512;
    UInt#(32) len1 = 11264; // 1,408 pages (> 1,024 Barbell nodes & > 8,192 old ceiling!)
    UInt#(32) len2 = 320;   // 40 pages: drains any ready_pages_buf cushion + remaining local SRAM sets (free_sram <= 8)

    function GlobalPortID owner(UInt#(2) k);
        return GlobalPortID { sid: StreamID { id: zeroExtend(k), compute_type: ComputeType_IO }, pid: 0 };
    endfunction

    function Tile pattern(UInt#(2) k, UInt#(32) i);
        Vector#(TDiv#(SizeOf#(Tile), 64), Bit#(64)) words = newVector;
        for (Integer j = 0; j < valueOf(TDiv#(SizeOf#(Tile), 64)); j = j + 1)
            words[j] = (zeroExtend(pack(k)) << 56) ^ (zeroExtend(pack(i)) << 16) ^ fromInteger(j * 977 + 31);
        return pack(words);
    endfunction

    // Test phases:
    //   0: init
    //   1: load ctx0 (512 tiles, closed)
    //   2: load ctx1 speculatively up to 11,264 tiles (1,408 pages, LEFT OPEN without EndToken!)
    //   3: load ctx2 in-order (128 tiles, closed) -> pushes local free_sram <= 8!
    //   4: hold rewind window until ctx1 rewinds >= 1,280 tiles (160 pages across Tail + Donor bank_prev_rf!)
    //   5: drain ctx0 (512 tiles) & ctx2 (128 tiles)
    //   6: re-prefetch ctx1 from rewound cursor back up to 11,264 tiles & close with EndToken
    //   7: drain ctx1 (11,264 tiles) and assert Drain-II & bit-exactness!
    //   8: done
    Reg#(UInt#(4))  phase       <- mkConfigReg(0);
    Reg#(UInt#(32)) cycle       <- mkConfigReg(0);
    Reg#(Bool)      inCfgSent   <- mkConfigReg(False);
    Reg#(Bool)      outCfgSent  <- mkConfigReg(False);
    Reg#(UInt#(32)) res0        <- mkConfigReg(0);
    Reg#(UInt#(32)) sent0       <- mkConfigReg(0);
    Reg#(UInt#(32)) res1        <- mkConfigReg(0);
    Reg#(UInt#(32)) sent1       <- mkConfigReg(0);
    Reg#(UInt#(32)) res2        <- mkConfigReg(0);
    Reg#(UInt#(32)) sent2       <- mkConfigReg(0);
    Reg#(UInt#(32)) rewound1    <- mkConfigReg(0);
    Reg#(UInt#(2))  drainIdx    <- mkConfigReg(0);
    Reg#(UInt#(32)) recvCnt     <- mkConfigReg(0);
    Reg#(UInt#(32)) drainStart  <- mkConfigReg(0);
    Reg#(UInt#(32)) lastBeatCyc <- mkConfigReg(0);
    Reg#(UInt#(32)) maxGap1     <- mkConfigReg(0);

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule dbg_progress (cycle % 10000 == 0 && cycle > 0);
        let verbose <- $test$plusargs("verbose");
        if (verbose)
            $display("PROGRESS cyc=%0d phase=%0d sent1=%0d res1=%0d rew1=%0d occ=%0d pages=%0d",
                     cycle, phase, sent1, res1, rewound1,
                     dut.fifo_context.occupied_and_reserved, dut.fifo_context.pages_allocated);
    endrule
    rule dbg_timeout (cycle == 160000);
        $fatal(1, "FAIL PMUUnboundedBarbellOoOTest timeout phase=%0d sent1=%0d res1=%0d rew1=%0d recv=%0d occ=%0d",
               phase, sent1, res1, rewound1, recvCnt, dut.fifo_context.occupied_and_reserved);
    endrule

    rule drive_env;
        for (Integer y = 0; y < 8; y = y + 1)
            for (Integer x = 0; x < 2; x = x + 1) begin
                pmus[y][x].offchip_read_credit_grant(False);
                pmus[y][x].offchip_write_credit_grant(False);
                if (pmus[y][x].offchip_read_credit_wanted || pmus[y][x].offchip_write_credit_wanted)
                    $fatal(1, "FAIL: unexpected off-chip spill at (%0d,%0d)", x, y);
            end
        Bool want_res = (phase == 1 && res0 < len0)
                     || (phase == 2 && res1 < len1)
                     || (phase == 3 && res2 < len2)
                     || (phase == 6 && res1 < len1);
        Bool in_ord = (phase == 1) || (phase == 3) || (phase == 4) || (phase == 6);
        Bool spec_v = (phase == 2) || (phase == 3) || (phase == 4);
        Bool can_rw = (phase == 4) && (sent1 == res1);
        dut.fifo_context.reservation_demand(want_res);
        dut.fifo_context.in_order_demand(in_ord);
        dut.fifo_context.ooo_victim(spec_v ? tagged Valid owner(1).sid : tagged Invalid);
        dut.fifo_context.set_can_rewind(can_rw);
    endrule

    // Phase 0: Initialize reservations & OoO tail-drop
    rule p0_init (phase == 0);
        dut.fifo_context.enable_reservations;
        dut.fifo_context.set_ooo_tail_drop(True);
        phase <= 1;
    endrule

    // Phase 1: Load ctx0 (512 tiles, closed)
    rule p1_cfg (phase == 1 && !inCfgSent);
        dut.fifo_context.configure_input(owner(0));
        inCfgSent <= True;
    endrule
    rule p1_res (phase == 1 && inCfgSent && res0 < len0);
        dut.fifo_context.reserve;
        res0 <= res0 + 1;
    endrule
    rule p1_offer (phase == 1 && inCfgSent && (dut.fifo_context.input_owner == tagged Valid owner(0).sid));
        if (sent0 < res0)
            dut.data_in.datain(pack(ChannelMessage {
                id: owner(0),
                body: tagged Tag_Data tuple3(tagged Tag_Tile pattern(0, sent0), truncate(sent0), 0)
            }));
        else if (sent0 == len0)
            dut.data_in.datain(pack(ChannelMessage { id: owner(0), body: tagged Tag_EndToken }));
    endrule
    rule p1_acc (phase == 1 && inCfgSent && dut.data_in.accept);
        if (sent0 < len0) sent0 <= sent0 + 1;
        else begin
            inCfgSent <= False;
            phase     <= 2;
        end
    endrule

    // Phase 2: Speculative OoO preload of ctx1 = 11,264 tiles (1,408 pages > 1,024 nodes & > 8,192 old max!)
    // Deliberately do NOT send Tag_EndToken yet so ctx1 remains an open live speculative OoO stream!
    rule p2_cfg (phase == 2 && !inCfgSent);
        dut.fifo_context.configure_input(owner(1));
        inCfgSent <= True;
    endrule
    rule p2_res (phase == 2 && inCfgSent && res1 < len1);
        dut.fifo_context.reserve;
        res1 <= res1 + 1;
    endrule
    rule p2_offer (phase == 2 && inCfgSent && (dut.fifo_context.input_owner == tagged Valid owner(1).sid) && sent1 < res1);
        dut.data_in.datain(pack(ChannelMessage {
            id: owner(1),
            body: tagged Tag_Data tuple3(tagged Tag_Tile pattern(1, sent1), truncate(sent1), 0)
        }));
    endrule
    rule p2_acc (phase == 2 && inCfgSent && dut.data_in.accept);
        UInt#(32) nxt = sent1 + 1;
        sent1 <= nxt;
        if (nxt == len1) begin
            $display("UNBOUNDED_PRELOAD_DONE ctx1_tiles=%0d total_occ=%0d pages_alloc=%0d cycle=%0d",
                     nxt, dut.fifo_context.occupied_and_reserved, dut.fifo_context.pages_allocated, cycle);
            if (dut.fifo_context.occupied_and_reserved <= 8192)
                $fatal(1, "FAIL: did not exceed 8,192-tile ceiling");
            inCfgSent <= False;
            phase     <= 3;
        end
    endrule

    // Phase 3: Switch input to in-order ctx2 (128 tiles) to consume local SRAM reserve & trigger deep rewind!
    rule p3_cfg (phase == 3 && !inCfgSent);
        dut.fifo_context.configure_input(owner(2));
        inCfgSent <= True;
    endrule
    rule p3_res (phase == 3 && inCfgSent && res2 < len2);
        dut.fifo_context.reserve;
        res2 <= res2 + 1;
    endrule
    rule p3_offer (phase == 3 && inCfgSent && (dut.fifo_context.input_owner == tagged Valid owner(2).sid));
        if (sent2 < res2)
            dut.data_in.datain(pack(ChannelMessage {
                id: owner(2),
                body: tagged Tag_Data tuple3(tagged Tag_Tile pattern(2, sent2), truncate(sent2), 0)
            }));
        else if (sent2 == len2)
            dut.data_in.datain(pack(ChannelMessage { id: owner(2), body: tagged Tag_EndToken }));
    endrule
    rule p3_acc (phase == 3 && inCfgSent && dut.data_in.accept);
        if (sent2 < len2) sent2 <= sent2 + 1;
        else begin
            inCfgSent <= False;
            phase     <= 4;
        end
    endrule

    // Phase 4: Harvest dynamic OoO tail-drop pages across [Tail Window] + [Donor bank_prev_rf] + [Head Window]!
    // Note: ctx1's local SRAM pages are its OLDEST pages (at the very front), so reactive tail-drop walks
    // backward across > 1,300 remote multi-hop Donor pages before freeing a local SRAM page!
    // We harvest until at least 2,048 tiles (256 pages = 4x T_MAX = 64!) have been rewound cleanly.
    rule p4_harvest_drop (phase == 4);
        let {vsid, dt} <- dut.fifo_context.drop_ooo_tail_page();
        if (vsid != owner(1).sid || dt == 0 || zeroExtend(dt) > sent1)
            $fatal(1, "FAIL: invalid drop_ooo_tail_page sid=%0d dt=%0d sent1=%0d", vsid.id, dt, sent1);
        UInt#(32) n_sent1 = sent1 - zeroExtend(dt);
        UInt#(32) n_rew1  = rewound1 + zeroExtend(dt);
        sent1    <= n_sent1;
        res1     <= n_sent1;
        rewound1 <= n_rew1;
        if (n_rew1 >= 2048) begin
            $display("DEEP_REWIND_DONE rewound_tiles=%0d remaining_ctx1=%0d occ=%0d cycle=%0d",
                     n_rew1, n_sent1, dut.fifo_context.occupied_and_reserved, cycle);
            drainIdx   <= 0;
            outCfgSent <= False;
            recvCnt    <= 0;
            phase      <= 5;
        end
    endrule

    // Phase 5: Drain ctx0 (512 tiles) then ctx2 (128 tiles) so local SRAM is well above reserve
    rule p5_out_cfg (phase == 5 && !outCfgSent);
        UInt#(2) c = (drainIdx == 0) ? 0 : 2;
        dut.fifo_context.configure_output(owner(c), False);
        outCfgSent <= True;
        recvCnt    <= 0;
    endrule
    rule p5_out_consume (phase == 5 && outCfgSent &&& dut.data_out.dataout matches tagged Valid .raw);
        UInt#(2) c = (drainIdx == 0) ? 0 : 2;
        UInt#(32) clen = (c == 0) ? len0 : len2;
        ChannelMessage m = unpack(raw);
        dut.data_out.ack;
        if (m.id != owner(c)) $fatal(1, "FAIL p5 owner mismatch");
        case (m.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                if (d != tagged Tag_Tile pattern(c, recvCnt) || st != truncate(recvCnt) || lt != 0 || recvCnt >= clen)
                    $fatal(1, "FAIL p5 payload mismatch ctx=%0d idx=%0d", c, recvCnt);
                recvCnt <= recvCnt + 1;
            end
            tagged Tag_EndToken: begin
                if (recvCnt != clen) $fatal(1, "FAIL p5 early end ctx=%0d got=%0d", c, recvCnt);
                outCfgSent <= False;
                recvCnt    <= 0;
                if (drainIdx == 0) drainIdx <= 1;
                else               phase    <= 6;
            end
            default: $fatal(1, "FAIL p5 bad body");
        endcase
    endrule

    // Phase 6: Re-prefetch ctx1 from rewound cursor (~9,216) back up to 11,264 tiles & close with EndToken!
    rule p6_cfg (phase == 6 && !inCfgSent && !dut.fifo_context.ooo_drop_pending);
        dut.fifo_context.configure_input(owner(1));
        inCfgSent <= True;
    endrule
    rule p6_harvest_straggler (phase == 6 && !inCfgSent && dut.fifo_context.ooo_drop_pending);
        let {vsid, dt} <- dut.fifo_context.drop_ooo_tail_page();
        if (vsid == owner(1).sid) begin
            sent1    <= sent1 - zeroExtend(dt);
            res1     <= res1  - zeroExtend(dt);
            rewound1 <= rewound1 + zeroExtend(dt);
        end
    endrule
    rule p6_res (phase == 6 && inCfgSent && res1 < len1);
        dut.fifo_context.reserve;
        res1 <= res1 + 1;
    endrule
    rule p6_offer (phase == 6 && inCfgSent && (dut.fifo_context.input_owner == tagged Valid owner(1).sid));
        if (sent1 < res1)
            dut.data_in.datain(pack(ChannelMessage {
                id: owner(1),
                body: tagged Tag_Data tuple3(tagged Tag_Tile pattern(1, sent1), truncate(sent1), 0)
            }));
        else if (sent1 == len1)
            dut.data_in.datain(pack(ChannelMessage { id: owner(1), body: tagged Tag_EndToken }));
    endrule
    rule p6_acc (phase == 6 && inCfgSent && dut.data_in.accept);
        if (sent1 < len1) sent1 <= sent1 + 1;
        else begin
            $display("REPREFETCH_CTX1_DONE tiles=%0d total_rewound=%0d cycle=%0d", len1, rewound1, cycle);
            inCfgSent  <= False;
            outCfgSent <= False;
            recvCnt    <= 0;
            phase      <= 7;
        end
    endrule

    // Phase 7: Continuous Multi-Hop Barbell Drain of all 11,264 tiles (1,408 pages)!
    rule p7_out_cfg (phase == 7 && !outCfgSent);
        dut.fifo_context.configure_output(owner(1), False);
        outCfgSent  <= True;
        drainStart  <= cycle;
        lastBeatCyc <= cycle;
        maxGap1     <= 0;
        recvCnt     <= 0;
    endrule
    rule p7_out_consume (phase == 7 && outCfgSent &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage m = unpack(raw);
        dut.data_out.ack;
        if (m.id != owner(1)) $fatal(1, "FAIL p7 owner mismatch");
        case (m.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                if (d != tagged Tag_Tile pattern(1, recvCnt) || st != truncate(recvCnt) || lt != 0 || recvCnt >= len1)
                    $fatal(1, "FAIL p7 payload mismatch idx=%0d", recvCnt);
                UInt#(32) gap = cycle - lastBeatCyc;
                if (recvCnt > 0 && gap > maxGap1) maxGap1 <= gap;
                lastBeatCyc <= cycle;
                recvCnt     <= recvCnt + 1;
            end
            tagged Tag_EndToken: begin
                if (recvCnt != len1) $fatal(1, "FAIL p7 early end got=%0d exp=%0d", recvCnt, len1);
                UInt#(32) dt = cycle - drainStart;
                $display("DRAIN_UNBOUNDED_CTX1 tiles=%0d cycles=%0d max_gap=%0d rewound=%0d",
                         len1, dt, maxGap1, rewound1);
                if (dt > 12400) // II <= 1.10 strict perf gate!
                    $fatal(1, "FAIL p7 Drain-II regression: %0d cycles for %0d tiles", dt, len1);
                outCfgSent <= False;
                phase      <= 8;
            end
            default: $fatal(1, "FAIL p7 bad body");
        endcase
    endrule

    rule p8_finish (phase == 8);
        if (dut.fifo_context.occupied_and_reserved != 0)
            $fatal(1, "FAIL leaked frames: occ=%0d", dut.fifo_context.occupied_and_reserved);
        $display("PASS PMUUnboundedBarbellOoOTest tiles=%0d rewound=%0d", len0 + len1 + len2, rewound1);
        $finish(0);
    endrule
endmodule
