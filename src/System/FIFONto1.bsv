import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import StmtFSM::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_FIFONTO1
    `define DEBUG_FIFONTO1_DISPLAY(args) $display args
`else
    `define DEBUG_FIFONTO1_DISPLAY(args) if (False) $display args
`endif

interface FIFONto1_IFC#(numeric type n, type t);
    interface Vector#(n, RecvCommit#(t)) inputs;
    interface FIFOF#(t) out;
    interface FIFOF#(Tuple2#(UInt#(TLog#(n)), t)) outWithIndex;
endinterface

// n to 1 FIFOF arbiter with priority to the first one that is not empty
module mkFIFONto1 (FIFONto1_IFC#(n, t)) provisos (Bits#(t, a__), FShow#(t));
    function toRecvCommit(x) = x.recv;
    function FIFOF#(t) toFIFOF(RecvCommitToFIFOF#(t) x) = x.fifof;

    Vector#(n, RecvCommitToFIFOF#(t)) in_conv <- replicateM(mkRecvCommitToFIFOF);
    Vector#(n, RecvCommit#(t)) recvs = map(toRecvCommit, in_conv);
    Vector#(n, FIFOF#(t)) in = map(toFIFOF, in_conv);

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
            $finish(-1);
        endmethod 

        method Action enq(t item);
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
            `DEBUG_FIFONTO1_DISPLAY(("FIFONto1: clear not implemented"));
            $finish(-1);
        endmethod 

        method Action enq(Tuple2#(UInt#(TLog#(n)), t) item);
            `DEBUG_FIFONTO1_DISPLAY(("FIFONto1: enq not implemented"));
            $finish(-1);
        endmethod 

        method Bool notFull();
            return False;
        endmethod  
    endinterface 

    interface inputs = recvs;
endmodule

interface FIFO1ToN_IFC#(numeric type n, type t);
    interface FIFOF#(Tuple2#(UInt#(TLog#(n)), t)) in;
    interface Vector#(n, SendCommit#(t)) outputs;
endinterface

module mkFIFO1ToN (FIFO1ToN_IFC#(n, t)) provisos (Bits#(t, a__));
    let fifo <- mkPipelineFIFOF;
    PulseWire deq_pulse <- mkPulseWireOR;
    rule deq if (deq_pulse);
        fifo.deq();
    endrule

    function create_interface(i); 
        return interface SendCommit#(t);
            method Action ack();
                if (fifo.notEmpty &&& fromInteger(i) == fifo.first().fst) begin
                    deq_pulse.send();
                end
            endmethod 

            method t dataout() if (fromInteger(i) == fifo.first().fst);
                return fifo.first().snd;
            endmethod 
        endinterface;
    endfunction 

    interface FIFOF in = fifo;
    interface outputs = genWith(create_interface);
endmodule


module mkTest (Empty);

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