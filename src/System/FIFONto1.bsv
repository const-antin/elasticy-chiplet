import FIFOF::*;
import SpecialFIFOs::*;
import Vector::*;
import StmtFSM::*;
import CommitToFIFO::*;
import CommitIfc::*;
import Connectable::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_FIFONTO1 0
`define DEBUG_FIFONTO1_DISPLAY(args) (`DEBUG_FIFONTO1 != 0 ? $display args : noAction)

interface Commit_Nto1_IFC#(numeric type n, type t);
    interface Vector#(n, RecvCommit#(t)) inputs;

    interface FIFOF#(t) out;
    interface FIFOF#(Tuple2#(UInt#(TLog#(n)), t)) outWithIndex;
endinterface

// n to 1 FIFOF arbiter with priority to the first one that is not empty
module mkCommit_Nto1_CommitToFIFOF (Commit_Nto1_IFC#(n, t)) provisos (Bits#(t, a__), FShow#(t));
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
            `DEBUG_FIFONTO1_DISPLAY(("FIFONto1: clear not implemented"));
            $finish(-1);
        endmethod 

        method Action enq(t item);
            `DEBUG_FIFONTO1_DISPLAY(("FIFONto1: enq not implemented"));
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


interface FIFO_Nto1_IFC#(numeric type n, type t);
    interface Vector#(n, FIFOF#(t)) inputs_fifo;

    interface FIFOF#(t) out;
    interface FIFOF#(Tuple2#(UInt#(TLog#(n)), t)) outWithIndex;
endinterface

// n to 1 FIFOF arbiter with priority to the first one that is not empty
module mkFIFO_Nto1 (FIFO_Nto1_IFC#(n, t)) provisos (Bits#(t, a__), FShow#(t));

    // Input fifos must be mkPipelineFIFOF, NOT mkFIFOF. With mkFIFOF the
    // producer rule (reads notFull, calls enq) and the consumer of `out`
    // (reads notEmpty via first/deq) impose contradictory orderings, so bsc
    // declares them a static CONFLICT and picks the producer as more urgent.
    // A producer that keeps wanting to fire (e.g. a request flit parked at
    // the fabric egress while this fifo is full) then starves the drain rule
    // FOREVER and the arbiter wedges -- this deadlocked every program whose
    // units burst >2 scheduler requests on one port (Parallelize factor 4).
    // mkPipelineFIFOF sequences deq < enq, so drain-then-fill composes in a
    // single cycle and no conflict exists.
    Vector#(n, FIFOF#(t)) in <- replicateM(mkPipelineFIFOF);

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
            `DEBUG_FIFONTO1_DISPLAY(("FIFO_Nto1: clear not implemented"));
            $finish(-1);
        endmethod 

        method Action enq(t item);
            `DEBUG_FIFONTO1_DISPLAY(("FIFONto1: enq not implemented"));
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

    interface inputs_fifo = in;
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

interface Broadcast_1toN_IFC#(numeric type n, type t);
    interface FIFOF#(t) in;
    interface Vector#(n, SendCommit#(Maybe#(t))) outputs;
endinterface

module mkBroadcast_1toN (Broadcast_1toN_IFC#(n, t)) provisos (Bits#(t, a__));
    let fifo <- mkPipelineFIFOF;
    PulseWire deq_pulse <- mkPulseWireOR;
    rule do_deq if (deq_pulse);
        fifo.deq();
    endrule

    function create_interface(i);
        return interface SendCommit#(Maybe#(t));
            method Action ack();
                if (fifo.notEmpty) deq_pulse.send();
            endmethod
            method Maybe#(t) dataout();
                if (fifo.notEmpty)
                    return tagged Valid fifo.first();
                else
                    return tagged Invalid;
            endmethod
        endinterface;
    endfunction

    interface FIFOF in = fifo;
    interface outputs = genWith(create_interface);
endmodule