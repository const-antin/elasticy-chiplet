package build_bitvector_router_only;

import FIFOF::*;
import Vector::*;
import List::*;
import SpecialFIFOs::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;

typedef Bit#(SizeOf#(ChannelMessage)) FlatChannelMessage;

interface VCRouterIfc#(type data_t, numeric type num_vcs);
    method ActionValue#(VCFlit#(data_t)) into_top();
    method ActionValue#(VCFlit#(data_t)) into_bottom();
    method ActionValue#(VCFlit#(data_t)) into_left();
    method ActionValue#(VCFlit#(data_t)) into_right();
    method ActionValue#(VCFlit#(data_t)) into_ext_0();
    method ActionValue#(VCFlit#(data_t)) into_ext_1();
    method ActionValue#(VCFlit#(data_t)) into_ext_2();
    method ActionValue#(VCFlit#(data_t)) into_ext_3();

    method Action put_top(VCFlit#(data_t) flit);
    method Action put_bottom(VCFlit#(data_t) flit);
    method Action put_left(VCFlit#(data_t) flit);
    method Action put_right(VCFlit#(data_t) flit);

    interface Vector#(num_vcs, FIFOF#(VCFlit#(data_t))) ext_in;
endinterface

module mkVCRouter4#(UInt#(32) x_int, UInt#(32) y_int) (VCRouterIfc#(data_t, 4))
    provisos (Bits#(data_t, data_t_size));

    XLoc x_loc = truncate(x_int);
    YLoc y_loc = truncate(y_int);

    FIFOF#(VCFlit#(data_t)) t0 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) t1 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) t2 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) t3 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) b0 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) b1 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) b2 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) b3 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) l0 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) l1 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) l2 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) l3 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) r0 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) r1 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) r2 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) r3 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) e0 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) e1 <- mkPipelineFIFOF;
    FIFOF#(VCFlit#(data_t)) e2 <- mkPipelineFIFOF; FIFOF#(VCFlit#(data_t)) e3 <- mkPipelineFIFOF;

    function Bool gT(VCFlit#(data_t) f) = (f.x == x_loc && f.y < y_loc);
    function Bool gB(VCFlit#(data_t) f) = (f.x == x_loc && f.y > y_loc);
    function Bool gL(VCFlit#(data_t) f) = (f.x < x_loc);
    function Bool gR(VCFlit#(data_t) f) = (f.x > x_loc);
    function Bool gE(VCFlit#(data_t) f) = (f.x == x_loc && f.y == y_loc);

    function Bool ne(FIFOF#(VCFlit#(data_t)) fifo, function Bool chk(VCFlit#(data_t) f));
        return fifo.notEmpty && chk(fifo.first);
    endfunction

    function Action enq_by_vc(FIFOF#(VCFlit#(data_t)) f0, FIFOF#(VCFlit#(data_t)) f1,
                              FIFOF#(VCFlit#(data_t)) f2, FIFOF#(VCFlit#(data_t)) f3,
                              VCFlit#(data_t) flit);
        action
            if      (flit.vc == 0) f0.enq(flit);
            else if (flit.vc == 1) f1.enq(flit);
            else if (flit.vc == 2) f2.enq(flit);
            else                   f3.enq(flit);
        endaction
    endfunction

    method ActionValue#(VCFlit#(data_t)) into_top() if (
        ne(b0,gT)||ne(b1,gT)||ne(b2,gT)||ne(b3,gT)||
        ne(l0,gT)||ne(l1,gT)||ne(l2,gT)||ne(l3,gT)||
        ne(r0,gT)||ne(r1,gT)||ne(r2,gT)||ne(r3,gT)||
        ne(e0,gT)||ne(e1,gT)||ne(e2,gT)||ne(e3,gT)
    );
        VCFlit#(data_t) d = ?;
        if      (ne(b0,gT)) begin d=b0.first; b0.deq; end
        else if (ne(l0,gT)) begin d=l0.first; l0.deq; end
        else if (ne(r0,gT)) begin d=r0.first; r0.deq; end
        else if (ne(e0,gT)) begin d=e0.first; e0.deq; end
        else if (ne(b1,gT)) begin d=b1.first; b1.deq; end
        else if (ne(l1,gT)) begin d=l1.first; l1.deq; end
        else if (ne(r1,gT)) begin d=r1.first; r1.deq; end
        else if (ne(e1,gT)) begin d=e1.first; e1.deq; end
        else if (ne(b2,gT)) begin d=b2.first; b2.deq; end
        else if (ne(l2,gT)) begin d=l2.first; l2.deq; end
        else if (ne(r2,gT)) begin d=r2.first; r2.deq; end
        else if (ne(e2,gT)) begin d=e2.first; e2.deq; end
        else if (ne(b3,gT)) begin d=b3.first; b3.deq; end
        else if (ne(l3,gT)) begin d=l3.first; l3.deq; end
        else if (ne(r3,gT)) begin d=r3.first; r3.deq; end
        else if (ne(e3,gT)) begin d=e3.first; e3.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_bottom() if (
        ne(t0,gB)||ne(t1,gB)||ne(t2,gB)||ne(t3,gB)||
        ne(l0,gB)||ne(l1,gB)||ne(l2,gB)||ne(l3,gB)||
        ne(r0,gB)||ne(r1,gB)||ne(r2,gB)||ne(r3,gB)||
        ne(e0,gB)||ne(e1,gB)||ne(e2,gB)||ne(e3,gB)
    );
        VCFlit#(data_t) d = ?;
        if      (ne(t0,gB)) begin d=t0.first; t0.deq; end
        else if (ne(l0,gB)) begin d=l0.first; l0.deq; end
        else if (ne(r0,gB)) begin d=r0.first; r0.deq; end
        else if (ne(e0,gB)) begin d=e0.first; e0.deq; end
        else if (ne(t1,gB)) begin d=t1.first; t1.deq; end
        else if (ne(l1,gB)) begin d=l1.first; l1.deq; end
        else if (ne(r1,gB)) begin d=r1.first; r1.deq; end
        else if (ne(e1,gB)) begin d=e1.first; e1.deq; end
        else if (ne(t2,gB)) begin d=t2.first; t2.deq; end
        else if (ne(l2,gB)) begin d=l2.first; l2.deq; end
        else if (ne(r2,gB)) begin d=r2.first; r2.deq; end
        else if (ne(e2,gB)) begin d=e2.first; e2.deq; end
        else if (ne(t3,gB)) begin d=t3.first; t3.deq; end
        else if (ne(l3,gB)) begin d=l3.first; l3.deq; end
        else if (ne(r3,gB)) begin d=r3.first; r3.deq; end
        else if (ne(e3,gB)) begin d=e3.first; e3.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_left() if (
        ne(r0,gL)||ne(r1,gL)||ne(r2,gL)||ne(r3,gL)||
        ne(e0,gL)||ne(e1,gL)||ne(e2,gL)||ne(e3,gL)
    );
        VCFlit#(data_t) d = ?;
        if      (ne(r0,gL)) begin d=r0.first; r0.deq; end
        else if (ne(e0,gL)) begin d=e0.first; e0.deq; end
        else if (ne(r1,gL)) begin d=r1.first; r1.deq; end
        else if (ne(e1,gL)) begin d=e1.first; e1.deq; end
        else if (ne(r2,gL)) begin d=r2.first; r2.deq; end
        else if (ne(e2,gL)) begin d=e2.first; e2.deq; end
        else if (ne(r3,gL)) begin d=r3.first; r3.deq; end
        else if (ne(e3,gL)) begin d=e3.first; e3.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_right() if (
        ne(l0,gR)||ne(l1,gR)||ne(l2,gR)||ne(l3,gR)||
        ne(e0,gR)||ne(e1,gR)||ne(e2,gR)||ne(e3,gR)
    );
        VCFlit#(data_t) d = ?;
        if      (ne(l0,gR)) begin d=l0.first; l0.deq; end
        else if (ne(e0,gR)) begin d=e0.first; e0.deq; end
        else if (ne(l1,gR)) begin d=l1.first; l1.deq; end
        else if (ne(e1,gR)) begin d=e1.first; e1.deq; end
        else if (ne(l2,gR)) begin d=l2.first; l2.deq; end
        else if (ne(e2,gR)) begin d=e2.first; e2.deq; end
        else if (ne(l3,gR)) begin d=l3.first; l3.deq; end
        else if (ne(e3,gR)) begin d=e3.first; e3.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_ext_0() if (ne(l0,gE)||ne(r0,gE)||ne(t0,gE)||ne(b0,gE)||ne(e0,gE));
        VCFlit#(data_t) d = ?;
        if      (ne(l0,gE)) begin d=l0.first; l0.deq; end
        else if (ne(r0,gE)) begin d=r0.first; r0.deq; end
        else if (ne(t0,gE)) begin d=t0.first; t0.deq; end
        else if (ne(b0,gE)) begin d=b0.first; b0.deq; end
        else if (ne(e0,gE)) begin d=e0.first; e0.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_ext_1() if (ne(l1,gE)||ne(r1,gE)||ne(t1,gE)||ne(b1,gE)||ne(e1,gE));
        VCFlit#(data_t) d = ?;
        if      (ne(l1,gE)) begin d=l1.first; l1.deq; end
        else if (ne(r1,gE)) begin d=r1.first; r1.deq; end
        else if (ne(t1,gE)) begin d=t1.first; t1.deq; end
        else if (ne(b1,gE)) begin d=b1.first; b1.deq; end
        else if (ne(e1,gE)) begin d=e1.first; e1.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_ext_2() if (ne(l2,gE)||ne(r2,gE)||ne(t2,gE)||ne(b2,gE)||ne(e2,gE));
        VCFlit#(data_t) d = ?;
        if      (ne(l2,gE)) begin d=l2.first; l2.deq; end
        else if (ne(r2,gE)) begin d=r2.first; r2.deq; end
        else if (ne(t2,gE)) begin d=t2.first; t2.deq; end
        else if (ne(b2,gE)) begin d=b2.first; b2.deq; end
        else if (ne(e2,gE)) begin d=e2.first; e2.deq; end
        return d;
    endmethod

    method ActionValue#(VCFlit#(data_t)) into_ext_3() if (ne(l3,gE)||ne(r3,gE)||ne(t3,gE)||ne(b3,gE)||ne(e3,gE));
        VCFlit#(data_t) d = ?;
        if      (ne(l3,gE)) begin d=l3.first; l3.deq; end
        else if (ne(r3,gE)) begin d=r3.first; r3.deq; end
        else if (ne(t3,gE)) begin d=t3.first; t3.deq; end
        else if (ne(b3,gE)) begin d=b3.first; b3.deq; end
        else if (ne(e3,gE)) begin d=e3.first; e3.deq; end
        return d;
    endmethod

    method Action put_top(VCFlit#(data_t) flit)    = enq_by_vc(t0,t1,t2,t3, flit);
    method Action put_bottom(VCFlit#(data_t) flit) = enq_by_vc(b0,b1,b2,b3, flit);
    method Action put_left(VCFlit#(data_t) flit)   = enq_by_vc(l0,l1,l2,l3, flit);
    method Action put_right(VCFlit#(data_t) flit)  = enq_by_vc(r0,r1,r2,r3, flit);

    interface ext_in = cons(e0, cons(e1, cons(e2, cons(e3, nil))));
endmodule

(* synthesize *)
module mkBuildBitvectorRouter#(UInt#(32) x, UInt#(32) y) (VCRouterIfc#(FlatChannelMessage, 4));
    let r <- mkVCRouter4(x, y);
    return r;
endmodule

endpackage
