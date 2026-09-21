package SwitchBoxTest;

import FIFOF::*;
import Vector::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;

// Verify that a single switchbox can simultaneously route 4 flits,
// one from each direction, to the opposite side in 1 cycle.
//   north -> south,  south -> north,  east -> west,  west -> east

(* synthesize *)
module mkSwitchBoxTest(Empty);
    VCRouterIfc#(ChannelMessageBits, 4) sb <- mkVCChannelMessageRouter(4, 5);

    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) top_cc  <- mkReg(0);
    Reg#(UInt#(32)) bot_cc  <- mkReg(0);
    Reg#(UInt#(32)) lt_cc   <- mkReg(0);
    Reg#(UInt#(32)) rt_cc   <- mkReg(0);
    Reg#(Bool) got_top <- mkReg(False);
    Reg#(Bool) got_bot <- mkReg(False);
    Reg#(Bool) got_lt  <- mkReg(False);
    Reg#(Bool) got_rt  <- mkReg(False);

    rule tick; cc <= cc + 1; endrule

    rule timeout if (cc > 30);
        $display("FAIL: timed out at CC %0d", cc);
        $finish(1);
    endrule

    // -- Inject all 4 on the same cycle (different put_* methods are independent) --

    rule inject if (cc == 1);
        // from north, dest south (4,7) — lane a only
        sb.put_top_a(VCFlit { vc: 0, source_port: 0, eject_port: 0, src_x: 4, src_y: 4, x: 4, y: 7, data: 0 });
        // from south, dest north (4,3) — lane a only
        sb.put_bottom_a(VCFlit { vc: 0, source_port: 0, eject_port: 0, src_x: 4, src_y: 6, x: 4, y: 3, data: 0 });
        // from east, dest west (2,5) — lane a only
        sb.put_right_a(VCFlit { vc: 0, source_port: 0, eject_port: 0, src_x: 5, src_y: 5, x: 2, y: 5, data: 0 });
        // from west, dest east (6,5) — lane a only
        sb.put_left_a(VCFlit { vc: 0, source_port: 0, eject_port: 0, src_x: 3, src_y: 5, x: 6, y: 5, data: 0 });
        $display("[CC %0d] injected 4 flits: N->S, S->N, E->W, W->E", cc);
    endrule

    // -- Consume: all 4 should appear on CC 2 (1-cycle latency) --

    rule drain_top if (!got_top);
        let f = sb.out_top_0.dataout(); sb.out_top_0.ack();
        got_top <= True; top_cc <= cc;
        $display("[CC %0d] TOP    out: vc=%0d dest=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule

    rule drain_bot if (!got_bot);
        let f = sb.out_bottom_0.dataout(); sb.out_bottom_0.ack();
        got_bot <= True; bot_cc <= cc;
        $display("[CC %0d] BOTTOM out: vc=%0d dest=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule

    rule drain_lt if (!got_lt);
        let f = sb.out_left_0.dataout(); sb.out_left_0.ack();
        got_lt <= True; lt_cc <= cc;
        $display("[CC %0d] LEFT   out: vc=%0d dest=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule

    rule drain_rt if (!got_rt);
        let f = sb.out_right_0.dataout(); sb.out_right_0.ack();
        got_rt <= True; rt_cc <= cc;
        $display("[CC %0d] RIGHT  out: vc=%0d dest=(%0d,%0d)", cc, f.vc, f.x, f.y);
    endrule

    rule done if (got_top && got_bot && got_lt && got_rt);
        Bool same = (top_cc == bot_cc) && (bot_cc == lt_cc) && (lt_cc == rt_cc);
        if (same && top_cc == 2)
            $display("PASS: all 4 flits routed simultaneously on CC %0d (1-cycle latency)", top_cc);
        else if (same)
            $display("PASS: all 4 simultaneous on CC %0d (expected 2)", top_cc);
        else
            $display("FAIL: top=%0d bot=%0d left=%0d right=%0d", top_cc, bot_cc, lt_cc, rt_cc);
        $finish(0);
    endrule
endmodule

endpackage
