package VCDataXYRoutingTest;

import FIFOF::*;
import Vector::*;
import StmtFSM::*;
import InterconnectTypes::*;
import VCInterconnect::*;
import CommitIfc::*;

// Forward data must remain X-first even when both coordinates differ.
(* synthesize *)
module mkVCDataXYRoutingTest(Empty);
    let r <- mkVCChannelMessageRouter(4, 5);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bit#(3)) expected_port <- mkReg(0);
    Reg#(VCDataFlit) expected_flit <- mkRegU;
    Reg#(Bool) accept <- mkReg(False);

    rule tick;
        cycles <= cycles + 1;
        if (cycles > 2000) begin
            $display("FAIL data XY routing timeout, received=%0d", received);
            $finish(1);
        end
    endrule

    function Action check(Bit#(3) port, VCDataFlit f);
        return action
            // Use the flit unconditionally so aggressive guard analysis cannot
            // bypass dataout readiness on a wrong-port failure branch.
            $display("RECEIVE port=%0d flit=%h", port, pack(f));
            if (port != expected_port || pack(f) != pack(expected_flit)) begin
                $display("FAIL data XY routing port=%0d expected=%0d", port, expected_port);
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
            for (scenario <= 0; scenario < 12; scenario <= scenario + 1) seq
                action
                    // 0..3: XY diagonal injections (route_yx=False) -> left/right.
                    // 4..7: YX diagonal injections (route_yx=True)  -> top/bottom.
                    // 8..11: YX vertical inputs turn left/right at destination Y.
                    Bool is_yx = (scenario >= 4);
                    VCDataFlit f = VCDataFlit {
                        vc: truncate(pack(vc)), source_port: 0, eject_port: truncate(vc),
                        src_x: 4, src_y: 5,
                        x: (scenario % 2 == 0) ? 2 : 6,
                        y: (scenario < 8) ? (((scenario % 4) < 2) ? 3 : 7) : 5,
                        route_yx: is_yx, data: 0
                    };
                    if (scenario < 4) begin
                        expected_port <= (scenario % 2 == 0) ? 2 : 3;
                        r.ext_in[vc].enq(f);
                    end else if (scenario < 8) begin
                        expected_port <= ((scenario % 4) < 2) ? 0 : 1;
                        r.ext_in[vc].enq(f);
                    end else begin
                        expected_port <= (scenario % 2 == 0) ? 2 : 3;
                        if (scenario < 10) r.put_top_a(f);
                        else r.put_bottom_a(f);
                    end
                    expected_flit <= f;
                    $display("CASE vc=%0d scenario=%0d yx=%0d", vc, scenario, pack(is_yx));
                endaction
                // Exercise retained flits while the receiver withholds ack.
                delay(5);
                accept <= True;
                await(received == (vc * 12 + scenario + 1));
                accept <= False;
            endseq
        endseq
        $display("PASS data XY/YX routing: 48 cases (XY + YX diagonal & turns), all VCs");
        $finish(0);
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
