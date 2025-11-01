import FIFOF::*;
import Vector::*;
import StmtFSM::*;

interface FIFONto1_IFC#(numeric type n, type t);
    interface FIFOF#(t) out;
    interface FIFOF#(Tuple2#(UInt#(TLog#(n)), t)) outWithIndex;
endinterface

// n to 1 FIFOF arbiter with priority to the first one that is not empty
module mkFIFONto1#(Vector#(n, FIFOF#(t)) in) (FIFONto1_IFC#(n, t));

    function notEmpty_fn(x) = x.notEmpty;
    let notEmptyIdx = findIndex(notEmpty_fn, in);
    let notEmpty = isValid(notEmptyIdx);

    interface FIFOF out;
        method Bool notEmpty();
            return notEmpty;
        endmethod 

        method t first() if (notEmpty);
            return in[notEmptyIdx.Valid].first;
        endmethod 

        method Action deq() if (notEmpty);
            in[notEmptyIdx.Valid].deq;
        endmethod 

        method Action clear();
            $display("FIFONto1: clear not implemented");
            $finish(-1);
        endmethod 

        method Action enq(t item);
            $display("FIFONto1: enq not implemented");
            $finish(-1);
        endmethod 

        method Bool notFull();
            return False;
        endmethod 
    endinterface 

    interface FIFOF outWithIndex;
        method Bool notEmpty();
            return notEmpty;
        endmethod 

        method Tuple2#(UInt#(TLog#(n)), t) first() if (notEmpty);
            return tuple2(notEmptyIdx.Valid, in[notEmptyIdx.Valid].first);
        endmethod 

        method Action deq() if (notEmpty);
            in[notEmptyIdx.Valid].deq;
        endmethod 

        method Action clear();
            $display("FIFONto1: clear not implemented");
            $finish(-1);
        endmethod 

        method Action enq(Tuple2#(UInt#(TLog#(n)), t) item);
            $display("FIFONto1: enq not implemented");
            $finish(-1);
        endmethod 

        method Bool notFull();
            return False;
        endmethod  
    endinterface 
endmodule

module mkTest (Empty);

    Vector#(3, FIFOF#(Int#(32))) in <- replicateM(mkFIFOF);
    let arbiter <- mkFIFONto1(in);

    mkAutoFSM(
        par
            seq
                in[0].enq(0);
                in[1].enq(1);
                in[2].enq(2);
            endseq
            seq 
            repeat(3) action 
                $display("Output: ", fshow(arbiter.out.first));
                arbiter.out.deq;
            endaction
            endseq 
        endpar
    );
endmodule 