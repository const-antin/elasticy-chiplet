import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import StmtFSM::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;
import TestBase::*;

// (no debug flags used; DebugFlags.bsv include removed -- CHECKLIST [T12])
`include "src/System/FIFONto1.bsv"

module mkFIFONto1Test (Test);

    Vector#(3, FIFOF#(Int#(32))) in <- replicateM(mkFIFOF);
    Commit_Nto1_IFC#(3, Int#(32)) arbiter <- mkCommit_Nto1_CommitToFIFOF;
    mkConnection(in, arbiter.inputs);

    mkAutoFSM(
        par
            seq
                in[0].enq(0);
                in[1].enq(1);
                in[2].enq(2);
            endseq
            seq 
            repeat(3) action 
                `DEBUG_FIFONTO1_DISPLAY(("Output: ", fshow(arbiter.out.first)));
                arbiter.out.deq;
            endaction
            endseq 
        endpar
    );
endmodule 

// Same test, but using the FIFO inputs
module mkFIFO_Nto1Test (Test);
    FIFO_Nto1_IFC#(3, Int#(32)) arbiter <- mkFIFO_Nto1;

    mkAutoFSM(
        par
            seq
                arbiter.inputs_fifo[0].enq(0);
                arbiter.inputs_fifo[1].enq(1);
                arbiter.inputs_fifo[2].enq(2);
                $display("Enqueued 0, 1, 2");
            endseq
            seq 
            repeat(3) action 
                `DEBUG_FIFONTO1_DISPLAY(("Output: ", fshow(arbiter.out.first)));
                arbiter.out.deq;
            endaction
            endseq 
        endpar
    );
endmodule

// A continuously refilled low-numbered input must not starve a request that
// is already waiting on a higher-numbered input.
module mkFairFIFO_Nto1StarvationTest (Test);
    FIFO_Nto1_IFC#(4, Int#(32)) arbiter <- mkFairFIFO_Nto1;

    Reg#(Bool) sent_high <- mkReg(False);
    Reg#(Bool) saw_high <- mkReg(False);
    Reg#(UInt#(8)) cycles <- mkReg(0);

    rule count_cycles;
        cycles <= cycles + 1;
    endrule

    rule keep_low_busy;
        arbiter.inputs_fifo[0].enq(0);
    endrule

    rule enqueue_high if (!sent_high);
        arbiter.inputs_fifo[3].enq(3);
        sent_high <= True;
    endrule

    rule consume;
        let value = arbiter.out.first;
        arbiter.out.deq;
        if (value == 3)
            saw_high <= True;
    endrule

    rule finish if (saw_high);
        test_success();
    endrule

    rule watchdog if (cycles > 8 && !saw_high);
        test_failure_with_code(1);
    endrule
endmodule
