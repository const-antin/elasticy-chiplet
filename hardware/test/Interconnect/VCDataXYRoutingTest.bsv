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
            for (scenario <= 0; scenario < 4; scenario <= scenario + 1) seq
                action
                    VCDataFlit f = VCDataFlit {
                        vc: truncate(pack(vc)), eject_port: truncate(pack(vc)),
                        src_x: 4, src_y: 5,
                        x: (scenario % 2 == 0) ? 2 : 6,
                        y: (scenario < 2) ? 3 : 7, data: 0
                    };
                    expected_port <= (scenario % 2 == 0) ? 2 : 3;
                    r.ext_in[vc].enq(f);
                    expected_flit <= f;
                    $display("CASE vc=%0d scenario=%0d", vc, scenario);
                endaction
                // Exercise retained flits while the receiver withholds ack.
                delay(5);
                accept <= True;
                await(received == (vc * 4 + scenario + 1));
                accept <= False;
            endseq
        endseq
        $display("PASS data XY routing: 16 diagonal cases, all VCs");
        $finish(0);
    endseq;
    mkAutoFSM(test);
endmodule
endpackage
