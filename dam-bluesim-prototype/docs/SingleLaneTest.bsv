package SingleLaneTest;
import Vector::*;
import FIFOF::*;
import CommitIfc::*;
import Types::*;
import VCInterconnect::*;
import InterconnectTypes::*;
(* synthesize *)
module mkSingleLaneTest(Empty);
    VCRouterIfc#(ChannelMessageBits, 4) router <- mkVCChannelMessageRouter(0, 0);
    Reg#(UInt#(8)) cycle <- mkReg(0);
    Reg#(UInt#(8)) sent <- mkReg(0);
    Reg#(UInt#(8)) received <- mkReg(0);
    rule tick;
        cycle <= cycle + 1;
        if (cycle == 80) begin
            $display("FAIL single-lane timeout");
            $finish(1);
        end
    endrule
    rule inject (sent < 8);
        // This source maps to lane 1 in the old design.
        router.ext_in[1].enq(VCFlit {vc: 1, source_port: 1, eject_port: 1, src_x: 0, src_y: 0, x: 1, y: 0, data: zeroExtend(pack(sent))});
        sent <= sent + 1;
    endrule
    rule receive (cycle >= 8 && cycle % 3 == 0);
        let f = router.out_right_0.dataout;
        router.out_right_0.ack;
        if (f.data != zeroExtend(pack(received)) || f.vc != 1 || f.x != 1) begin
            $display("FAIL single-lane order/data"); $finish(1);
        end
        received <= received + 1;
        if (received == 7) begin
            $display("PASS single-lane odd-source ordering and backpressure"); $finish(0);
        end
    endrule
endmodule
endpackage
