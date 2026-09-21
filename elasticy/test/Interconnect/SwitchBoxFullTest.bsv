package SwitchBoxFullTest;

import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;

// =============================================================================
// Comprehensive standalone unit test for mkVCChannelMessageRouter (mkVCRouter4).
// Router under test is placed at (4, 5). All 8 phases run in sequence inside one
// StmtFSM. Each phase snapshots the per-output counters, injects a known input
// pattern, awaits the expected deliveries, and asserts the per-port delta.
//
// Phase 1: 4-direction routing via put_*_a  ->  out_*_0   (VC 0, lane 0)
// Phase 2: four-direction routing on VC 1
// Phase 3: two VCs serialize on the north output
// Phase 4: four same-VC sources serialize without duplication
// Phase 5: ext loopback ext_in[i]         ->  out_ext_i  (gE on e_i)
// Phase 6: ext -> mesh ext_in[0]          ->  out_right_0
// Phase 7: mesh -> ext put_left_a VC 3    ->  out_ext_3  (gE from l3a)
// Phase 8: 4-VC contention north          ->  demand=4 (stats observation)
// =============================================================================

(* synthesize *)
module mkSwitchBoxFullTest(Empty);
    VCRouterIfc#(ChannelMessageBits, 4) r <- mkVCChannelMessageRouter(4, 5);

    Reg#(UInt#(32)) cc     <- mkReg(0);
    Reg#(UInt#(32)) errors <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    rule timeout if (cc > 500);
        $display("FAIL: global timeout at CC %0d, errors=%0d", cc, errors);
        $finish(1);
    endrule

    // ---- Per-output cumulative counters (8 ports) ----
    Reg#(UInt#(32)) cnt_t0 <- mkReg(0);
    Reg#(UInt#(32)) cnt_b0 <- mkReg(0);
    Reg#(UInt#(32)) cnt_l0 <- mkReg(0);
    Reg#(UInt#(32)) cnt_r0 <- mkReg(0);
    Reg#(UInt#(32)) cnt_e0 <- mkReg(0); Reg#(UInt#(32)) cnt_e1 <- mkReg(0);
    Reg#(UInt#(32)) cnt_e2 <- mkReg(0); Reg#(UInt#(32)) cnt_e3 <- mkReg(0);

    // Observe serialization, VC service, and distinct source delivery.
    Reg#(UInt#(32)) t0_last_cc <- mkReg(0);
    Reg#(UInt#(32)) t0_prev_cc <- mkReg(0);
    Reg#(VCID) t0_last_vc <- mkReg(0);
    Reg#(VCID) t0_prev_vc <- mkReg(0);
    Reg#(Bit#(4)) north_sources <- mkReg(0);
    Reg#(Bit#(4)) north_vcs <- mkReg(0);

    // ---- Always-on drains for every output ----
    rule drain_t0;
        let f = r.out_top_0.dataout(); r.out_top_0.ack();
        cnt_t0 <= cnt_t0 + 1;
        t0_prev_cc <= t0_last_cc; t0_last_cc <= cc;
        t0_prev_vc <= t0_last_vc; t0_last_vc <= f.vc;
        north_sources <= north_sources | (1 << f.src_x);
        north_vcs <= north_vcs | (1 << f.vc);
        $display("[CC %0d] OUT_TOP_0    vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_b0;
        let f = r.out_bottom_0.dataout(); r.out_bottom_0.ack(); cnt_b0 <= cnt_b0 + 1;
        $display("[CC %0d] OUT_BOTTOM_0 vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_l0;
        let f = r.out_left_0.dataout(); r.out_left_0.ack(); cnt_l0 <= cnt_l0 + 1;
        $display("[CC %0d] OUT_LEFT_0   vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_r0;
        let f = r.out_right_0.dataout(); r.out_right_0.ack(); cnt_r0 <= cnt_r0 + 1;
        $display("[CC %0d] OUT_RIGHT_0  vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_e0;
        let f = r.out_ext_0.dataout(); r.out_ext_0.ack(); cnt_e0 <= cnt_e0 + 1;
        $display("[CC %0d] OUT_EXT_0    vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_e1;
        let f = r.out_ext_1.dataout(); r.out_ext_1.ack(); cnt_e1 <= cnt_e1 + 1;
        $display("[CC %0d] OUT_EXT_1    vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_e2;
        let f = r.out_ext_2.dataout(); r.out_ext_2.ack(); cnt_e2 <= cnt_e2 + 1;
        $display("[CC %0d] OUT_EXT_2    vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule
    rule drain_e3;
        let f = r.out_ext_3.dataout(); r.out_ext_3.ack(); cnt_e3 <= cnt_e3 + 1;
        $display("[CC %0d] OUT_EXT_3    vc=%0d dst=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule

    // ---- Phase-snapshot regs (capture cumulative counters at start of phase) ----
    Reg#(UInt#(32)) sn_t0 <- mkReg(0);
    Reg#(UInt#(32)) sn_b0 <- mkReg(0);
    Reg#(UInt#(32)) sn_l0 <- mkReg(0);
    Reg#(UInt#(32)) sn_r0 <- mkReg(0);
    Reg#(UInt#(32)) sn_e0 <- mkReg(0); Reg#(UInt#(32)) sn_e1 <- mkReg(0);
    Reg#(UInt#(32)) sn_e2 <- mkReg(0); Reg#(UInt#(32)) sn_e3 <- mkReg(0);

    // ---- Helpers ----
    function VCFlit#(ChannelMessageBits) mk(VCID vc, XLoc sx, YLoc sy, XLoc dx, YLoc dy);
        return VCFlit { vc: vc, source_port: unpack(vc), eject_port: unpack(vc), src_x: sx, src_y: sy, x: dx, y: dy, data: 0 };
    endfunction

    let fsm <- mkAutoFSM(seq
        $display("======================================================");
        $display("[CC %0d] SwitchBox full coverage test (router @ (4,5))", cc);
        $display("======================================================");

        // ================ Phase 1: lane-0 4-direction routing ================
        $display("--- Phase 1: put_*_a VC0 -> out_*_0 (4 directions) ---");
        action
            sn_t0 <= cnt_t0; sn_b0 <= cnt_b0; sn_l0 <= cnt_l0; sn_r0 <= cnt_r0;
        endaction
        action
            r.put_top_a   (mk(0, 4, 4, 4, 7));  // from N, dst S(4,7)
            r.put_bottom_a(mk(0, 4, 6, 4, 3));  // from S, dst N(4,3)
            r.put_left_a  (mk(0, 3, 5, 6, 5));  // from W, dst E(6,5)
            r.put_right_a (mk(0, 5, 5, 2, 5));  // from E, dst W(2,5)
        endaction
        await(cnt_t0 - sn_t0 >= 1 && cnt_b0 - sn_b0 >= 1
              && cnt_l0 - sn_l0 >= 1 && cnt_r0 - sn_r0 >= 1);
        action
            UInt#(32) inc = 0;
            if (cnt_t0 - sn_t0 != 1) begin $display("FAIL P1: top_0 d=%0d", cnt_t0 - sn_t0); inc = inc + 1; end
            if (cnt_b0 - sn_b0 != 1) begin $display("FAIL P1: bot_0 d=%0d", cnt_b0 - sn_b0); inc = inc + 1; end
            if (cnt_l0 - sn_l0 != 1) begin $display("FAIL P1: lt_0  d=%0d", cnt_l0 - sn_l0); inc = inc + 1; end
            if (cnt_r0 - sn_r0 != 1) begin $display("FAIL P1: rt_0  d=%0d", cnt_r0 - sn_r0); inc = inc + 1; end
            errors <= errors + inc;
            $display("[CC %0d] Phase 1 done", cc);
        endaction

        // ================ Phase 2: VC1 ingress ================
        $display("--- Phase 2: put_*_a VC1 -> out_*_0 ---");
        action
            sn_t0 <= cnt_t0; sn_b0 <= cnt_b0; sn_l0 <= cnt_l0; sn_r0 <= cnt_r0;
        endaction
        action
            r.put_top_a   (mk(1, 4, 4, 4, 7));
            r.put_bottom_a(mk(1, 4, 6, 4, 3));
            r.put_left_a  (mk(1, 3, 5, 6, 5));
            r.put_right_a (mk(1, 5, 5, 2, 5));
        endaction
        await(cnt_t0 - sn_t0 >= 1 && cnt_b0 - sn_b0 >= 1
              && cnt_l0 - sn_l0 >= 1 && cnt_r0 - sn_r0 >= 1);
        action
            UInt#(32) inc = 0;
            if (cnt_t0 - sn_t0 != 1) begin $display("FAIL P2: top_0"); inc = inc + 1; end
            if (cnt_b0 - sn_b0 != 1) begin $display("FAIL P2: bot_0"); inc = inc + 1; end
            if (cnt_l0 - sn_l0 != 1) begin $display("FAIL P2: lt_0"); inc = inc + 1; end
            if (cnt_r0 - sn_r0 != 1) begin $display("FAIL P2: rt_0"); inc = inc + 1; end
            errors <= errors + inc;
            $display("[CC %0d] Phase 2 done", cc);
        endaction

        // Two simultaneously available VCs must use separate north cycles.
        $display("--- Phase 3: two-VC single-lane serialization ---");
        action sn_t0 <= cnt_t0; endaction
        action
            r.put_left_a(mk(0, 3, 5, 4, 3));
            r.put_right_a(mk(1, 5, 5, 4, 3));
        endaction
        await(cnt_t0 - sn_t0 >= 2);
        action
            if (cnt_t0 - sn_t0 != 2 || t0_last_cc != t0_prev_cc + 1 ||
                t0_last_vc == t0_prev_vc) begin
                $display("FAIL P3: expected two distinct VCs on consecutive cycles");
                errors <= errors + 1;
            end
            $display("[CC %0d] Phase 3 done", cc);
        endaction

        // Four independent inputs, one VC, one destination, distinct source IDs.
        $display("--- Phase 4: four same-VC sources serialize ---");
        action sn_t0 <= cnt_t0; north_sources <= 0; endaction
        action
            r.put_bottom_a(mk(0, 0, 6, 4, 3));
            r.put_left_a(mk(0, 1, 5, 4, 3));
            r.put_right_a(mk(0, 2, 5, 4, 3));
            r.ext_in[0].enq(mk(0, 3, 5, 4, 3));
        endaction
        await(cnt_t0 - sn_t0 >= 4);
        delay(3);
        action
            if (cnt_t0 - sn_t0 != 4 || north_sources != 4'b1111) begin
                $display("FAIL P4: expected four distinct sources, count=%0d mask=%b", cnt_t0 - sn_t0, north_sources);
                errors <= errors + 1;
            end
            $display("[CC %0d] Phase 4 done", cc);
        endaction

        // ================ Phase 5: ext loopback ================
        // ext_in[2].enq with destination = this tile. Expect appears on out_ext_2.
        $display("--- Phase 5: ext_in[2] loopback (gE on e2 -> out_ext_2) ---");
        action sn_e2 <= cnt_e2; endaction
        action r.ext_in[2].enq(mk(2, 4, 5, 4, 5)); endaction
        await(cnt_e2 - sn_e2 >= 1);
        action
            if (cnt_e2 - sn_e2 != 1) begin $display("FAIL P5: ext_2 d=%0d", cnt_e2 - sn_e2); errors <= errors + 1; end
            $display("[CC %0d] Phase 5 done", cc);
        endaction

        // ================ Phase 6: ext -> mesh ================
        // ext_in[0] flit destined east. Expect appears on out_right_0.
        $display("--- Phase 6: ext_in[0] -> mesh east (out_right_*) ---");
        action sn_r0 <= cnt_r0; endaction
        action r.ext_in[0].enq(mk(0, 4, 5, 6, 5)); endaction
        await((cnt_r0 - sn_r0) >= 1);
        action
            UInt#(32) total = (cnt_r0 - sn_r0);
            if (total != 1) begin $display("FAIL P6: right total=%0d (expected 1)", total); errors <= errors + 1; end
            $display("[CC %0d] Phase 6 done: right total = %0d", cc, total);
        endaction

        // ================ Phase 7: mesh -> ext ================
        // put_left_a VC=3 dest = this tile. Lands in l3a (idx 22), satisfies gE
        // for VC group 3, so out_ext_3 ejects it.
        $display("--- Phase 7: put_left_a VC3 dst=local -> out_ext_3 ---");
        action sn_e3 <= cnt_e3; endaction
        action r.put_left_a(mk(3, 3, 5, 4, 5)); endaction
        await(cnt_e3 - sn_e3 >= 1);
        action
            if (cnt_e3 - sn_e3 != 1) begin $display("FAIL P7: ext_3 d=%0d", cnt_e3 - sn_e3); errors <= errors + 1; end
            $display("[CC %0d] Phase 7 done", cc);
        endaction

        // ================ Phase 8: 4-VC contention + stats observation ================
        // One flit per VC, all north-bound, all injected the same cycle. Each VC
        // contributes a winner, so demand on top = 4 (>1 -> contention).
        // The router must drain all 4 via the north lane; stats values are printed for
        // visual inspection (assertion is gated by DEBUG_IC_STATS).
        $display("--- Phase 8: 4-VC contention north (demand=4 stats observation) ---");
        action sn_t0 <= cnt_t0; north_vcs <= 0; endaction
        action
            r.put_left_a (mk(0, 3, 5, 4, 3));   // l0a
            r.put_bottom_a(mk(1, 4, 6, 4, 3));   // b1a
            r.put_right_a(mk(2, 5, 5, 4, 3));   // r2a
            r.ext_in[3].enq(mk(3, 4, 5, 4, 3)); // e3
        endaction
        await((cnt_t0 - sn_t0) >= 4);
        action
            UInt#(32) total = (cnt_t0 - sn_t0);
            if (total != 4 || north_vcs != 4'b1111) begin $display("FAIL P8: top total=%0d (expected 4)", total); errors <= errors + 1; end
            $display("[CC %0d] Phase 8 done: all four VCs drained via top", cc);
            $display("        stats_demand_top      = %0d", r.stats_demand_top);
            $display("        stats_contention_top  = %0d", r.stats_contention_top);
            $display("        stats_demand_bottom   = %0d", r.stats_demand_bottom);
            $display("        stats_contention_bottom = %0d", r.stats_contention_bottom);
            $display("        stats_demand_left     = %0d", r.stats_demand_left);
            $display("        stats_contention_left = %0d", r.stats_contention_left);
            $display("        stats_demand_right    = %0d", r.stats_demand_right);
            $display("        stats_contention_right = %0d", r.stats_contention_right);
            $display("        (non-zero values require DEBUG_IC_STATS != 0 at build time)");
        endaction

        // ================ Final report ================
        $display("======================================================");
        action
            if (errors == 0) begin
                $display("[CC %0d] PASS: all 8 phases completed with 0 errors", cc);
                $finish(0);
            end else begin
                $display("[CC %0d] FAIL: %0d errors across all phases", cc, errors);
                $finish(1);
            end
        endaction
    endseq);
endmodule

endpackage
