package ICContentionTest;

import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;

// ---------------------------------------------------------------------------
// Concurrent-contention test for wide links.
//
// Two independent sources at (1,0) on ports 0 and 1 fire continuously,
// both targeting (1,4).  Their flits share every downward link on column
// x=1 from y=0 through y=3.  With single-width links the bottleneck is
// 1 flit/cycle → ~1000 CC for 1000 flits.  With wide links both fit on
// every hop → ~500 CC.
//
// A third independent source at (1,2) port 2 also targets (1,4), adding
// transit-vs-local contention at node (1,2).
// ---------------------------------------------------------------------------
typedef 3   IC_W;
typedef 5   IC_H;
typedef 4   IC_P;
typedef 14  IC_CR;
typedef 500 N_TILES;

(* synthesize *)
module mkICContentionTest(Empty);
    VCInterconnectIfc#(IC_W, IC_H, IC_P) ic <- mkVCInterconnect(valueOf(IC_CR), 0, 0);

    Reg#(UInt#(32)) cc <- mkReg(0);
    rule tick; cc <= cc + 1; endrule

    // ================================================================
    // SOURCE 0 — (1,0) port 0 (vc 0) → dest (1,4)
    // ================================================================
    Reg#(UInt#(32)) s0_cnt <- mkReg(0);
    FIFOF#(DataWithTarget) s0_buf <- mkSizedFIFOF(2);
    rule s0_gen if (cc >= 5 && s0_cnt < fromInteger(valueOf(N_TILES)));
        s0_buf.enq(DataWithTarget{x:1, y:4, data: zeroExtend(pack(s0_cnt))});
        s0_cnt <= s0_cnt + 1;
    endrule
    rule s0_dat; ic.recv[0][1][0].datain(s0_buf.first); endrule
    rule s0_ack; if (ic.recv[0][1][0].accept()) s0_buf.deq; endrule

    // ================================================================
    // SOURCE 1 — (1,0) port 1 (vc 1) → dest (1,4)
    // ================================================================
    Reg#(UInt#(32)) s1_cnt <- mkReg(0);
    FIFOF#(DataWithTarget) s1_buf <- mkSizedFIFOF(2);
    rule s1_gen if (cc >= 5 && s1_cnt < fromInteger(valueOf(N_TILES)));
        s1_buf.enq(DataWithTarget{x:1, y:4, data: zeroExtend(pack(s1_cnt))});
        s1_cnt <= s1_cnt + 1;
    endrule
    rule s1_dat; ic.recv[0][1][1].datain(s1_buf.first); endrule
    rule s1_ack; if (ic.recv[0][1][1].accept()) s1_buf.deq; endrule

    // ================================================================
    // SOURCE 2 — (1,2) port 2 (vc 2) → dest (1,4)
    // Tests transit-vs-local contention: at (1,2) S0/S1 transit from
    // above competes with S2 local injection for the downward link.
    // ================================================================
    Reg#(UInt#(32)) s2_cnt <- mkReg(0);
    FIFOF#(DataWithTarget) s2_buf <- mkSizedFIFOF(2);
    rule s2_gen if (cc >= 5 && s2_cnt < fromInteger(valueOf(N_TILES)));
        s2_buf.enq(DataWithTarget{x:1, y:4, data: zeroExtend(pack(s2_cnt))});
        s2_cnt <= s2_cnt + 1;
    endrule
    rule s2_dat; ic.recv[2][1][2].datain(s2_buf.first); endrule
    rule s2_ack; if (ic.recv[2][1][2].accept()) s2_buf.deq; endrule

    // ================================================================
    // DRAINS at (1,4) — one per VC
    // ================================================================
    Vector#(3, Reg#(UInt#(32))) d_cnt   <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) d_first <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) d_last  <- replicateM(mkReg(0));
    Vector#(3, Reg#(Bool))      d_start <- replicateM(mkReg(False));

    Reg#(ChannelMessageBits) d_sink <- mkRegU;

    rule drain0;
        let d = ic.get[4][1][0].dataout(); ic.get[4][1][0].ack();
        d_cnt[0] <= d_cnt[0]+1; d_last[0] <= cc; d_sink <= d;
        if (!d_start[0]) begin d_first[0] <= cc; d_start[0] <= True; end
    endrule
    rule drain1;
        let d = ic.get[4][1][1].dataout(); ic.get[4][1][1].ack();
        d_cnt[1] <= d_cnt[1]+1; d_last[1] <= cc; d_sink <= d;
        if (!d_start[1]) begin d_first[1] <= cc; d_start[1] <= True; end
    endrule
    rule drain2;
        let d = ic.get[4][1][2].dataout(); ic.get[4][1][2].ack();
        d_cnt[2] <= d_cnt[2]+1; d_last[2] <= cc; d_sink <= d;
        if (!d_start[2]) begin d_first[2] <= cc; d_start[2] <= True; end
    endrule

    // ================================================================
    // PROGRESS / DONE / TIMEOUT
    // ================================================================
    rule progress if (cc > 0 && cc % 200 == 0);
        $display("[CC %0d] injected S0=%0d S1=%0d S2=%0d | drained D0=%0d D1=%0d D2=%0d",
            cc, s0_cnt, s1_cnt, s2_cnt, d_cnt[0], d_cnt[1], d_cnt[2]);
    endrule

    Reg#(Bool) done_fired <- mkReg(False);
    rule done if (!done_fired &&
                  d_cnt[0] >= fromInteger(valueOf(N_TILES)) &&
                  d_cnt[1] >= fromInteger(valueOf(N_TILES)) &&
                  d_cnt[2] >= fromInteger(valueOf(N_TILES)));
        done_fired <= True;
        UInt#(32) first_all = min(d_first[0], min(d_first[1], d_first[2]));
        UInt#(32) last_all  = max(d_last[0],  max(d_last[1],  d_last[2]));
        UInt#(32) span = last_all - first_all;
        UInt#(32) total = d_cnt[0] + d_cnt[1] + d_cnt[2];
        $display("============ CONCURRENT CONTENTION RESULTS ============");
        $display("  Drain 0 (vc0): %0d tiles, first=%0d last=%0d span=%0d", d_cnt[0], d_first[0], d_last[0], d_last[0]-d_first[0]);
        $display("  Drain 1 (vc1): %0d tiles, first=%0d last=%0d span=%0d", d_cnt[1], d_first[1], d_last[1], d_last[1]-d_first[1]);
        $display("  Drain 2 (vc2): %0d tiles, first=%0d last=%0d span=%0d", d_cnt[2], d_first[2], d_last[2], d_last[2]-d_first[2]);
        $display("  Combined: %0d tiles in %0d cycles (first=%0d last=%0d)", total, span, first_all, last_all);
        $display("  Throughput: %0d / %0d = effective flits/cycle", total, span);
        $display("  1x-link bound : ~%0d cycles (1 flit/cycle on bottleneck)", total);
        $display("  2x-link bound : ~%0d cycles (2 flits/cycle on bottleneck)", (total+1)/2);
        if (span < total * 3 / 4)
            $display("  PASS: wide links providing speedup (span < 75%% of 1x bound)");
        else
            $display("  FAIL: no significant speedup from wide links");
        $display("=======================================================");
        $finish(0);
    endrule

    rule timeout if (cc > 10000);
        $display("TIMEOUT at CC %0d", cc);
        $display("  injected S0=%0d S1=%0d S2=%0d | drained D0=%0d D1=%0d D2=%0d",
            s0_cnt, s1_cnt, s2_cnt, d_cnt[0], d_cnt[1], d_cnt[2]);
        $finish(1);
    endrule

endmodule

endpackage
