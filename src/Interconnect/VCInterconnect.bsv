import FIFOF::*;
import Vector::*;
import List::*;
import Connectable::*;
import SpecialFIFOs::*;
import ConfigReg::*;
import FShow::*;
import GetPut::*;
import StmtFSM::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_INTERCONNECT
`define DEBUG_VC_DISPLAY(args) $display args
`else
`define DEBUG_VC_DISPLAY(args) if (False) $display args
`endif

function Bool vc_data_is_credit_free(ChannelMessageBits data);
    ChannelMessage cm = unpack(data);
    Bool is_credit_free = False;
    if (cm.body matches tagged Tag_Terminate .canc)
        is_credit_free = True;
    else if (cm.body matches tagged Tag_Unblock .unblock)
        is_credit_free = True;
    return is_credit_free;
endfunction

// ============================================================================
// Debug display helper – wraps fshow(ChannelMessage) behind a synthesis boundary
// so the expensive elaboration only happens once.
// ============================================================================

interface VCDebugDisplayIfc;
    method Action log_cu_to_ic(ChannelMessageBits data, UInt#(64) cc, Bit#(4) port_id, Int#(32) src_x, Int#(32) src_y, Int#(32) x, Int#(32) y);
    method Action log_ic_to_cu(ChannelMessageBits data, UInt#(64) cc, Bit#(4) port_id, Int#(32) src_x, Int#(32) src_y, Int#(32) x, Int#(32) y);
    method Action log_cannot_enqueue(UInt#(64) cc, Int#(32) x, Int#(32) y, Bit#(4) port_id);
endinterface

(* synthesize *)
module mkVCDebugDisplay(VCDebugDisplayIfc);
    method Action log_cu_to_ic(ChannelMessageBits data, UInt#(64) cc, Bit#(4) port_id, Int#(32) src_x, Int#(32) src_y, Int#(32) x, Int#(32) y);
        ChannelMessage cm = unpack(data);
        $display("[CC: %d] CU -> VC Interconnect [Port %d] (%0d, %0d) to (%0d, %0d): Flit: ", cc, port_id, src_x, src_y, x, y, fshow(cm));
    endmethod
    method Action log_ic_to_cu(ChannelMessageBits data, UInt#(64) cc, Bit#(4) port_id, Int#(32) src_x, Int#(32) src_y, Int#(32) x, Int#(32) y);
        ChannelMessage cm = unpack(data);
        $display("[CC: %d] VC Interconnect -> CU [Port %d] (%0d, %0d) to (%0d, %0d): Flit: ", cc, port_id, src_x, src_y, x, y, fshow(cm));
    endmethod
    method Action log_cannot_enqueue(UInt#(64) cc, Int#(32) x, Int#(32) y, Bit#(4) port_id);
        // $display("[CC: %d] VC Input Unit at (%0d, %0d, %0d) cannot enqueue", cc, x, y, port_id);
    endmethod
endmodule

// ============================================================================
// VCRouter: XY router with per-VC buffering.
// Dequeues are decoupled via PulseWires so all into_* methods are CF with
// each other, enabling full parallel routing in every direction.
// ============================================================================

interface VCRouterIfc#(type data_t, numeric type num_vcs);
    interface SendCommit#(VCFlit#(data_t)) out_top;
    interface SendCommit#(VCFlit#(data_t)) out_bottom;
    interface SendCommit#(VCFlit#(data_t)) out_left;
    interface SendCommit#(VCFlit#(data_t)) out_right;
    interface SendCommit#(VCFlit#(data_t)) out_ext_0;
    interface SendCommit#(VCFlit#(data_t)) out_ext_1;
    interface SendCommit#(VCFlit#(data_t)) out_ext_2;
    interface SendCommit#(VCFlit#(data_t)) out_ext_3;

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

    // 20 input FIFOs: 4 dirs × 4 VCs each + 4 ext
    // mkFIFOF (2-element, deq CF enq) so RDY_put is not combinationally
    // affected by ack-triggered dequeues, breaking the mesh cycle.
    FIFOF#(VCFlit#(data_t)) t0 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) t1 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) t2 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) t3 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) b0 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) b1 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) b2 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) b3 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) l0 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) l1 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) l2 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) l3 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) r0 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) r1 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) r2 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) r3 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) e0 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) e1 <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) e2 <- mkFIFOF; FIFOF#(VCFlit#(data_t)) e3 <- mkFIFOF;

    // PulseWireOR allows multiple senders per cycle (send CF send), so
    // into_* methods sharing the same input FIFO have zero scheduling conflicts.
    PulseWire t0_deq <- mkPulseWireOR; PulseWire t1_deq <- mkPulseWireOR;
    PulseWire t2_deq <- mkPulseWireOR; PulseWire t3_deq <- mkPulseWireOR;
    PulseWire b0_deq <- mkPulseWireOR; PulseWire b1_deq <- mkPulseWireOR;
    PulseWire b2_deq <- mkPulseWireOR; PulseWire b3_deq <- mkPulseWireOR;
    PulseWire l0_deq <- mkPulseWireOR; PulseWire l1_deq <- mkPulseWireOR;
    PulseWire l2_deq <- mkPulseWireOR; PulseWire l3_deq <- mkPulseWireOR;
    PulseWire r0_deq <- mkPulseWireOR; PulseWire r1_deq <- mkPulseWireOR;
    PulseWire r2_deq <- mkPulseWireOR; PulseWire r3_deq <- mkPulseWireOR;
    PulseWire e0_deq <- mkPulseWireOR; PulseWire e1_deq <- mkPulseWireOR;
    PulseWire e2_deq <- mkPulseWireOR; PulseWire e3_deq <- mkPulseWireOR;

    (* fire_when_enabled *) rule do_deq_t0 if (t0_deq); t0.deq; endrule
    (* fire_when_enabled *) rule do_deq_t1 if (t1_deq); t1.deq; endrule
    (* fire_when_enabled *) rule do_deq_t2 if (t2_deq); t2.deq; endrule
    (* fire_when_enabled *) rule do_deq_t3 if (t3_deq); t3.deq; endrule
    (* fire_when_enabled *) rule do_deq_b0 if (b0_deq); b0.deq; endrule
    (* fire_when_enabled *) rule do_deq_b1 if (b1_deq); b1.deq; endrule
    (* fire_when_enabled *) rule do_deq_b2 if (b2_deq); b2.deq; endrule
    (* fire_when_enabled *) rule do_deq_b3 if (b3_deq); b3.deq; endrule
    (* fire_when_enabled *) rule do_deq_l0 if (l0_deq); l0.deq; endrule
    (* fire_when_enabled *) rule do_deq_l1 if (l1_deq); l1.deq; endrule
    (* fire_when_enabled *) rule do_deq_l2 if (l2_deq); l2.deq; endrule
    (* fire_when_enabled *) rule do_deq_l3 if (l3_deq); l3.deq; endrule
    (* fire_when_enabled *) rule do_deq_r0 if (r0_deq); r0.deq; endrule
    (* fire_when_enabled *) rule do_deq_r1 if (r1_deq); r1.deq; endrule
    (* fire_when_enabled *) rule do_deq_r2 if (r2_deq); r2.deq; endrule
    (* fire_when_enabled *) rule do_deq_r3 if (r3_deq); r3.deq; endrule
    rule do_deq_e0 if (e0_deq); e0.deq; endrule
    rule do_deq_e1 if (e1_deq); e1.deq; endrule
    rule do_deq_e2 if (e2_deq); e2.deq; endrule
    rule do_deq_e3 if (e3_deq); e3.deq; endrule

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

    // ---- Output RWires: data + source-FIFO selector per output direction ----
    // FIFO index encoding: t=0..3, b=4..7, l=8..11, r=12..15, e=16..19
    RWire#(VCFlit#(data_t)) out_top_rw <- mkRWire;    RWire#(Bit#(5)) out_top_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_bottom_rw <- mkRWire;  RWire#(Bit#(5)) out_bottom_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_left_rw <- mkRWire;    RWire#(Bit#(5)) out_left_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_right_rw <- mkRWire;   RWire#(Bit#(5)) out_right_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext0_rw <- mkRWire;    RWire#(Bit#(5)) out_ext0_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext1_rw <- mkRWire;    RWire#(Bit#(5)) out_ext1_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext2_rw <- mkRWire;    RWire#(Bit#(5)) out_ext2_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext3_rw <- mkRWire;    RWire#(Bit#(5)) out_ext3_sel <- mkRWire;

    function Action dispatch_deq(Bit#(5) sel) =
        action
            case (sel)
                0: t0_deq.send;  1: t1_deq.send;  2: t2_deq.send;  3: t3_deq.send;
                4: b0_deq.send;  5: b1_deq.send;  6: b2_deq.send;  7: b3_deq.send;
                8: l0_deq.send;  9: l1_deq.send;  10: l2_deq.send; 11: l3_deq.send;
                12: r0_deq.send; 13: r1_deq.send; 14: r2_deq.send; 15: r3_deq.send;
                16: e0_deq.send; 17: e1_deq.send; 18: e2_deq.send; 19: e3_deq.send;
            endcase
        endaction;

    // ---- Routing rules: present flit on RWire + record source index ----
    (* fire_when_enabled *)
    rule route_to_top if (
        ne(b0,gT)||ne(b1,gT)||ne(b2,gT)||ne(b3,gT)||
        ne(l0,gT)||ne(l1,gT)||ne(l2,gT)||ne(l3,gT)||
        ne(r0,gT)||ne(r1,gT)||ne(r2,gT)||ne(r3,gT)||
        ne(e0,gT)||ne(e1,gT)||ne(e2,gT)||ne(e3,gT)
    );
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(b0,gT)) begin d=b0.first; s=4;  end
        else if (ne(l0,gT)) begin d=l0.first; s=8;  end
        else if (ne(r0,gT)) begin d=r0.first; s=12; end
        else if (ne(e0,gT)) begin d=e0.first; s=16; end
        else if (ne(b1,gT)) begin d=b1.first; s=5;  end
        else if (ne(l1,gT)) begin d=l1.first; s=9;  end
        else if (ne(r1,gT)) begin d=r1.first; s=13; end
        else if (ne(e1,gT)) begin d=e1.first; s=17; end
        else if (ne(b2,gT)) begin d=b2.first; s=6;  end
        else if (ne(l2,gT)) begin d=l2.first; s=10; end
        else if (ne(r2,gT)) begin d=r2.first; s=14; end
        else if (ne(e2,gT)) begin d=e2.first; s=18; end
        else if (ne(b3,gT)) begin d=b3.first; s=7;  end
        else if (ne(l3,gT)) begin d=l3.first; s=11; end
        else if (ne(r3,gT)) begin d=r3.first; s=15; end
        else if (ne(e3,gT)) begin d=e3.first; s=19; end
        out_top_rw.wset(d);
        out_top_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_bottom if (
        ne(t0,gB)||ne(t1,gB)||ne(t2,gB)||ne(t3,gB)||
        ne(l0,gB)||ne(l1,gB)||ne(l2,gB)||ne(l3,gB)||
        ne(r0,gB)||ne(r1,gB)||ne(r2,gB)||ne(r3,gB)||
        ne(e0,gB)||ne(e1,gB)||ne(e2,gB)||ne(e3,gB)
    );
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(t0,gB)) begin d=t0.first; s=0;  end
        else if (ne(l0,gB)) begin d=l0.first; s=8;  end
        else if (ne(r0,gB)) begin d=r0.first; s=12; end
        else if (ne(e0,gB)) begin d=e0.first; s=16; end
        else if (ne(t1,gB)) begin d=t1.first; s=1;  end
        else if (ne(l1,gB)) begin d=l1.first; s=9;  end
        else if (ne(r1,gB)) begin d=r1.first; s=13; end
        else if (ne(e1,gB)) begin d=e1.first; s=17; end
        else if (ne(t2,gB)) begin d=t2.first; s=2;  end
        else if (ne(l2,gB)) begin d=l2.first; s=10; end
        else if (ne(r2,gB)) begin d=r2.first; s=14; end
        else if (ne(e2,gB)) begin d=e2.first; s=18; end
        else if (ne(t3,gB)) begin d=t3.first; s=3;  end
        else if (ne(l3,gB)) begin d=l3.first; s=11; end
        else if (ne(r3,gB)) begin d=r3.first; s=15; end
        else if (ne(e3,gB)) begin d=e3.first; s=19; end
        out_bottom_rw.wset(d);
        out_bottom_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_left if (
        ne(r0,gL)||ne(r1,gL)||ne(r2,gL)||ne(r3,gL)||
        ne(e0,gL)||ne(e1,gL)||ne(e2,gL)||ne(e3,gL)
    );
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(r0,gL)) begin d=r0.first; s=12; end
        else if (ne(e0,gL)) begin d=e0.first; s=16; end
        else if (ne(r1,gL)) begin d=r1.first; s=13; end
        else if (ne(e1,gL)) begin d=e1.first; s=17; end
        else if (ne(r2,gL)) begin d=r2.first; s=14; end
        else if (ne(e2,gL)) begin d=e2.first; s=18; end
        else if (ne(r3,gL)) begin d=r3.first; s=15; end
        else if (ne(e3,gL)) begin d=e3.first; s=19; end
        out_left_rw.wset(d);
        out_left_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_right if (
        ne(l0,gR)||ne(l1,gR)||ne(l2,gR)||ne(l3,gR)||
        ne(e0,gR)||ne(e1,gR)||ne(e2,gR)||ne(e3,gR)
    );
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(l0,gR)) begin d=l0.first; s=8;  end
        else if (ne(e0,gR)) begin d=e0.first; s=16; end
        else if (ne(l1,gR)) begin d=l1.first; s=9;  end
        else if (ne(e1,gR)) begin d=e1.first; s=17; end
        else if (ne(l2,gR)) begin d=l2.first; s=10; end
        else if (ne(e2,gR)) begin d=e2.first; s=18; end
        else if (ne(l3,gR)) begin d=l3.first; s=11; end
        else if (ne(e3,gR)) begin d=e3.first; s=19; end
        out_right_rw.wset(d);
        out_right_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_0 if (ne(l0,gE)||ne(r0,gE)||ne(t0,gE)||ne(b0,gE)||ne(e0,gE));
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(l0,gE)) begin d=l0.first; s=8;  end
        else if (ne(r0,gE)) begin d=r0.first; s=12; end
        else if (ne(t0,gE)) begin d=t0.first; s=0;  end
        else if (ne(b0,gE)) begin d=b0.first; s=4;  end
        else if (ne(e0,gE)) begin d=e0.first; s=16; end
        out_ext0_rw.wset(d);
        out_ext0_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_1 if (ne(l1,gE)||ne(r1,gE)||ne(t1,gE)||ne(b1,gE)||ne(e1,gE));
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(l1,gE)) begin d=l1.first; s=9;  end
        else if (ne(r1,gE)) begin d=r1.first; s=13; end
        else if (ne(t1,gE)) begin d=t1.first; s=1;  end
        else if (ne(b1,gE)) begin d=b1.first; s=5;  end
        else if (ne(e1,gE)) begin d=e1.first; s=17; end
        out_ext1_rw.wset(d);
        out_ext1_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_2 if (ne(l2,gE)||ne(r2,gE)||ne(t2,gE)||ne(b2,gE)||ne(e2,gE));
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(l2,gE)) begin d=l2.first; s=10; end
        else if (ne(r2,gE)) begin d=r2.first; s=14; end
        else if (ne(t2,gE)) begin d=t2.first; s=2;  end
        else if (ne(b2,gE)) begin d=b2.first; s=6;  end
        else if (ne(e2,gE)) begin d=e2.first; s=18; end
        out_ext2_rw.wset(d);
        out_ext2_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_3 if (ne(l3,gE)||ne(r3,gE)||ne(t3,gE)||ne(b3,gE)||ne(e3,gE));
        VCFlit#(data_t) d = ?; Bit#(5) s = ?;
        if      (ne(l3,gE)) begin d=l3.first; s=11; end
        else if (ne(r3,gE)) begin d=r3.first; s=15; end
        else if (ne(t3,gE)) begin d=t3.first; s=3;  end
        else if (ne(b3,gE)) begin d=b3.first; s=7;  end
        else if (ne(e3,gE)) begin d=e3.first; s=19; end
        out_ext3_rw.wset(d);
        out_ext3_sel.wset(s);
    endrule

    // ---- SendCommit output interfaces ----
    interface SendCommit out_top;
        method VCFlit#(data_t) dataout() if (isValid(out_top_rw.wget));
            return fromMaybe(?, out_top_rw.wget);
        endmethod
        method Action ack();
            if (out_top_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_bottom;
        method VCFlit#(data_t) dataout() if (isValid(out_bottom_rw.wget));
            return fromMaybe(?, out_bottom_rw.wget);
        endmethod
        method Action ack();
            if (out_bottom_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_left;
        method VCFlit#(data_t) dataout() if (isValid(out_left_rw.wget));
            return fromMaybe(?, out_left_rw.wget);
        endmethod
        method Action ack();
            if (out_left_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_right;
        method VCFlit#(data_t) dataout() if (isValid(out_right_rw.wget));
            return fromMaybe(?, out_right_rw.wget);
        endmethod
        method Action ack();
            if (out_right_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_ext_0;
        method VCFlit#(data_t) dataout() if (isValid(out_ext0_rw.wget));
            return fromMaybe(?, out_ext0_rw.wget);
        endmethod
        method Action ack();
            if (out_ext0_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_ext_1;
        method VCFlit#(data_t) dataout() if (isValid(out_ext1_rw.wget));
            return fromMaybe(?, out_ext1_rw.wget);
        endmethod
        method Action ack();
            if (out_ext1_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_ext_2;
        method VCFlit#(data_t) dataout() if (isValid(out_ext2_rw.wget));
            return fromMaybe(?, out_ext2_rw.wget);
        endmethod
        method Action ack();
            if (out_ext2_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    interface SendCommit out_ext_3;
        method VCFlit#(data_t) dataout() if (isValid(out_ext3_rw.wget));
            return fromMaybe(?, out_ext3_rw.wget);
        endmethod
        method Action ack();
            if (out_ext3_sel.wget matches tagged Valid .s) dispatch_deq(s);
        endmethod
    endinterface

    method Action put_top(VCFlit#(data_t) flit)    = enq_by_vc(t0,t1,t2,t3, flit);
    method Action put_bottom(VCFlit#(data_t) flit) = enq_by_vc(b0,b1,b2,b3, flit);
    method Action put_left(VCFlit#(data_t) flit)   = enq_by_vc(l0,l1,l2,l3, flit);
    method Action put_right(VCFlit#(data_t) flit)  = enq_by_vc(r0,r1,r2,r3, flit);

    interface ext_in = cons(e0, cons(e1, cons(e2, cons(e3, nil))));
endmodule

(* synthesize *)
module mkVCChannelMessageRouter#(UInt#(32) x, UInt#(32) y) (VCRouterIfc#(ChannelMessageBits, 4));
    let r <- mkVCRouter4(x, y);
    return r;
endmodule

(* synthesize *)
module mkVCCreditRouter#(UInt#(32) x, UInt#(32) y) (VCRouterIfc#(Credit, 4));
    let r <- mkVCRouter4(x, y);
    return r;
endmodule

// ============================================================================
// VCInputUnit
// ============================================================================

interface VCInputUnitIfc;
    method ActionValue#(VCDataFlit) get_next();
    method Action put_credit(VCCreditFlit credit);
    interface RecvCommit#(DataWithTarget) recv;
    method UInt#(32) stats_blocked_count;
endinterface

module mkVCInputUnit#(Integer initial_credit, Int#(32) x, Int#(32) y, VCID vc_id, Bit#(4) port_id) (VCInputUnitIfc);
    XLoc xl = unpack(truncate(pack(x)));
    YLoc yl = unpack(truncate(pack(y)));

    Wire#(DataWithTarget) data_attached <- mkWire;
    Wire#(Bool) accepted <- mkDWire(False);
    FIFOF#(DataWithTarget) data_in <- mkPipelineFIFOF;
    Reg#(CreditCount) credit_reg[2] <- mkCReg(2, fromInteger(initial_credit));
    Reg#(Maybe#(Tuple2#(XLoc, YLoc))) last_target <- mkReg(tagged Invalid);

    VCDebugDisplayIfc dbg <- mkVCDebugDisplay;

    Reg#(UInt#(32)) stats_blocked <- mkConfigReg(0);

    Bool is_non_zero_dest = (data_attached.x != 0 || data_attached.y != 0);
    Bool is_credit_relevant = (x != 0 || y != 0) && is_non_zero_dest && !vc_data_is_credit_free(data_attached.data);

    Bool is_new_target = False;
    if (is_credit_relevant &&& last_target matches tagged Valid {.lx, .ly})
        is_new_target = (lx != data_attached.x || ly != data_attached.y);

    rule handle_input if (credit_reg[1] > 0 || (x == 0 && y == 0) || !is_non_zero_dest || vc_data_is_credit_free(data_attached.data) || is_new_target);
        // `ifdef DEBUG_INTERCONNECT
        let t <- get_time();
        dbg.log_cu_to_ic(data_attached.data, t, port_id, x, y, unpack(zeroExtend(pack(data_attached.x))), unpack(zeroExtend(pack(data_attached.y))));
        // `endif
        if (is_credit_relevant) begin
            if (is_new_target) begin
                credit_reg[1] <= fromInteger(initial_credit) - 1;
                last_target <= tagged Valid tuple2(data_attached.x, data_attached.y);
            end else begin
                credit_reg[1] <= credit_reg[1] - 1;
                last_target <= tagged Valid tuple2(data_attached.x, data_attached.y);
            end
        end
        data_in.enq(data_attached);
        accepted <= True;
    endrule

    // rule cannot_enqueue if (credit_reg[1] == 0 && (x != 0 || y != 0) && !is_new_target);
    //     `ifdef DEBUG_INTERCONNECT
    //     let t <- get_time();
    //     dbg.log_cannot_enqueue(t, x, y, port_id);
    //     `endif
    // endrule

    rule count_iu_blocked if (credit_reg[0] == 0 && (x != 0 || y != 0));
        if (`DEBUG_IC_STATS != 0) stats_blocked <= stats_blocked + 1;
    endrule

    method ActionValue#(VCDataFlit) get_next();
        data_in.deq;
        return VCDataFlit {
            vc: vc_id, data: data_in.first.data,
            src_x: xl, src_y: yl,
            x: data_in.first.x, y: data_in.first.y
        };
    endmethod

    method Action put_credit(VCCreditFlit credit);
        if ((x != 0 || y != 0) &&& (credit.src_x != 0 || credit.src_y != 0)) begin
            Bool accept_credit = True;
            if (last_target matches tagged Valid {.lx, .ly})
                accept_credit = (credit.src_x == lx && credit.src_y == ly);
            if (accept_credit)
                credit_reg[0] <= credit_reg[0] + 1;
        end
    endmethod

    interface RecvCommit recv;
        method Action datain(DataWithTarget data);
            data_attached <= data;
        endmethod
        method Bool accept();
            return accepted;
        endmethod
    endinterface

    method UInt#(32) stats_blocked_count = stats_blocked;
endmodule

// ============================================================================
// VCOutputUnit
// ============================================================================

interface VCOutputUnitIfc;
    method Action put(VCDataFlit data);
    method ActionValue#(VCCreditFlit) get_credit();
    interface SendCommit#(ChannelMessageBits) send;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_maybe;
    method UInt#(32) stats_starved_count;
    method UInt#(32) stats_delivered_count;
endinterface

module mkVCOutputUnit#(Int#(32) x, Int#(32) y, Integer num_credits, VCID vc_id, Bit#(4) port_id) (VCOutputUnitIfc);
    XLoc xl = unpack(truncate(pack(x)));
    YLoc yl = unpack(truncate(pack(y)));

    FIFOF#(VCCreditFlit) credit_fifo <- mkPipelineFIFOF;
    FIFOF#(VCDataFlit) data_out <- mkSizedBypassFIFOF(num_credits + 10);
    PulseWire ack_pulse <- mkPulseWire;

    Reg#(Bool) stats_active <- mkConfigReg(False);
    Reg#(UInt#(32)) stats_starved <- mkConfigReg(0);
    Reg#(UInt#(32)) stats_delivered <- mkConfigReg(0);

    `ifdef DEBUG_INTERCONNECT
    VCDebugDisplayIfc dbg <- mkVCDebugDisplay;
    `endif

    (* fire_when_enabled *)
    rule do_ack if (ack_pulse);
        let data = data_out.first;
        `ifdef DEBUG_INTERCONNECT
        let t <- get_time();
        dbg.log_ic_to_cu(data.data, t, port_id, unpack(zeroExtend(pack(data.src_x))), unpack(zeroExtend(pack(data.src_y))), x, y);
        `endif
        data_out.deq;
        if (!vc_data_is_credit_free(data.data))
            credit_fifo.enq(VCCreditFlit {
                vc: vc_id, src_x: xl, src_y: yl,
                x: data.src_x, y: data.src_y, data: ?
            });
        stats_active <= True;
        stats_delivered <= stats_delivered + 1;
    endrule

    rule count_ou_starved if (stats_active && !data_out.notEmpty);
        stats_starved <= stats_starved + 1;
    endrule

    method Action put(VCDataFlit data) = data_out.enq(data);

    method ActionValue#(VCCreditFlit) get_credit();
        credit_fifo.deq;
        return credit_fifo.first;
    endmethod

    interface SendCommit send;
        method ChannelMessageBits dataout() if (data_out.notEmpty && credit_fifo.notFull);
            return data_out.first.data;
        endmethod
        method Action ack();
            if (data_out.notEmpty && credit_fifo.notFull)
                ack_pulse.send();
        endmethod
    endinterface

    interface SendCommit send_maybe;
        method Maybe#(ChannelMessageBits) dataout();
            if (data_out.notEmpty && credit_fifo.notFull)
                return tagged Valid data_out.first.data;
            else
                return tagged Invalid;
        endmethod
        method Action ack();
            if (data_out.notEmpty && credit_fifo.notFull)
                ack_pulse.send();
        endmethod
    endinterface

    method UInt#(32) stats_starved_count = stats_starved;
    method UInt#(32) stats_delivered_count = stats_delivered;
endmodule

// ============================================================================
// VCInterconnect
// ============================================================================

interface VCInterconnectIfc#(numeric type width, numeric type height, numeric type num_ports);
    interface Vector#(height, Vector#(width, Vector#(num_ports, RecvCommit#(DataWithTarget)))) recv;
    interface Vector#(height, Vector#(width, Vector#(num_ports, SendCommit#(ChannelMessageBits)))) get;
    interface Vector#(height, Vector#(width, Vector#(num_ports, SendCommit#(Maybe#(ChannelMessageBits))))) get_maybe;
endinterface

module mkVCInterconnect#(Integer initial_credit) (VCInterconnectIfc#(width, height, num_ports))
    provisos (Add#(1, _a, num_ports), Add#(num_ports, 0, 4));

    Int#(32) nports = fromInteger(valueOf(num_ports));

    Vector#(height, Vector#(width, Vector#(num_ports, VCInputUnitIfc))) input_units = newVector;
    Vector#(height, Vector#(width, Vector#(num_ports, VCOutputUnitIfc))) output_units = newVector;
    Vector#(height, Vector#(width, VCRouterIfc#(ChannelMessageBits, num_ports))) data_routers = newVector;
    Vector#(height, Vector#(width, VCRouterIfc#(Credit, num_ports))) credit_routers = newVector;

    // IC stats: link utilization counters
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) right_util = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) left_util = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) down_util = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) up_util = newVector;
    Vector#(height, Vector#(width, Vector#(num_ports, Reg#(UInt#(32))))) ext_util = newVector;
    Reg#(UInt#(32)) stats_cycle <- mkConfigReg(0);

    for (Integer sy = 0; sy < valueOf(height); sy = sy + 1)
        for (Integer sx = 0; sx < valueOf(width); sx = sx + 1) begin
            right_util[sy][sx] <- mkConfigReg(0);
            left_util[sy][sx] <- mkConfigReg(0);
            down_util[sy][sx] <- mkConfigReg(0);
            up_util[sy][sx] <- mkConfigReg(0);
            for (Integer sp = 0; sp < valueOf(num_ports); sp = sp + 1)
                ext_util[sy][sx][sp] <- mkConfigReg(0);
        end

    for (Int#(32) y = 0; y < fromInteger(valueOf(height)); y = y + 1) begin
        for (Int#(32) x = 0; x < fromInteger(valueOf(width)); x = x + 1) begin
            data_routers[y][x] <- mkVCChannelMessageRouter(unpack(pack(x)), unpack(pack(y)));
            credit_routers[y][x] <- mkVCCreditRouter(unpack(pack(x)), unpack(pack(y)));

            for (Int#(32) p = 0; p < nports; p = p + 1) begin
                VCID vc = truncate(pack(p));
                Bit#(4) pid = truncate(pack(p));
                input_units[y][x][p] <- mkVCInputUnit(initial_credit, x, y, vc, pid);
                output_units[y][x][p] <- mkVCOutputUnit(x, y, initial_credit, vc, pid);

                // InputUnit -> data router ext_in[p] (enq)
                rule connect_iu_to_dr;
                    let flit <- input_units[y][x][p].get_next();
                    data_routers[y][x].ext_in[p].enq(flit);
                endrule

                // OutputUnit credit -> credit router ext_in[p]
                rule connect_credit_out;
                    let cr <- output_units[y][x][p].get_credit();
                    credit_routers[y][x].ext_in[p].enq(cr);
                endrule
            end

            // Ext output: data router -> output units (SendCommit protocol)
            rule dr_to_ou_0;
                let f = data_routers[y][x].out_ext_0.dataout(); data_routers[y][x].out_ext_0.ack(); output_units[y][x][0].put(f);
                if (`DEBUG_IC_STATS != 0) ext_util[y][x][0] <= ext_util[y][x][0] + 1;
            endrule
            rule dr_to_ou_1;
                let f = data_routers[y][x].out_ext_1.dataout(); data_routers[y][x].out_ext_1.ack(); output_units[y][x][1].put(f);
                if (`DEBUG_IC_STATS != 0) ext_util[y][x][1] <= ext_util[y][x][1] + 1;
            endrule
            rule dr_to_ou_2;
                let f = data_routers[y][x].out_ext_2.dataout(); data_routers[y][x].out_ext_2.ack(); output_units[y][x][2].put(f);
                if (`DEBUG_IC_STATS != 0) ext_util[y][x][2] <= ext_util[y][x][2] + 1;
            endrule
            rule dr_to_ou_3;
                let f = data_routers[y][x].out_ext_3.dataout(); data_routers[y][x].out_ext_3.ack(); output_units[y][x][3].put(f);
                if (`DEBUG_IC_STATS != 0) ext_util[y][x][3] <= ext_util[y][x][3] + 1;
            endrule

            // Ext output: credit router -> input units (SendCommit protocol)
            rule cr_to_iu_0; let f = credit_routers[y][x].out_ext_0.dataout(); credit_routers[y][x].out_ext_0.ack(); input_units[y][x][0].put_credit(f); endrule
            rule cr_to_iu_1; let f = credit_routers[y][x].out_ext_1.dataout(); credit_routers[y][x].out_ext_1.ack(); input_units[y][x][1].put_credit(f); endrule
            rule cr_to_iu_2; let f = credit_routers[y][x].out_ext_2.dataout(); credit_routers[y][x].out_ext_2.ack(); input_units[y][x][2].put_credit(f); endrule
            rule cr_to_iu_3; let f = credit_routers[y][x].out_ext_3.dataout(); credit_routers[y][x].out_ext_3.ack(); input_units[y][x][3].put_credit(f); endrule
        end
    end

    // Horizontal connections
    for (Int#(32) y = 0; y < fromInteger(valueOf(height)); y = y + 1) begin
        for (Int#(32) x = 0; x < fromInteger(valueOf(width)) - 1; x = x + 1) begin
            rule connect_data_right;
                let f = data_routers[y][x].out_right.dataout();
                data_routers[y][x].out_right.ack();
                data_routers[y][x+1].put_left(f);
                if (`DEBUG_IC_STATS != 0) right_util[y][x] <= right_util[y][x] + 1;
            endrule
            rule connect_data_left;
                let f = data_routers[y][x+1].out_left.dataout();
                data_routers[y][x+1].out_left.ack();
                data_routers[y][x].put_right(f);
                if (`DEBUG_IC_STATS != 0) left_util[y][x+1] <= left_util[y][x+1] + 1;
            endrule
            rule connect_credit_right;
                let f = credit_routers[y][x].out_right.dataout();
                credit_routers[y][x].out_right.ack();
                credit_routers[y][x+1].put_left(f);
            endrule
            rule connect_credit_left;
                let f = credit_routers[y][x+1].out_left.dataout();
                credit_routers[y][x+1].out_left.ack();
                credit_routers[y][x].put_right(f);
            endrule
        end
    end

    // Vertical connections
    for (Int#(32) y = 0; y < fromInteger(valueOf(height)) - 1; y = y + 1) begin
        for (Int#(32) x = 0; x < fromInteger(valueOf(width)); x = x + 1) begin
            rule connect_data_down;
                let f = data_routers[y][x].out_bottom.dataout();
                data_routers[y][x].out_bottom.ack();
                data_routers[y+1][x].put_top(f);
                if (`DEBUG_IC_STATS != 0) down_util[y][x] <= down_util[y][x] + 1;
            endrule
            rule connect_data_up;
                let f = data_routers[y+1][x].out_top.dataout();
                data_routers[y+1][x].out_top.ack();
                data_routers[y][x].put_bottom(f);
                if (`DEBUG_IC_STATS != 0) up_util[y+1][x] <= up_util[y+1][x] + 1;
            endrule
            rule connect_credit_down;
                let f = credit_routers[y][x].out_bottom.dataout();
                credit_routers[y][x].out_bottom.ack();
                credit_routers[y+1][x].put_top(f);
            endrule
            rule connect_credit_up;
                let f = credit_routers[y+1][x].out_top.dataout();
                credit_routers[y+1][x].out_top.ack();
                credit_routers[y][x].put_bottom(f);
            endrule
        end
    end

    // IC stats: periodic dump
    rule ic_stats_tick if (`DEBUG_IC_STATS != 0);
        stats_cycle <= stats_cycle + 1;
        if ((stats_cycle % 256) == 0) begin
            for (Integer iy = 0; iy < valueOf(height); iy = iy + 1)
                for (Integer ix = 0; ix < valueOf(width); ix = ix + 1) begin
                    $display("[IC_STATS CC:%0d] LINK %0d %0d R:%0d L:%0d D:%0d U:%0d E0:%0d E1:%0d E2:%0d E3:%0d",
                        stats_cycle, ix, iy,
                        right_util[iy][ix], left_util[iy][ix],
                        down_util[iy][ix], up_util[iy][ix],
                        ext_util[iy][ix][0], ext_util[iy][ix][1],
                        ext_util[iy][ix][2], ext_util[iy][ix][3]);
                    for (Integer ip = 0; ip < valueOf(num_ports); ip = ip + 1) begin
                        $display("[IC_STATS CC:%0d] OUTPUT %0d %0d %0d STARVED:%0d DELIVERED:%0d",
                            stats_cycle, ix, iy, ip,
                            output_units[iy][ix][ip].stats_starved_count,
                            output_units[iy][ix][ip].stats_delivered_count);
                        $display("[IC_STATS CC:%0d] INPUT %0d %0d %0d BLOCKED:%0d",
                            stats_cycle, ix, iy, ip,
                            input_units[iy][ix][ip].stats_blocked_count);
                    end
                end
        end
    endrule

    function RecvCommit#(DataWithTarget) do_recv(VCInputUnitIfc u) = u.recv;
    function SendCommit#(ChannelMessageBits) do_send(VCOutputUnitIfc u) = u.send;
    function SendCommit#(Maybe#(ChannelMessageBits)) do_send_maybe(VCOutputUnitIfc u) = u.send_maybe;

    interface recv = map(map(map(do_recv)), input_units);
    interface get = map(map(map(do_send)), output_units);
    interface get_maybe = map(map(map(do_send_maybe)), output_units);
endmodule
