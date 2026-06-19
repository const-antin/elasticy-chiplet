package VCInterconnectThroughputTest;

import FIFOF::*;
import Vector::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;

typedef 2 TEST_WIDTH;
typedef 1 TEST_HEIGHT;
typedef 4 TEST_PORTS;
typedef 14 TEST_CREDITS;

typedef 200 NUM_TILES;

(* synthesize *)
module mkVCInterconnectThroughputTest(Empty);
    VCInterconnectIfc#(TEST_WIDTH, TEST_HEIGHT, TEST_PORTS) ic <- mkVCInterconnect(valueOf(TEST_CREDITS), 0, 0);

    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(UInt#(32)) inject_count <- mkReg(0);
    Reg#(UInt#(32)) recv_count <- mkReg(0);
    Reg#(UInt#(32)) first_recv_cc <- mkReg(0);
    Reg#(UInt#(32)) last_recv_cc <- mkReg(0);
    Reg#(Bool) started <- mkReg(False);

    rule tick;
        cc <= cc + 1;
    endrule

    rule timeout if (cc > 500);
        $display("TIMEOUT at CC %0d: injected=%0d received=%0d", cc, inject_count, recv_count);
        $finish(1);
    endrule

    // Inject at (1,0) port 0, destined for (0,0), starting at CC 5
    rule inject if (cc >= 5 && inject_count < fromInteger(valueOf(NUM_TILES)));
        XLoc dst_x = 0;
        YLoc dst_y = 0;
        ChannelMessageBits payload = zeroExtend(pack(inject_count));
        DataWithTarget dt = DataWithTarget { x: dst_x, y: dst_y, data: payload };
        ic.recv[0][1][0].datain(dt);
    endrule

    rule inject_ack if (cc >= 5 && inject_count < fromInteger(valueOf(NUM_TILES)));
        if (ic.recv[0][1][0].accept()) begin
            inject_count <= inject_count + 1;
            $display("[CC %0d] INJECT tile %0d", cc, inject_count);
        end
    endrule

    // Drain at (0,0) port 0 as fast as possible
    rule drain;
        let data = ic.get[0][0][0].dataout();
        ic.get[0][0][0].ack();
        recv_count <= recv_count + 1;
        last_recv_cc <= cc;
        if (!started) begin
            first_recv_cc <= cc;
            started <= True;
        end
        $display("[CC %0d] RECV  tile %0d  data=%0h", cc, recv_count, data);
    endrule

    rule done if (recv_count >= fromInteger(valueOf(NUM_TILES)));
        UInt#(32) span = last_recv_cc - first_recv_cc;
        $display("===================================");
        $display("DONE: received %0d tiles", recv_count);
        $display("  first recv CC: %0d", first_recv_cc);
        $display("  last  recv CC: %0d", last_recv_cc);
        $display("  span: %0d cycles for %0d tiles", span, recv_count);
        $display("  throughput: %0d tiles / %0d cycles", recv_count - 1, span);
        if (span <= fromInteger(valueOf(NUM_TILES)))
            $display("  PASS: >= 1 tile/CC throughput");
        else
            $display("  FAIL: < 1 tile/CC throughput (%.2f tiles/CC)", recv_count, span);
        $display("===================================");
        $finish(0);
    endrule
endmodule

endpackage
