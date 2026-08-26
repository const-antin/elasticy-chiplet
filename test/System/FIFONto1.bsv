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