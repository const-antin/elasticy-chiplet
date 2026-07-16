import VCInterconnect::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import GetPut::*;
import InterconnectTypes::*;
import CommitIfc::*;
import TestBase::*;
import FIFOF::*;
import FIFO::*;
import SpecialFIFOs::*;
import Connectable::*;
import Vector::*;

(* synthesize *)
module mkVCIC_2x2(VCInterconnectIfc#(2, 2, 4));
    let ic <- mkVCInterconnect(12, 0, 0);
    return ic;
endmodule

function ChannelMessage make_msg(UInt#(8) ctr_val);
    return ChannelMessage {
        id: GlobalPortID { sid: StreamID { id: zeroExtend(ctr_val), compute_type: ComputeType_MU }, pid: 0 },
        body: unpack(0)
    };
endfunction

function DataWithTarget make_data(XLoc tx, YLoc ty, UInt#(8) ctr_val);
    return DataWithTarget { data: pack(make_msg(ctr_val)), x: tx, y: ty };
endfunction

// pid-aware variants: the message's pid (= target input port j) now drives which
// ext-port the flit ejects on at the destination. Used by the concurrent multi-VC /
// multi-direction tests, where each stream targets a specific dest input port.
function ChannelMessage make_msg_pid(UInt#(8) ctr_val, PortID j);
    return ChannelMessage {
        id: GlobalPortID { sid: StreamID { id: zeroExtend(ctr_val), compute_type: ComputeType_MU }, pid: j },
        body: unpack(0)
    };
endfunction

function DataWithTarget make_data_pid(XLoc tx, YLoc ty, UInt#(8) ctr_val, PortID j);
    return DataWithTarget { data: pack(make_msg_pid(ctr_val, j)), x: tx, y: ty };
endfunction

function ChannelMessage unpack_cm(ChannelMessageBits b) = unpack(b);

// Test 1: Basic routing. Send from (0,0) VC0 to (1,1) on a 2x2 grid.
module mkVCSimpleRoutingTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_2x2;

    FIFOF#(DataWithTarget) input_fifo <- mkFIFOF;
    FIFOF#(ChannelMessageBits) output_fifo <- mkFIFOF;

    mkConnection(input_fifo, ic.recv[0][0][0]);
    mkConnection(ic.get[1][1][0], toPut(output_fifo));

    let msg_in = make_data(1, 1, 42);

    let fsm <- mkAutoFSM(seq
        input_fifo.enq(msg_in);

        action
            ChannelMessage x = unpack_cm(output_fifo.first());
            output_fifo.deq();
            if (x.id.sid.id != 42) begin
                $display("ERROR: Got ctr=%d, expected 42", x.id.sid.id);
                test_failure();
            end
        endaction
        $display("VCSimpleRoutingTest PASSED");
        test_success();
    endseq);
endmodule

// Test 2: Multi-VC concurrency. Send on VC0 and VC1 simultaneously from same node.
module mkVCMultiVCTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_2x2;

    FIFOF#(DataWithTarget) in0 <- mkFIFOF;
    FIFOF#(DataWithTarget) in1 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) out0 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) out1 <- mkFIFOF;

    mkConnection(in0, ic.recv[0][0][0]);
    mkConnection(in1, ic.recv[0][0][1]);
    mkConnection(ic.get[1][0][0], toPut(out0));
    mkConnection(ic.get[1][0][1], toPut(out1));

    Reg#(UInt#(8)) sent0 <- mkReg(0);
    Reg#(UInt#(8)) sent1 <- mkReg(0);
    Reg#(UInt#(8)) rcvd0 <- mkReg(0);
    Reg#(UInt#(8)) rcvd1 <- mkReg(0);

    // in0 -> dest (0,1) input port 0; in1 -> dest (0,1) input port 1.
    // pid = target input port so each stream ejects on its intended port.
    rule send_vc0 if (sent0 < 5);
        in0.enq(make_data_pid(0, 1, sent0, 0));
        sent0 <= sent0 + 1;
    endrule

    rule send_vc1 if (sent1 < 5);
        in1.enq(make_data_pid(0, 1, 100 + sent1, 1));
        sent1 <= sent1 + 1;
    endrule

    rule recv_vc0;
        out0.deq;
        rcvd0 <= rcvd0 + 1;
        $display("VC0 recv: ctr=%d", unpack_cm(out0.first).id.sid.id);
    endrule

    rule recv_vc1;
        out1.deq;
        rcvd1 <= rcvd1 + 1;
        $display("VC1 recv: ctr=%d", unpack_cm(out1.first).id.sid.id);
    endrule

    let fsm <- mkAutoFSM(seq
        await(rcvd0 == 5 && rcvd1 == 5);
        $display("VCMultiVCTest PASSED: received %d on VC0, %d on VC1", rcvd0, rcvd1);
        test_success();
    endseq);
endmodule

// Test 3: Multi-direction throughput.
// Send from (0,0)->VC0, (1,0)->VC1, (0,1)->VC2, and self (1,1)->VC3 to node (1,1).
// All 4 VCs should arrive, proving 4 flits/cycle aggregate capability.
module mkVCMultiDirectionTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_2x2;

    // Senders at different nodes, each on a different VC
    FIFOF#(DataWithTarget) in_00 <- mkFIFOF;  // (0,0) VC0
    FIFOF#(DataWithTarget) in_10 <- mkFIFOF;  // (1,0) VC1
    FIFOF#(DataWithTarget) in_01 <- mkFIFOF;  // (0,1) VC2
    FIFOF#(DataWithTarget) in_11 <- mkFIFOF;  // (1,1) VC3 (local)

    // Receivers at (1,1) on each VC
    FIFOF#(ChannelMessageBits) out0 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) out1 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) out2 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) out3 <- mkFIFOF;

    mkConnection(in_00, ic.recv[0][0][0]);
    mkConnection(in_10, ic.recv[0][1][1]);
    mkConnection(in_01, ic.recv[1][0][2]);
    mkConnection(in_11, ic.recv[1][1][3]);
    mkConnection(ic.get[1][1][0], toPut(out0));
    mkConnection(ic.get[1][1][1], toPut(out1));
    mkConnection(ic.get[1][1][2], toPut(out2));
    mkConnection(ic.get[1][1][3], toPut(out3));

    Integer num_send = 10;
    Reg#(UInt#(8)) s0 <- mkReg(0);
    Reg#(UInt#(8)) s1 <- mkReg(0);
    Reg#(UInt#(8)) s2 <- mkReg(0);
    Reg#(UInt#(8)) s3 <- mkReg(0);
    Reg#(UInt#(8)) r0 <- mkReg(0);
    Reg#(UInt#(8)) r1 <- mkReg(0);
    Reg#(UInt#(8)) r2 <- mkReg(0);
    Reg#(UInt#(8)) r3 <- mkReg(0);

    // Each sender targets a distinct input port at (1,1); pid = that port so the
    // flit ejects there (was: relied on VC==source-port ejection, now removed).
    rule send0 if (s0 < fromInteger(num_send)); in_00.enq(make_data_pid(1,1, s0, 0)); s0 <= s0+1; endrule
    rule send1 if (s1 < fromInteger(num_send)); in_10.enq(make_data_pid(1,1, 50+s1, 1)); s1 <= s1+1; endrule
    rule send2 if (s2 < fromInteger(num_send)); in_01.enq(make_data_pid(1,1, 100+s2, 2)); s2 <= s2+1; endrule
    rule send3 if (s3 < fromInteger(num_send)); in_11.enq(make_data_pid(1,1, 150+s3, 3)); s3 <= s3+1; endrule

    rule rcv0; out0.deq; r0 <= r0+1; endrule
    rule rcv1; out1.deq; r1 <= r1+1; endrule
    rule rcv2; out2.deq; r2 <= r2+1; endrule
    rule rcv3; out3.deq; r3 <= r3+1; endrule

    let fsm <- mkAutoFSM(seq
        await(r0 == fromInteger(num_send) && r1 == fromInteger(num_send) && r2 == fromInteger(num_send) && r3 == fromInteger(num_send));
        $display("VCMultiDirectionTest PASSED: all 4 VCs received %d flits each", num_send);
        test_success();
    endseq);
endmodule

// Test 4: Backpressure.
// Send 20 flits (more than the 12-credit budget) from (0,0) to (1,1).
// The receiver stalls for 50 cycles so credits dry up and the sender must block.
// After the stall lifts, verify all 20 flits arrive in order.
module mkVCBackpressureTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_2x2;

    FIFOF#(DataWithTarget) in0 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) out0 <- mkFIFOF;

    mkConnection(in0, ic.recv[0][0][0]);
    mkConnection(ic.get[1][1][0], toPut(out0));

    Integer num_flits = 20;
    Reg#(UInt#(8)) sent <- mkReg(0);
    Reg#(UInt#(8)) rcvd <- mkReg(0);
    Reg#(UInt#(8)) expected_ctr <- mkReg(0);
    Reg#(UInt#(32)) cc <- mkReg(0);
    Reg#(Bool) stall <- mkReg(True);

    rule tick; cc <= cc + 1; endrule

    rule send if (sent < fromInteger(num_flits));
        in0.enq(make_data(1, 1, sent));
        sent <= sent + 1;
    endrule

    rule release_bp if (stall && cc == 50);
        stall <= False;
        $display("[CC %d] Releasing backpressure, sent=%d rcvd=%d", cc, sent, rcvd);
    endrule

    rule drain if (!stall);
        ChannelMessage cm = unpack_cm(out0.first);
        out0.deq;
        if (cm.id.sid.id != zeroExtend(expected_ctr)) begin
            $display("ERROR: expected ctr=%d, got ctr=%d", expected_ctr, cm.id.sid.id);
            test_failure();
        end
        expected_ctr <= expected_ctr + 1;
        rcvd <= rcvd + 1;
    endrule

    rule watchdog if (cc > 500);
        $display("TIMEOUT: sent=%d, rcvd=%d", sent, rcvd);
        test_failure();
    endrule

    let fsm <- mkAutoFSM(seq
        await(rcvd == fromInteger(num_flits));
        $display("VCBackpressureTest PASSED: all %d flits received in order", num_flits);
        test_success();
    endseq);
endmodule
