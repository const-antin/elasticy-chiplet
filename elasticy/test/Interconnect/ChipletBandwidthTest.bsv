package ChipletBandwidthTest;
import Vector::*;
import RegFile::*;
import ChipletBandwidth::*;

(* synthesize *)
module mkChipletBandwidthTest(Empty);
    ChipletBandwidth#(4) slow <- mkChipletBandwidth(1, 4, False);
    ChipletBandwidth#(4) fast <- mkChipletBandwidth(2, 1, False);
    ChipletBandwidth#(1) held <- mkChipletBandwidth(1, 1, False);
    Vector#(4, Reg#(UInt#(32))) counts <- replicateM(mkReg(0));
    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) fast_count <- mkReg(0);
    Reg#(UInt#(32)) held_count <- mkReg(0);
    rule tick; cc <= cc + 1; endrule
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule request;
            slow.ports[i].request();
            fast.ports[i].request();
        endrule
        rule consume_slow (slow.ports[i].available);
            slow.ports[i].take();
            counts[i] <= counts[i] + 1;
        endrule
        rule consume_fast_port (fast.ports[i].available);
            fast.ports[i].take();
        endrule
    end
    rule consume_fast;
        UInt#(32) total = 0;
        for (Integer i = 0; i < 4; i = i + 1)
            if (fast.ports[i].available) begin
                total = total + 1;
            end
        if (cc > 0 && total != 2) begin
            $display("FAIL: expected two simultaneous grants, cc=%0d actual=%0d", cc, total);
            $finish(1);
        end
        fast_count <= fast_count + total;
    endrule
    // Park one credit for many cycles, then stop requesting: exactly one
    // transfer must remain available, not a backlog of accumulated grants.
    rule request_held (cc < 10); held.ports[0].request(); endrule
    rule consume_held (cc >= 12 && held.ports[0].available);
        held.ports[0].take();
        held_count <= held_count + 1;
    endrule
    rule check (cc == 33);
        if (counts[0] != 2 || counts[1] != 2 || counts[2] != 2 || counts[3] != 2 ||
            fast_count != 64 || held_count != 1) begin
            $display("FAIL: counts=%0d,%0d,%0d,%0d fast=%0d held=%0d",
                counts[0], counts[1], counts[2], counts[3], fast_count, held_count);
            $finish(1);
        end
        $display("PASS: fractional rate, multi-grant throughput, fairness, one-credit cap");
        $finish(0);
    endrule
endmodule

// Build once; run from each fixture directory without invoking the compiler.
(* synthesize *)
module mkChipletBandwidthRuntimeTest(Empty);
    RegFile#(Bit#(2), Bit#(32)) settings <- mkRegFileLoad("chiplet_bandwidth.hex", 0, 3);
    ChipletBandwidth#(4) budget <- mkChipletBandwidth(unpack(settings.sub(0)),
        unpack(settings.sub(1)), settings.sub(2) != 0);
    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    for (Integer i = 0; i < 4; i = i + 1) begin
        rule request; budget.ports[i].request(); endrule
        rule transfer (budget.ports[i].available); budget.ports[i].take(); endrule
    end
    rule tick;
        UInt#(32) transferred = 0;
        for (Integer i = 0; i < 4; i = i + 1)
            if (budget.ports[i].available) transferred = transferred + 1;
        count <= count + transferred;
        cc <= cc + 1;
    endrule
    rule finish_test (cc == 33);
        if (pack(count) != settings.sub(3)) begin
            $display("FAIL: runtime bandwidth count %0d, expected %0d", count, settings.sub(3));
            $finish(1);
        end
        $display("PASS: runtime bandwidth transfers=%0d", count);
        $finish(0);
    endrule
endmodule
endpackage
