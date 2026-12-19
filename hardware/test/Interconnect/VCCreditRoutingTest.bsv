package VCCreditRoutingTest;

import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import InterconnectTypes::*;
import VCInterconnect::*;
import CommitIfc::*;

// Credits must retrace XY data routes: first Y, then X. In particular,
// changing only the destination predicates is insufficient: turns from
// both vertical inputs into both horizontal outputs must be supported.
(* synthesize *)
module mkVCCreditRoutingTest(Empty);
    let r <- mkVCCreditRouter(4, 5);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bit#(3)) expected_port <- mkReg(0);
    Reg#(VCCreditFlit) expected_flit <- mkRegU;
    Reg#(Bool) accept <- mkReg(False);

    rule tick;
        cycles <= cycles + 1;
        if (cycles > 2000) begin
            $display("FAIL credit routing timeout, received=%0d", received);
            $finish(1);
        end
    endrule

    function Action check(Bit#(3) port, VCCreditFlit f);
        return action
            // Use the flit unconditionally so aggressive guard analysis cannot
            // bypass dataout readiness on a wrong-port failure branch.
            $display("RECEIVE port=%0d flit=%h", port, pack(f));
            if (port != expected_port || pack(f) != pack(expected_flit)) begin
                $display("FAIL credit routing port=%0d expected=%0d", port, expected_port);
                $finish(1);
            end
            received <= received + 1;
        endaction;
    endfunction

    rule top_out (accept);
        let f = r.out_top_0.dataout; r.out_top_0.ack; check(0, f);
    endrule
    rule bottom_out (accept);
        let f = r.out_bottom_0.dataout; r.out_bottom_0.ack; check(1, f);
    endrule
    rule left_out (accept);
        let f = r.out_left_0.dataout; r.out_left_0.ack; check(2, f);
    endrule
    rule right_out (accept);
        let f = r.out_right_0.dataout; r.out_right_0.ack; check(3, f);
    endrule
    rule ext0_out (accept);
        let f = r.out_ext_0.dataout; r.out_ext_0.ack; check(4, f);
    endrule
    rule ext1_out (accept);
        let f = r.out_ext_1.dataout; r.out_ext_1.ack; check(5, f);
    endrule
    rule ext2_out (accept);
        let f = r.out_ext_2.dataout; r.out_ext_2.ack; check(6, f);
    endrule
    rule ext3_out (accept);
        let f = r.out_ext_3.dataout; r.out_ext_3.ack; check(7, f);
    endrule

    Reg#(UInt#(32)) vc <- mkReg(0);
    Reg#(UInt#(32)) scenario <- mkReg(0);
    Stmt test = seq
        for (vc <= 0; vc < 4; vc <= vc + 1) seq
            for (scenario <= 0; scenario < 20; scenario <= scenario + 1) seq
                action
                    // 0..3:   XY data (route_yx=False) -> inverse YX credit diagonal -> north/south.
                    // 4..7:   XY data (route_yx=False) -> inverse YX north/south turn -> west/east.
                    // 8..11:  arrival from every direction ejects to each port.
                    // 12..15: YX data (route_yx=True)  -> inverse XY credit diagonal -> west/east.
                    // 16..19: YX data (route_yx=True)  -> inverse XY west/east turn -> north/south.
                    Bool is_yx = (scenario >= 12);
                    VCCreditFlit f = VCCreditFlit {
                        vc: truncate(pack(vc)), source_port: 0, eject_port: truncate(vc),
                        src_x: 4, src_y: 5, x: 4, y: 5, route_yx: is_yx, data: ?
                    };
                    if (scenario < 4) begin
                        f.x = (scenario % 2 == 0) ? 2 : 6;
                        f.y = (scenario < 2) ? 3 : 7;
                        expected_port <= (scenario < 2) ? 0 : 1;
                        r.ext_in[vc].enq(f);
                    end
                    else if (scenario < 8) begin
                        f.x = (scenario % 2 == 0) ? 2 : 6;
                        expected_port <= (scenario % 2 == 0) ? 2 : 3;
                        if (scenario < 6) r.put_top_a(f);
                        else r.put_bottom_a(f);
                    end
                    else if (scenario < 12) begin
                        expected_port <= truncate(pack(4 + vc));
                        if (scenario == 8) r.put_top_a(f);
                        else if (scenario == 9) r.put_bottom_a(f);
                        else if (scenario == 10) r.put_left_a(f);
                        else r.put_right_a(f);
                    end
                    else if (scenario < 16) begin
                        f.x = (scenario % 2 == 0) ? 2 : 6;
                        f.y = (scenario < 14) ? 3 : 7;
                        expected_port <= (scenario % 2 == 0) ? 2 : 3;
                        r.ext_in[vc].enq(f);
                    end
                    else begin
                        f.y = (scenario % 2 == 0) ? 3 : 7;
                        expected_port <= (scenario % 2 == 0) ? 0 : 1;
                        if (scenario < 18) r.put_left_a(f);
                        else r.put_right_a(f);
                    end
                    expected_flit <= f;
                    $display("CASE vc=%0d scenario=%0d yx=%0d", vc, scenario, pack(is_yx));
                endaction
                // Exercise retained flits while the receiver withholds ack.
                delay(5);
                accept <= True;
                await(received == (vc * 20 + scenario + 1));
                accept <= False;
            endseq
        endseq
        $display("PASS inverse credit XY/YX routing: 80 cases, all VCs, turns and ejection");
        $finish(0);
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
