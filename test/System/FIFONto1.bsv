import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import StmtFSM::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;

`include "src/System/FIFONto1.bsv"

module mkFIFONto1Test (Test);

    Vector#(3, FIFOF#(Int#(32))) in <- replicateM(mkFIFOF);
    FIFONto1_IFC#(3, Int#(32)) arbiter <- mkFIFONto1;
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