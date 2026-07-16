import VCInterconnect::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;
import GetPut::*;
import InterconnectTypes::*;
import CommitIfc::*;
import TestBase::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Connectable::*;
import Vector::*;

(* synthesize *)
module mkVCIC_EjectTest(VCInterconnectIfc#(2, 2, 4));
    let ic <- mkVCInterconnect(12, 0, 0);
    return ic;
endmodule

// A data ChannelMessage tagged with sid `s` and target input port `j` (id.pid = j).
function ChannelMessage make_msg(UInt#(16) s, PortID j);
    return ChannelMessage {
        id: GlobalPortID { sid: StreamID { id: s, compute_type: ComputeType_MU }, pid: j },
        body: tagged Tag_Data tuple4(tagged Tag_Scalar 0, 0, 0, 0)
    };
endfunction

function DataWithTarget make_data(XLoc tx, YLoc ty, UInt#(16) s, PortID j);
    return DataWithTarget { data: pack(make_msg(s, j)), x: tx, y: ty };
endfunction

// Inject at source port 1, target (x=1,y=0) with pid=0; expect ejection on dest port 0.
// IMPORTANT: the test must be BOUNDED (cycle budget) and NON-BLOCKING. The RED case
// (before the rewrite) ejects the flit on dest port 1, so dst_p0 never fills — a
// blocking `dst_p0.first` in the FSM would hang the sim forever (looks like a stall,
// not a clean failure). Drain both dest ports in free-running rules, latch what
// happened, and let a cycle-budgeted FSM decide pass/fail.
module mkVCEjectPortDecoupleTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_EjectTest;

    FIFOF#(DataWithTarget)     src_p1 <- mkFIFOF;     // source node (1,1), output port 1
    FIFOF#(ChannelMessageBits) dst_p0 <- mkFIFOF;     // dest node (1,0), input port 0
    FIFOF#(ChannelMessageBits) dst_p1 <- mkFIFOF;     // dest node (1,0), input port 1

    mkConnection(src_p1, ic.recv[1][1][1]);           // recv[y][x][port]
    mkConnection(ic.get[0][1][0], toPut(dst_p0));     // get[y][x][port]
    mkConnection(ic.get[0][1][1], toPut(dst_p1));

    Reg#(Bool)      sent        <- mkReg(False);
    Reg#(Bool)      got_p0      <- mkReg(False);
    Reg#(Bool)      got_p0_bad  <- mkReg(False);
    Reg#(Bool)      got_p1      <- mkReg(False);
    Reg#(UInt#(32)) cyc         <- mkReg(0);

    rule do_send if (!sent); src_p1.enq(make_data(1, 0, 77, 0)); sent <= True; endrule   // -> node (1,0), pid=0
    rule tick; cyc <= cyc + 1; endrule
    rule drain_p0 if (dst_p0.notEmpty);
        ChannelMessage x = unpack(dst_p0.first); dst_p0.deq;
        got_p0 <= True;
        if (x.id.sid.id != 77) got_p0_bad <= True;
    endrule
    rule drain_p1 if (dst_p1.notEmpty); dst_p1.deq; got_p1 <= True; endrule

    let fsm <- mkAutoFSM(seq
        await(got_p0 || got_p1 || cyc > 2000);
        action
            if (got_p1) begin
                $display("ERROR: flit ejected on dest port 1, not port 0");
                test_failure();
            end else if (!got_p0) begin
                $display("ERROR: flit never arrived on dest port 0 within budget (wrong-port ejection?)");
                test_failure();
            end else if (got_p0_bad) begin
                $display("ERROR: wrong sid on dest port 0");
                test_failure();
            end else begin
                $display("VCEjectPortDecoupleTest PASSED");
                test_success();
            end
        endaction
    endseq);
endmodule

// Credit-return decoupling: send 16 flits (> the 12 initial credits) on a decoupled
// connection (source non-corner node (1,1) port 1 -> dest (1,0) port 0). If the
// returning credit went to the wrong source port, source port 1's counter would
// starve after 12 flits and the run would never reach 16. Bounded by `budget`.
module mkVCEjectPortCreditTest(Test);
    VCInterconnectIfc#(2, 2, 4) ic <- mkVCIC_EjectTest;

    FIFOF#(DataWithTarget)     src_p1 <- mkFIFOF;
    FIFOF#(ChannelMessageBits) dst_p0 <- mkFIFOF;
    mkConnection(src_p1, ic.recv[1][1][1]);
    mkConnection(ic.get[0][1][0], toPut(dst_p0));

    Reg#(UInt#(8)) sent  <- mkReg(0);
    Reg#(UInt#(8)) recvd <- mkReg(0);
    Reg#(UInt#(32)) budget <- mkReg(0);

    rule do_send if (sent < 16);
        src_p1.enq(make_data(1, 0, 100, 0));   // node (1,0), pid=0
        sent <= sent + 1;
    endrule

    rule do_recv if (dst_p0.notEmpty);
        dst_p0.deq;
        recvd <= recvd + 1;
    endrule

    rule tick; budget <= budget + 1; endrule

    let fsm <- mkAutoFSM(seq
        await(recvd == 16 || budget > 5000);
        if (recvd == 16) action
            $display("VCEjectPortCreditTest PASSED (recvd=%d)", recvd);
            test_success();
        endaction else action
            $display("ERROR: only %d/16 flits delivered before timeout (credit starvation?)", recvd);
            test_failure();
        endaction
    endseq);
endmodule
