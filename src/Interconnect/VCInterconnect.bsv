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

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_IC_ORDER 0
`define DEBUG_IC_STATS 0
`include "DebugFlagsShared.bsv"
`include "DebugCommon.bsv"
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
    else if (cm.body matches tagged Tag_Request .rq)
        is_credit_free = True;
    else if (cm.body matches tagged Tag_Response .rsp)
        is_credit_free = True;
    return is_credit_free;
endfunction

// Privileged control traffic that must be delivered out-of-band (a dedicated
// egress lane) so it is never head-of-line blocked behind a stalled data flit.
// Only Tag_Response today; it is credit-free (see vc_data_is_credit_free), so the
// bypass lane needs no credit return.
function Bool vc_data_is_privileged(ChannelMessageBits data);
    ChannelMessage cm = unpack(data);
    if (cm.body matches tagged Tag_Response .rsp)
        return True;
    else
        return False;
endfunction

// Every flit of one flow carries identical routing metadata, so an ordering
// trace needs a payload-derived tag to tell them apart. XOR-folded rather than
// printed whole to keep the log small; the injection site logs the same fold
// next to the decoded message, which is what maps a fold back to a tile.
function Bit#(32) vc_flit_fp(t d) provisos (Bits#(t, sz));
    Bit#(TAdd#(sz, 32)) raw = zeroExtend(pack(d));
    Bit#(32) acc = 0;
    for (Integer i = 0; i < (valueOf(sz) + 31) / 32; i = i + 1)
        acc = acc ^ truncate(raw >> (32 * i));
    return acc;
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
        // Value-guarded (not `ifdef): DebugFlags.bsv always defines the macro,
        // so `ifdef would keep this print on even when the flag is set to 0.
        if (`DEBUG_INTERCONNECT != 0)
            $display("[CC: %d] CU -> VC Interconnect [Port %d] (%0d, %0d) to (%0d, %0d): Flit: ", cc, port_id, src_x, src_y, x, y, fshow(cm));
    endmethod
    method Action log_ic_to_cu(ChannelMessageBits data, UInt#(64) cc, Bit#(4) port_id, Int#(32) src_x, Int#(32) src_y, Int#(32) x, Int#(32) y);
        ChannelMessage cm = unpack(data);
        if (`DEBUG_INTERCONNECT != 0)
            $display("[CC: %d] VC Interconnect -> CU [Port %d] (%0d, %0d) to (%0d, %0d): Flit: ", cc, port_id, src_x, src_y, x, y, fshow(cm));
    endmethod
    method Action log_cannot_enqueue(UInt#(64) cc, Int#(32) x, Int#(32) y, Bit#(4) port_id);
    endmethod
endmodule

// ============================================================================
// VCRouter: XY router with per-VC buffering and dual-width mesh links.
// Each mesh direction carries up to 2 flits/cycle via WideVCFlit.
// Ext ports (to/from CUs) remain single-width.
// Each flit is bound to one of the two sublanes by flow identity (see flowLane),
// so lane 0 draws only from the `a` sublanes and lane 1 only from the `b` ones.
// The two pools are therefore disjoint and lane 1 needs no skip of lane 0's pick.
// Separate deq rules per lane avoid BSC intra-method conflicts.
// ============================================================================

interface VCRouterIfc#(type data_t, numeric type num_vcs);
    // Optional one-time relocation before traffic; constructor coordinates are
    // retained for existing statically placed users.
    method Action set_location(UInt#(32) x, UInt#(32) y);
    method Bool location_initialized;
    interface SendCommit#(VCFlit#(data_t)) out_top_0;
    interface SendCommit#(VCFlit#(data_t)) out_top_1;
    interface SendCommit#(VCFlit#(data_t)) out_bottom_0;
    interface SendCommit#(VCFlit#(data_t)) out_bottom_1;
    interface SendCommit#(VCFlit#(data_t)) out_left_0;
    interface SendCommit#(VCFlit#(data_t)) out_left_1;
    interface SendCommit#(VCFlit#(data_t)) out_right_0;
    interface SendCommit#(VCFlit#(data_t)) out_right_1;
    interface SendCommit#(VCFlit#(data_t)) out_ext_0;
    interface SendCommit#(VCFlit#(data_t)) out_ext_1;
    interface SendCommit#(VCFlit#(data_t)) out_ext_2;
    interface SendCommit#(VCFlit#(data_t)) out_ext_3;

    method Action put_top_a(VCFlit#(data_t) flit);
    method Action put_top_b(VCFlit#(data_t) flit);
    method Action put_bottom_a(VCFlit#(data_t) flit);
    method Action put_bottom_b(VCFlit#(data_t) flit);
    method Action put_left_a(VCFlit#(data_t) flit);
    method Action put_left_b(VCFlit#(data_t) flit);
    method Action put_right_a(VCFlit#(data_t) flit);
    method Action put_right_b(VCFlit#(data_t) flit);

    interface Vector#(num_vcs, FIFOF#(VCFlit#(data_t))) ext_in;

    method UInt#(32) stats_demand_top;
    method UInt#(32) stats_demand_bottom;
    method UInt#(32) stats_demand_left;
    method UInt#(32) stats_demand_right;
    method UInt#(32) stats_contention_top;
    method UInt#(32) stats_contention_bottom;
    method UInt#(32) stats_contention_left;
    method UInt#(32) stats_contention_right;
endinterface

// ============================================================================
// VCRouterEdge: one mesh-edge of a router, exposed so a chip's boundary routers
// can be wired to a neighbor chip's boundary routers (cross-chip links).
// Mirrors the intra-chip connect rules: output lane 0/1 (SendCommit) and the two
// input sublanes a/b (put). Lane 0 feeds the neighbor's sublane a, lane 1 -> b.
// ============================================================================
interface VCRouterEdge#(type data_t);
    interface SendCommit#(VCFlit#(data_t)) out_0;
    interface SendCommit#(VCFlit#(data_t)) out_1;
    method Action put_a(VCFlit#(data_t) flit);
    method Action put_b(VCFlit#(data_t) flit);
endinterface

function VCRouterEdge#(data_t) mkRouterEdgeLeft(VCRouterIfc#(data_t, np) r);
    return interface VCRouterEdge;
        interface out_0 = r.out_left_0;
        interface out_1 = r.out_left_1;
        method Action put_a(VCFlit#(data_t) f) = r.put_left_a(f);
        method Action put_b(VCFlit#(data_t) f) = r.put_left_b(f);
    endinterface;
endfunction

function VCRouterEdge#(data_t) mkRouterEdgeRight(VCRouterIfc#(data_t, np) r);
    return interface VCRouterEdge;
        interface out_0 = r.out_right_0;
        interface out_1 = r.out_right_1;
        method Action put_a(VCFlit#(data_t) f) = r.put_right_a(f);
        method Action put_b(VCFlit#(data_t) f) = r.put_right_b(f);
    endinterface;
endfunction

function VCRouterEdge#(data_t) mkRouterEdgeTop(VCRouterIfc#(data_t, np) r);
    return interface VCRouterEdge;
        interface out_0 = r.out_top_0;
        interface out_1 = r.out_top_1;
        method Action put_a(VCFlit#(data_t) f) = r.put_top_a(f);
        method Action put_b(VCFlit#(data_t) f) = r.put_top_b(f);
    endinterface;
endfunction

function VCRouterEdge#(data_t) mkRouterEdgeBottom(VCRouterIfc#(data_t, np) r);
    return interface VCRouterEdge;
        interface out_0 = r.out_bottom_0;
        interface out_1 = r.out_bottom_1;
        method Action put_a(VCFlit#(data_t) f) = r.put_bottom_a(f);
        method Action put_b(VCFlit#(data_t) f) = r.put_bottom_b(f);
    endinterface;
endfunction

module mkVCRouter4#(UInt#(32) x_int, UInt#(32) y_int) (VCRouterIfc#(data_t, 4))
    provisos (Bits#(data_t, data_t_size));

    Reg#(Maybe#(XLoc)) relocated_x <- mkConfigReg(tagged Invalid);
    Reg#(Maybe#(YLoc)) relocated_y <- mkConfigReg(tagged Invalid);
    XLoc x_loc = fromMaybe(truncate(x_int), relocated_x);
    YLoc y_loc = fromMaybe(truncate(y_int), relocated_y);
    Reg#(Bool) location_set <- mkReg(False);

    // 36 input FIFOs: 4 dirs x 4 VCs x 2 sublanes + 4 ext.
    // Sublane a receives flit0 from wide links; sublane b receives flit1.
    FIFOF#(VCFlit#(data_t)) t0a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) t0b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) t1a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) t1b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) t2a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) t2b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) t3a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) t3b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) b0a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) b0b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) b1a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) b1b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) b2a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) b2b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) b3a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) b3b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) l0a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) l0b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) l1a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) l1b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) l2a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) l2b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) l3a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) l3b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) r0a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) r0b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) r1a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) r1b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) r2a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) r2b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) r3a <- mkFIFOF; FIFOF#(VCFlit#(data_t)) r3b <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) e0  <- mkFIFOF; FIFOF#(VCFlit#(data_t)) e1  <- mkFIFOF;
    FIFOF#(VCFlit#(data_t)) e2  <- mkFIFOF; FIFOF#(VCFlit#(data_t)) e3  <- mkFIFOF;

    // PulseWireOR per FIFO for decoupled dequeues.
    PulseWire t0a_deq <- mkPulseWireOR; PulseWire t0b_deq <- mkPulseWireOR;
    PulseWire t1a_deq <- mkPulseWireOR; PulseWire t1b_deq <- mkPulseWireOR;
    PulseWire t2a_deq <- mkPulseWireOR; PulseWire t2b_deq <- mkPulseWireOR;
    PulseWire t3a_deq <- mkPulseWireOR; PulseWire t3b_deq <- mkPulseWireOR;
    PulseWire b0a_deq <- mkPulseWireOR; PulseWire b0b_deq <- mkPulseWireOR;
    PulseWire b1a_deq <- mkPulseWireOR; PulseWire b1b_deq <- mkPulseWireOR;
    PulseWire b2a_deq <- mkPulseWireOR; PulseWire b2b_deq <- mkPulseWireOR;
    PulseWire b3a_deq <- mkPulseWireOR; PulseWire b3b_deq <- mkPulseWireOR;
    PulseWire l0a_deq <- mkPulseWireOR; PulseWire l0b_deq <- mkPulseWireOR;
    PulseWire l1a_deq <- mkPulseWireOR; PulseWire l1b_deq <- mkPulseWireOR;
    PulseWire l2a_deq <- mkPulseWireOR; PulseWire l2b_deq <- mkPulseWireOR;
    PulseWire l3a_deq <- mkPulseWireOR; PulseWire l3b_deq <- mkPulseWireOR;
    PulseWire r0a_deq <- mkPulseWireOR; PulseWire r0b_deq <- mkPulseWireOR;
    PulseWire r1a_deq <- mkPulseWireOR; PulseWire r1b_deq <- mkPulseWireOR;
    PulseWire r2a_deq <- mkPulseWireOR; PulseWire r2b_deq <- mkPulseWireOR;
    PulseWire r3a_deq <- mkPulseWireOR; PulseWire r3b_deq <- mkPulseWireOR;
    PulseWire e0_deq  <- mkPulseWireOR; PulseWire e1_deq  <- mkPulseWireOR;
    PulseWire e2_deq  <- mkPulseWireOR; PulseWire e3_deq  <- mkPulseWireOR;

    (* fire_when_enabled *) rule do_deq_t0a if (t0a_deq); t0a.deq; endrule
    (* fire_when_enabled *) rule do_deq_t0b if (t0b_deq); t0b.deq; endrule
    (* fire_when_enabled *) rule do_deq_t1a if (t1a_deq); t1a.deq; endrule
    (* fire_when_enabled *) rule do_deq_t1b if (t1b_deq); t1b.deq; endrule
    (* fire_when_enabled *) rule do_deq_t2a if (t2a_deq); t2a.deq; endrule
    (* fire_when_enabled *) rule do_deq_t2b if (t2b_deq); t2b.deq; endrule
    (* fire_when_enabled *) rule do_deq_t3a if (t3a_deq); t3a.deq; endrule
    (* fire_when_enabled *) rule do_deq_t3b if (t3b_deq); t3b.deq; endrule
    (* fire_when_enabled *) rule do_deq_b0a if (b0a_deq); b0a.deq; endrule
    (* fire_when_enabled *) rule do_deq_b0b if (b0b_deq); b0b.deq; endrule
    (* fire_when_enabled *) rule do_deq_b1a if (b1a_deq); b1a.deq; endrule
    (* fire_when_enabled *) rule do_deq_b1b if (b1b_deq); b1b.deq; endrule
    (* fire_when_enabled *) rule do_deq_b2a if (b2a_deq); b2a.deq; endrule
    (* fire_when_enabled *) rule do_deq_b2b if (b2b_deq); b2b.deq; endrule
    (* fire_when_enabled *) rule do_deq_b3a if (b3a_deq); b3a.deq; endrule
    (* fire_when_enabled *) rule do_deq_b3b if (b3b_deq); b3b.deq; endrule
    (* fire_when_enabled *) rule do_deq_l0a if (l0a_deq); l0a.deq; endrule
    (* fire_when_enabled *) rule do_deq_l0b if (l0b_deq); l0b.deq; endrule
    (* fire_when_enabled *) rule do_deq_l1a if (l1a_deq); l1a.deq; endrule
    (* fire_when_enabled *) rule do_deq_l1b if (l1b_deq); l1b.deq; endrule
    (* fire_when_enabled *) rule do_deq_l2a if (l2a_deq); l2a.deq; endrule
    (* fire_when_enabled *) rule do_deq_l2b if (l2b_deq); l2b.deq; endrule
    (* fire_when_enabled *) rule do_deq_l3a if (l3a_deq); l3a.deq; endrule
    (* fire_when_enabled *) rule do_deq_l3b if (l3b_deq); l3b.deq; endrule
    (* fire_when_enabled *) rule do_deq_r0a if (r0a_deq); r0a.deq; endrule
    (* fire_when_enabled *) rule do_deq_r0b if (r0b_deq); r0b.deq; endrule
    (* fire_when_enabled *) rule do_deq_r1a if (r1a_deq); r1a.deq; endrule
    (* fire_when_enabled *) rule do_deq_r1b if (r1b_deq); r1b.deq; endrule
    (* fire_when_enabled *) rule do_deq_r2a if (r2a_deq); r2a.deq; endrule
    (* fire_when_enabled *) rule do_deq_r2b if (r2b_deq); r2b.deq; endrule
    (* fire_when_enabled *) rule do_deq_r3a if (r3a_deq); r3a.deq; endrule
    (* fire_when_enabled *) rule do_deq_r3b if (r3b_deq); r3b.deq; endrule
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

    // Sublane binding. A flit's mesh sublane is a pure function of its flow
    // identity, so every flit of a flow sits in the same FIFO chain at every hop
    // and per-flow ordering follows from FIFO ordering alone. Without this, one
    // flow's flits can be split across sublanes a and b, and since the arbiters
    // below take a before b at fixed priority, a flit in b is passed by later
    // flits of its own flow (GH #15).
    //
    // Derived from immutable fields, so it costs no flit state and every router
    // independently computes the same answer. Lane 0 carries sublane-0 flits and
    // lane 1 carries sublane-1, which makes the two lanes' candidate sets
    // disjoint -- hence lane 1 no longer needs to skip lane 0's pick.
    //
    // Keyed on the source port (src coords + vc) and nothing else, which costs no
    // bandwidth: everything sharing a source port already shares that port's
    // single-width 1 flit/cycle cap, so those flows never had use for a second
    // lane. Keying on the destination instead would split one port's targets
    // across lanes and let a lane-1 head block lane-0 traffic behind it in the
    // ext FIFO. Distinct source ports still spread over both sublanes, so a link
    // carries 2 flits/cycle whenever two of them are ready.
    function Bit#(1) flowLane(VCFlit#(data_t) f);
        return pack(f.src_x)[0] ^ pack(f.src_y)[0] ^ f.vc[0];
    endfunction

    // Ext flits have not entered a sublane yet, so they are gated by binding.
    function Bool neX(FIFOF#(VCFlit#(data_t)) fifo,
                      function Bool chk(VCFlit#(data_t) f), Bit#(1) lane);
        return fifo.notEmpty && chk(fifo.first) && flowLane(fifo.first) == lane;
    endfunction

    // Eject predicate: flit is at this node AND targets ext-port j.
    function Bool geEj(Integer j, VCFlit#(data_t) f) = gE(f) && (f.eject_port == fromInteger(j));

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

    // A flow is (src_x, src_y, x, y, vc, eject_port). Ordering within a flow is
    // only guaranteed while all its flits share one sublane, since every arbiter
    // below checks sublane a before sublane b at fixed priority. Log the sublane
    // each flit lands in so a split flow is visible.
    function Action trace_arrive(String dir, Bit#(1) sublane, VCFlit#(data_t) flit);
        action
            if (`DEBUG_IC_ORDER != 0)
                $display("[%0t] ICORD ARRIVE node=(%0d,%0d) dir=%s sub=%0d vc=%0d ej=%0d src=(%0d,%0d) dst=(%0d,%0d) fp=%08h",
                         $time, x_loc, y_loc, dir, sublane, flit.vc, flit.eject_port,
                         flit.src_x, flit.src_y, flit.x, flit.y, vc_flit_fp(flit.data));
        endaction
    endfunction

    // ---- Output RWires ----
    // FIFO index encoding (6 bits):
    //   t0a=0  t0b=1  t1a=2  t1b=3  t2a=4  t2b=5  t3a=6  t3b=7
    //   b0a=8  b0b=9  b1a=10 b1b=11 b2a=12 b2b=13 b3a=14 b3b=15
    //   l0a=16 l0b=17 l1a=18 l1b=19 l2a=20 l2b=21 l3a=22 l3b=23
    //   r0a=24 r0b=25 r1a=26 r1b=27 r2a=28 r2b=29 r3a=30 r3b=31
    //   e0=32  e1=33  e2=34  e3=35     63=no winner
    RWire#(VCFlit#(data_t)) out_top_rw0 <- mkRWire;    RWire#(Bit#(6)) out_top_sel0 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_top_rw1 <- mkRWire;    RWire#(Bit#(6)) out_top_sel1 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_bottom_rw0 <- mkRWire;  RWire#(Bit#(6)) out_bottom_sel0 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_bottom_rw1 <- mkRWire;  RWire#(Bit#(6)) out_bottom_sel1 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_left_rw0 <- mkRWire;    RWire#(Bit#(6)) out_left_sel0 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_left_rw1 <- mkRWire;    RWire#(Bit#(6)) out_left_sel1 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_right_rw0 <- mkRWire;   RWire#(Bit#(6)) out_right_sel0 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_right_rw1 <- mkRWire;   RWire#(Bit#(6)) out_right_sel1 <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext0_rw <- mkRWire;    RWire#(Bit#(6)) out_ext0_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext1_rw <- mkRWire;    RWire#(Bit#(6)) out_ext1_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext2_rw <- mkRWire;    RWire#(Bit#(6)) out_ext2_sel <- mkRWire;
    RWire#(VCFlit#(data_t)) out_ext3_rw <- mkRWire;    RWire#(Bit#(6)) out_ext3_sel <- mkRWire;

    // Per-lane ack PulseWires: independent flow control per lane.
    PulseWire top_ack_pw0 <- mkPulseWireOR;    PulseWire top_ack_pw1 <- mkPulseWireOR;
    PulseWire bottom_ack_pw0 <- mkPulseWireOR; PulseWire bottom_ack_pw1 <- mkPulseWireOR;
    PulseWire left_ack_pw0 <- mkPulseWireOR;   PulseWire left_ack_pw1 <- mkPulseWireOR;
    PulseWire right_ack_pw0 <- mkPulseWireOR;  PulseWire right_ack_pw1 <- mkPulseWireOR;

    // Toggle for ext-vs-directional priority fairness.
    Reg#(Bool) ext_prio <- mkReg(False);
    rule toggle_ext_prio; ext_prio <= !ext_prio; endrule

    // Cross-VC round-robin: rotates which VC group gets first look.
    Reg#(Bit#(2)) vc_prio <- mkReg(0);
    rule rotate_vc_prio; vc_prio <= vc_prio + 1; endrule

    Reg#(UInt#(32)) stats_dem_t <- mkConfigReg(0); Reg#(UInt#(32)) stats_dem_b <- mkConfigReg(0);
    Reg#(UInt#(32)) stats_dem_l <- mkConfigReg(0); Reg#(UInt#(32)) stats_dem_r <- mkConfigReg(0);
    Reg#(UInt#(32)) stats_con_t <- mkConfigReg(0); Reg#(UInt#(32)) stats_con_b <- mkConfigReg(0);
    Reg#(UInt#(32)) stats_con_l <- mkConfigReg(0); Reg#(UInt#(32)) stats_con_r <- mkConfigReg(0);

    function Action dispatch_deq(Bit#(6) sel) =
        action
            case (sel)
                0:  t0a_deq.send; 1:  t0b_deq.send; 2:  t1a_deq.send; 3:  t1b_deq.send;
                4:  t2a_deq.send; 5:  t2b_deq.send; 6:  t3a_deq.send; 7:  t3b_deq.send;
                8:  b0a_deq.send; 9:  b0b_deq.send; 10: b1a_deq.send; 11: b1b_deq.send;
                12: b2a_deq.send; 13: b2b_deq.send; 14: b3a_deq.send; 15: b3b_deq.send;
                16: l0a_deq.send; 17: l0b_deq.send; 18: l1a_deq.send; 19: l1b_deq.send;
                20: l2a_deq.send; 21: l2b_deq.send; 22: l3a_deq.send; 23: l3b_deq.send;
                24: r0a_deq.send; 25: r0b_deq.send; 26: r1a_deq.send; 27: r1b_deq.send;
                28: r2a_deq.send; 29: r2b_deq.send; 30: r3a_deq.send; 31: r3b_deq.send;
                32: e0_deq.send;  33: e1_deq.send;  34: e2_deq.send;  35: e3_deq.send;
            endcase
            // sel encodes direction, VC and sublane (see the index map above);
            // for sel < 32 the low bit is the sublane, so the service order of
            // a flow's two sublanes is readable straight off this trace.
            if (`DEBUG_IC_ORDER != 0)
                $display("[%0t] ICORD DEPART node=(%0d,%0d) sel=%0d", $time, x_loc, y_loc, sel);
        endaction;

    // ==== Lane 0 routing rules (vc_prio rotation + ext_prio toggle) ====
    // Per-VC group winners computed first, then selected in rotated priority order.

    (* fire_when_enabled *)
    rule route_to_top_0 if (
        ne(b0a,gT)||ne(b1a,gT)||ne(b2a,gT)||ne(b3a,gT)||
        ne(l0a,gT)||ne(l1a,gT)||ne(l2a,gT)||ne(l3a,gT)||
        ne(r0a,gT)||ne(r1a,gT)||ne(r2a,gT)||ne(r3a,gT)||
        neX(e0,gT,0)||neX(e1,gT,0)||neX(e2,gT,0)||neX(e3,gT,0)
    );
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gT,0)) begin v0=True;d0=e0.first;s0=32;end else if (ne(b0a,gT)) begin v0=True;d0=b0a.first;s0=8;end else if (ne(l0a,gT)) begin v0=True;d0=l0a.first;s0=16;end else if (ne(r0a,gT)) begin v0=True;d0=r0a.first;s0=24;end else if (neX(e0,gT,0)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gT,0)) begin v1=True;d1=e1.first;s1=33;end else if (ne(b1a,gT)) begin v1=True;d1=b1a.first;s1=10;end else if (ne(l1a,gT)) begin v1=True;d1=l1a.first;s1=18;end else if (ne(r1a,gT)) begin v1=True;d1=r1a.first;s1=26;end else if (neX(e1,gT,0)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gT,0)) begin v2=True;d2=e2.first;s2=34;end else if (ne(b2a,gT)) begin v2=True;d2=b2a.first;s2=12;end else if (ne(l2a,gT)) begin v2=True;d2=l2a.first;s2=20;end else if (ne(r2a,gT)) begin v2=True;d2=r2a.first;s2=28;end else if (neX(e2,gT,0)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gT,0)) begin v3=True;d3=e3.first;s3=35;end else if (ne(b3a,gT)) begin v3=True;d3=b3a.first;s3=14;end else if (ne(l3a,gT)) begin v3=True;d3=l3a.first;s3=22;end else if (ne(r3a,gT)) begin v3=True;d3=r3a.first;s3=30;end else if (neX(e3,gT,0)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (`DEBUG_IC_STATS != 0) begin
            UInt#(32) dem = (v0?1:0)+(v1?1:0)+(v2?1:0)+(v3?1:0);
            stats_dem_t <= stats_dem_t + dem;
            if (dem > 2) stats_con_t <= stats_con_t + 1;
        end
        out_top_rw0.wset(d); out_top_sel0.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_bottom_0 if (
        ne(t0a,gB)||ne(t1a,gB)||ne(t2a,gB)||ne(t3a,gB)||
        ne(l0a,gB)||ne(l1a,gB)||ne(l2a,gB)||ne(l3a,gB)||
        ne(r0a,gB)||ne(r1a,gB)||ne(r2a,gB)||ne(r3a,gB)||
        neX(e0,gB,0)||neX(e1,gB,0)||neX(e2,gB,0)||neX(e3,gB,0)
    );
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gB,0)) begin v0=True;d0=e0.first;s0=32;end else if (ne(t0a,gB)) begin v0=True;d0=t0a.first;s0=0;end else if (ne(l0a,gB)) begin v0=True;d0=l0a.first;s0=16;end else if (ne(r0a,gB)) begin v0=True;d0=r0a.first;s0=24;end else if (neX(e0,gB,0)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gB,0)) begin v1=True;d1=e1.first;s1=33;end else if (ne(t1a,gB)) begin v1=True;d1=t1a.first;s1=2;end else if (ne(l1a,gB)) begin v1=True;d1=l1a.first;s1=18;end else if (ne(r1a,gB)) begin v1=True;d1=r1a.first;s1=26;end else if (neX(e1,gB,0)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gB,0)) begin v2=True;d2=e2.first;s2=34;end else if (ne(t2a,gB)) begin v2=True;d2=t2a.first;s2=4;end else if (ne(l2a,gB)) begin v2=True;d2=l2a.first;s2=20;end else if (ne(r2a,gB)) begin v2=True;d2=r2a.first;s2=28;end else if (neX(e2,gB,0)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gB,0)) begin v3=True;d3=e3.first;s3=35;end else if (ne(t3a,gB)) begin v3=True;d3=t3a.first;s3=6;end else if (ne(l3a,gB)) begin v3=True;d3=l3a.first;s3=22;end else if (ne(r3a,gB)) begin v3=True;d3=r3a.first;s3=30;end else if (neX(e3,gB,0)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (`DEBUG_IC_STATS != 0) begin
            UInt#(32) dem = (v0?1:0)+(v1?1:0)+(v2?1:0)+(v3?1:0);
            stats_dem_b <= stats_dem_b + dem;
            if (dem > 2) stats_con_b <= stats_con_b + 1;
        end
        out_bottom_rw0.wset(d); out_bottom_sel0.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_left_0 if (
        ne(r0a,gL)||ne(r1a,gL)||ne(r2a,gL)||ne(r3a,gL)||
        neX(e0,gL,0)||neX(e1,gL,0)||neX(e2,gL,0)||neX(e3,gL,0)
    );
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gL,0)) begin v0=True;d0=e0.first;s0=32;end else if (ne(r0a,gL)) begin v0=True;d0=r0a.first;s0=24;end else if (neX(e0,gL,0)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gL,0)) begin v1=True;d1=e1.first;s1=33;end else if (ne(r1a,gL)) begin v1=True;d1=r1a.first;s1=26;end else if (neX(e1,gL,0)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gL,0)) begin v2=True;d2=e2.first;s2=34;end else if (ne(r2a,gL)) begin v2=True;d2=r2a.first;s2=28;end else if (neX(e2,gL,0)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gL,0)) begin v3=True;d3=e3.first;s3=35;end else if (ne(r3a,gL)) begin v3=True;d3=r3a.first;s3=30;end else if (neX(e3,gL,0)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (`DEBUG_IC_STATS != 0) begin
            UInt#(32) dem = (v0?1:0)+(v1?1:0)+(v2?1:0)+(v3?1:0);
            stats_dem_l <= stats_dem_l + dem;
            if (dem > 2) stats_con_l <= stats_con_l + 1;
        end
        out_left_rw0.wset(d); out_left_sel0.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_right_0 if (
        ne(l0a,gR)||ne(l1a,gR)||ne(l2a,gR)||ne(l3a,gR)||
        neX(e0,gR,0)||neX(e1,gR,0)||neX(e2,gR,0)||neX(e3,gR,0)
    );
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gR,0)) begin v0=True;d0=e0.first;s0=32;end else if (ne(l0a,gR)) begin v0=True;d0=l0a.first;s0=16;end else if (neX(e0,gR,0)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gR,0)) begin v1=True;d1=e1.first;s1=33;end else if (ne(l1a,gR)) begin v1=True;d1=l1a.first;s1=18;end else if (neX(e1,gR,0)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gR,0)) begin v2=True;d2=e2.first;s2=34;end else if (ne(l2a,gR)) begin v2=True;d2=l2a.first;s2=20;end else if (neX(e2,gR,0)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gR,0)) begin v3=True;d3=e3.first;s3=35;end else if (ne(l3a,gR)) begin v3=True;d3=l3a.first;s3=22;end else if (neX(e3,gR,0)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (`DEBUG_IC_STATS != 0) begin
            UInt#(32) dem = (v0?1:0)+(v1?1:0)+(v2?1:0)+(v3?1:0);
            stats_dem_r <= stats_dem_r + dem;
            if (dem > 2) stats_con_r <= stats_con_r + 1;
        end
        out_right_rw0.wset(d); out_right_sel0.wset(s);
    endrule

    // ==== Lane 1 routing rules (vc_prio rotation) ====
    // Sublane binding makes lane 1's candidates disjoint from lane 0's, so there
    // is no longer a lane-0 winner to skip.

    (* fire_when_enabled *)
    rule route_to_top_1;
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gT,1)) begin v0=True;d0=e0.first;s0=32;end else if (ne(b0b,gT)) begin v0=True;d0=b0b.first;s0=9;end else if (ne(l0b,gT)) begin v0=True;d0=l0b.first;s0=17;end else if (ne(r0b,gT)) begin v0=True;d0=r0b.first;s0=25;end else if (neX(e0,gT,1)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gT,1)) begin v1=True;d1=e1.first;s1=33;end else if (ne(b1b,gT)) begin v1=True;d1=b1b.first;s1=11;end else if (ne(l1b,gT)) begin v1=True;d1=l1b.first;s1=19;end else if (ne(r1b,gT)) begin v1=True;d1=r1b.first;s1=27;end else if (neX(e1,gT,1)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gT,1)) begin v2=True;d2=e2.first;s2=34;end else if (ne(b2b,gT)) begin v2=True;d2=b2b.first;s2=13;end else if (ne(l2b,gT)) begin v2=True;d2=l2b.first;s2=21;end else if (ne(r2b,gT)) begin v2=True;d2=r2b.first;s2=29;end else if (neX(e2,gT,1)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gT,1)) begin v3=True;d3=e3.first;s3=35;end else if (ne(b3b,gT)) begin v3=True;d3=b3b.first;s3=15;end else if (ne(l3b,gT)) begin v3=True;d3=l3b.first;s3=23;end else if (ne(r3b,gT)) begin v3=True;d3=r3b.first;s3=31;end else if (neX(e3,gT,1)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = 63;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (s != 63) begin out_top_rw1.wset(d); out_top_sel1.wset(s); end
    endrule

    (* fire_when_enabled *)
    rule route_to_bottom_1;
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gB,1)) begin v0=True;d0=e0.first;s0=32;end else if (ne(t0b,gB)) begin v0=True;d0=t0b.first;s0=1;end else if (ne(l0b,gB)) begin v0=True;d0=l0b.first;s0=17;end else if (ne(r0b,gB)) begin v0=True;d0=r0b.first;s0=25;end else if (neX(e0,gB,1)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gB,1)) begin v1=True;d1=e1.first;s1=33;end else if (ne(t1b,gB)) begin v1=True;d1=t1b.first;s1=3;end else if (ne(l1b,gB)) begin v1=True;d1=l1b.first;s1=19;end else if (ne(r1b,gB)) begin v1=True;d1=r1b.first;s1=27;end else if (neX(e1,gB,1)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gB,1)) begin v2=True;d2=e2.first;s2=34;end else if (ne(t2b,gB)) begin v2=True;d2=t2b.first;s2=5;end else if (ne(l2b,gB)) begin v2=True;d2=l2b.first;s2=21;end else if (ne(r2b,gB)) begin v2=True;d2=r2b.first;s2=29;end else if (neX(e2,gB,1)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gB,1)) begin v3=True;d3=e3.first;s3=35;end else if (ne(t3b,gB)) begin v3=True;d3=t3b.first;s3=7;end else if (ne(l3b,gB)) begin v3=True;d3=l3b.first;s3=23;end else if (ne(r3b,gB)) begin v3=True;d3=r3b.first;s3=31;end else if (neX(e3,gB,1)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = 63;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (s != 63) begin out_bottom_rw1.wset(d); out_bottom_sel1.wset(s); end
    endrule

    (* fire_when_enabled *)
    rule route_to_left_1;
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gL,1)) begin v0=True;d0=e0.first;s0=32;end else if (ne(r0b,gL)) begin v0=True;d0=r0b.first;s0=25;end else if (neX(e0,gL,1)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gL,1)) begin v1=True;d1=e1.first;s1=33;end else if (ne(r1b,gL)) begin v1=True;d1=r1b.first;s1=27;end else if (neX(e1,gL,1)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gL,1)) begin v2=True;d2=e2.first;s2=34;end else if (ne(r2b,gL)) begin v2=True;d2=r2b.first;s2=29;end else if (neX(e2,gL,1)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gL,1)) begin v3=True;d3=e3.first;s3=35;end else if (ne(r3b,gL)) begin v3=True;d3=r3b.first;s3=31;end else if (neX(e3,gL,1)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = 63;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (s != 63) begin out_left_rw1.wset(d); out_left_sel1.wset(s); end
    endrule

    (* fire_when_enabled *)
    rule route_to_right_1;
        Bool v0=False; VCFlit#(data_t) d0=?; Bit#(6) s0=?;
        if (ext_prio&&neX(e0,gR,1)) begin v0=True;d0=e0.first;s0=32;end else if (ne(l0b,gR)) begin v0=True;d0=l0b.first;s0=17;end else if (neX(e0,gR,1)) begin v0=True;d0=e0.first;s0=32;end
        Bool v1=False; VCFlit#(data_t) d1=?; Bit#(6) s1=?;
        if (ext_prio&&neX(e1,gR,1)) begin v1=True;d1=e1.first;s1=33;end else if (ne(l1b,gR)) begin v1=True;d1=l1b.first;s1=19;end else if (neX(e1,gR,1)) begin v1=True;d1=e1.first;s1=33;end
        Bool v2=False; VCFlit#(data_t) d2=?; Bit#(6) s2=?;
        if (ext_prio&&neX(e2,gR,1)) begin v2=True;d2=e2.first;s2=34;end else if (ne(l2b,gR)) begin v2=True;d2=l2b.first;s2=21;end else if (neX(e2,gR,1)) begin v2=True;d2=e2.first;s2=34;end
        Bool v3=False; VCFlit#(data_t) d3=?; Bit#(6) s3=?;
        if (ext_prio&&neX(e3,gR,1)) begin v3=True;d3=e3.first;s3=35;end else if (ne(l3b,gR)) begin v3=True;d3=l3b.first;s3=23;end else if (neX(e3,gR,1)) begin v3=True;d3=e3.first;s3=35;end
        VCFlit#(data_t) d = ?; Bit#(6) s = 63;
        case (vc_prio)
            0: begin if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end end
            1: begin if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end end
            2: begin if (v2) begin d=d2;s=s2;end else if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end end
            3: begin if (v3) begin d=d3;s=s3;end else if (v0) begin d=d0;s=s0;end else if (v1) begin d=d1;s=s1;end else if (v2) begin d=d2;s=s2;end end
        endcase
        if (s != 63) begin out_right_rw1.wset(d); out_right_sel1.wset(s); end
    endrule

    // ==== Ext routing rules (single flit, both sublanes eligible) ====
    // Ejection now selects by eject_port across ALL VC buffers (not VC-j only):
    // route_to_ext_j ejects a flit iff gE(f) && f.eject_port == j.
    function Bool geEj0(VCFlit#(data_t) f) = geEj(0, f);
    function Bool geEj1(VCFlit#(data_t) f) = geEj(1, f);
    function Bool geEj2(VCFlit#(data_t) f) = geEj(2, f);
    function Bool geEj3(VCFlit#(data_t) f) = geEj(3, f);

    (* fire_when_enabled *)
    rule route_to_ext_0 if (
        ne(t0a,geEj0)||ne(t0b,geEj0)||ne(t1a,geEj0)||ne(t1b,geEj0)||ne(t2a,geEj0)||ne(t2b,geEj0)||ne(t3a,geEj0)||ne(t3b,geEj0)||
        ne(b0a,geEj0)||ne(b0b,geEj0)||ne(b1a,geEj0)||ne(b1b,geEj0)||ne(b2a,geEj0)||ne(b2b,geEj0)||ne(b3a,geEj0)||ne(b3b,geEj0)||
        ne(l0a,geEj0)||ne(l0b,geEj0)||ne(l1a,geEj0)||ne(l1b,geEj0)||ne(l2a,geEj0)||ne(l2b,geEj0)||ne(l3a,geEj0)||ne(l3b,geEj0)||
        ne(r0a,geEj0)||ne(r0b,geEj0)||ne(r1a,geEj0)||ne(r1b,geEj0)||ne(r2a,geEj0)||ne(r2b,geEj0)||ne(r3a,geEj0)||ne(r3b,geEj0)||
        ne(e0,geEj0)||ne(e1,geEj0)||ne(e2,geEj0)||ne(e3,geEj0)
    );
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        if      (ne(t0a,geEj0)) begin d=t0a.first; s=0;  end
        else if (ne(t0b,geEj0)) begin d=t0b.first; s=1;  end
        else if (ne(t1a,geEj0)) begin d=t1a.first; s=2;  end
        else if (ne(t1b,geEj0)) begin d=t1b.first; s=3;  end
        else if (ne(t2a,geEj0)) begin d=t2a.first; s=4;  end
        else if (ne(t2b,geEj0)) begin d=t2b.first; s=5;  end
        else if (ne(t3a,geEj0)) begin d=t3a.first; s=6;  end
        else if (ne(t3b,geEj0)) begin d=t3b.first; s=7;  end
        else if (ne(b0a,geEj0)) begin d=b0a.first; s=8;  end
        else if (ne(b0b,geEj0)) begin d=b0b.first; s=9;  end
        else if (ne(b1a,geEj0)) begin d=b1a.first; s=10; end
        else if (ne(b1b,geEj0)) begin d=b1b.first; s=11; end
        else if (ne(b2a,geEj0)) begin d=b2a.first; s=12; end
        else if (ne(b2b,geEj0)) begin d=b2b.first; s=13; end
        else if (ne(b3a,geEj0)) begin d=b3a.first; s=14; end
        else if (ne(b3b,geEj0)) begin d=b3b.first; s=15; end
        else if (ne(l0a,geEj0)) begin d=l0a.first; s=16; end
        else if (ne(l0b,geEj0)) begin d=l0b.first; s=17; end
        else if (ne(l1a,geEj0)) begin d=l1a.first; s=18; end
        else if (ne(l1b,geEj0)) begin d=l1b.first; s=19; end
        else if (ne(l2a,geEj0)) begin d=l2a.first; s=20; end
        else if (ne(l2b,geEj0)) begin d=l2b.first; s=21; end
        else if (ne(l3a,geEj0)) begin d=l3a.first; s=22; end
        else if (ne(l3b,geEj0)) begin d=l3b.first; s=23; end
        else if (ne(r0a,geEj0)) begin d=r0a.first; s=24; end
        else if (ne(r0b,geEj0)) begin d=r0b.first; s=25; end
        else if (ne(r1a,geEj0)) begin d=r1a.first; s=26; end
        else if (ne(r1b,geEj0)) begin d=r1b.first; s=27; end
        else if (ne(r2a,geEj0)) begin d=r2a.first; s=28; end
        else if (ne(r2b,geEj0)) begin d=r2b.first; s=29; end
        else if (ne(r3a,geEj0)) begin d=r3a.first; s=30; end
        else if (ne(r3b,geEj0)) begin d=r3b.first; s=31; end
        else if (ne(e0,geEj0))  begin d=e0.first;  s=32; end
        else if (ne(e1,geEj0))  begin d=e1.first;  s=33; end
        else if (ne(e2,geEj0))  begin d=e2.first;  s=34; end
        else if (ne(e3,geEj0))  begin d=e3.first;  s=35; end
        out_ext0_rw.wset(d);
        out_ext0_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_1 if (
        ne(t0a,geEj1)||ne(t0b,geEj1)||ne(t1a,geEj1)||ne(t1b,geEj1)||ne(t2a,geEj1)||ne(t2b,geEj1)||ne(t3a,geEj1)||ne(t3b,geEj1)||
        ne(b0a,geEj1)||ne(b0b,geEj1)||ne(b1a,geEj1)||ne(b1b,geEj1)||ne(b2a,geEj1)||ne(b2b,geEj1)||ne(b3a,geEj1)||ne(b3b,geEj1)||
        ne(l0a,geEj1)||ne(l0b,geEj1)||ne(l1a,geEj1)||ne(l1b,geEj1)||ne(l2a,geEj1)||ne(l2b,geEj1)||ne(l3a,geEj1)||ne(l3b,geEj1)||
        ne(r0a,geEj1)||ne(r0b,geEj1)||ne(r1a,geEj1)||ne(r1b,geEj1)||ne(r2a,geEj1)||ne(r2b,geEj1)||ne(r3a,geEj1)||ne(r3b,geEj1)||
        ne(e0,geEj1)||ne(e1,geEj1)||ne(e2,geEj1)||ne(e3,geEj1)
    );
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        if      (ne(t0a,geEj1)) begin d=t0a.first; s=0;  end
        else if (ne(t0b,geEj1)) begin d=t0b.first; s=1;  end
        else if (ne(t1a,geEj1)) begin d=t1a.first; s=2;  end
        else if (ne(t1b,geEj1)) begin d=t1b.first; s=3;  end
        else if (ne(t2a,geEj1)) begin d=t2a.first; s=4;  end
        else if (ne(t2b,geEj1)) begin d=t2b.first; s=5;  end
        else if (ne(t3a,geEj1)) begin d=t3a.first; s=6;  end
        else if (ne(t3b,geEj1)) begin d=t3b.first; s=7;  end
        else if (ne(b0a,geEj1)) begin d=b0a.first; s=8;  end
        else if (ne(b0b,geEj1)) begin d=b0b.first; s=9;  end
        else if (ne(b1a,geEj1)) begin d=b1a.first; s=10; end
        else if (ne(b1b,geEj1)) begin d=b1b.first; s=11; end
        else if (ne(b2a,geEj1)) begin d=b2a.first; s=12; end
        else if (ne(b2b,geEj1)) begin d=b2b.first; s=13; end
        else if (ne(b3a,geEj1)) begin d=b3a.first; s=14; end
        else if (ne(b3b,geEj1)) begin d=b3b.first; s=15; end
        else if (ne(l0a,geEj1)) begin d=l0a.first; s=16; end
        else if (ne(l0b,geEj1)) begin d=l0b.first; s=17; end
        else if (ne(l1a,geEj1)) begin d=l1a.first; s=18; end
        else if (ne(l1b,geEj1)) begin d=l1b.first; s=19; end
        else if (ne(l2a,geEj1)) begin d=l2a.first; s=20; end
        else if (ne(l2b,geEj1)) begin d=l2b.first; s=21; end
        else if (ne(l3a,geEj1)) begin d=l3a.first; s=22; end
        else if (ne(l3b,geEj1)) begin d=l3b.first; s=23; end
        else if (ne(r0a,geEj1)) begin d=r0a.first; s=24; end
        else if (ne(r0b,geEj1)) begin d=r0b.first; s=25; end
        else if (ne(r1a,geEj1)) begin d=r1a.first; s=26; end
        else if (ne(r1b,geEj1)) begin d=r1b.first; s=27; end
        else if (ne(r2a,geEj1)) begin d=r2a.first; s=28; end
        else if (ne(r2b,geEj1)) begin d=r2b.first; s=29; end
        else if (ne(r3a,geEj1)) begin d=r3a.first; s=30; end
        else if (ne(r3b,geEj1)) begin d=r3b.first; s=31; end
        else if (ne(e0,geEj1))  begin d=e0.first;  s=32; end
        else if (ne(e1,geEj1))  begin d=e1.first;  s=33; end
        else if (ne(e2,geEj1))  begin d=e2.first;  s=34; end
        else if (ne(e3,geEj1))  begin d=e3.first;  s=35; end
        out_ext1_rw.wset(d);
        out_ext1_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_2 if (
        ne(t0a,geEj2)||ne(t0b,geEj2)||ne(t1a,geEj2)||ne(t1b,geEj2)||ne(t2a,geEj2)||ne(t2b,geEj2)||ne(t3a,geEj2)||ne(t3b,geEj2)||
        ne(b0a,geEj2)||ne(b0b,geEj2)||ne(b1a,geEj2)||ne(b1b,geEj2)||ne(b2a,geEj2)||ne(b2b,geEj2)||ne(b3a,geEj2)||ne(b3b,geEj2)||
        ne(l0a,geEj2)||ne(l0b,geEj2)||ne(l1a,geEj2)||ne(l1b,geEj2)||ne(l2a,geEj2)||ne(l2b,geEj2)||ne(l3a,geEj2)||ne(l3b,geEj2)||
        ne(r0a,geEj2)||ne(r0b,geEj2)||ne(r1a,geEj2)||ne(r1b,geEj2)||ne(r2a,geEj2)||ne(r2b,geEj2)||ne(r3a,geEj2)||ne(r3b,geEj2)||
        ne(e0,geEj2)||ne(e1,geEj2)||ne(e2,geEj2)||ne(e3,geEj2)
    );
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        if      (ne(t0a,geEj2)) begin d=t0a.first; s=0;  end
        else if (ne(t0b,geEj2)) begin d=t0b.first; s=1;  end
        else if (ne(t1a,geEj2)) begin d=t1a.first; s=2;  end
        else if (ne(t1b,geEj2)) begin d=t1b.first; s=3;  end
        else if (ne(t2a,geEj2)) begin d=t2a.first; s=4;  end
        else if (ne(t2b,geEj2)) begin d=t2b.first; s=5;  end
        else if (ne(t3a,geEj2)) begin d=t3a.first; s=6;  end
        else if (ne(t3b,geEj2)) begin d=t3b.first; s=7;  end
        else if (ne(b0a,geEj2)) begin d=b0a.first; s=8;  end
        else if (ne(b0b,geEj2)) begin d=b0b.first; s=9;  end
        else if (ne(b1a,geEj2)) begin d=b1a.first; s=10; end
        else if (ne(b1b,geEj2)) begin d=b1b.first; s=11; end
        else if (ne(b2a,geEj2)) begin d=b2a.first; s=12; end
        else if (ne(b2b,geEj2)) begin d=b2b.first; s=13; end
        else if (ne(b3a,geEj2)) begin d=b3a.first; s=14; end
        else if (ne(b3b,geEj2)) begin d=b3b.first; s=15; end
        else if (ne(l0a,geEj2)) begin d=l0a.first; s=16; end
        else if (ne(l0b,geEj2)) begin d=l0b.first; s=17; end
        else if (ne(l1a,geEj2)) begin d=l1a.first; s=18; end
        else if (ne(l1b,geEj2)) begin d=l1b.first; s=19; end
        else if (ne(l2a,geEj2)) begin d=l2a.first; s=20; end
        else if (ne(l2b,geEj2)) begin d=l2b.first; s=21; end
        else if (ne(l3a,geEj2)) begin d=l3a.first; s=22; end
        else if (ne(l3b,geEj2)) begin d=l3b.first; s=23; end
        else if (ne(r0a,geEj2)) begin d=r0a.first; s=24; end
        else if (ne(r0b,geEj2)) begin d=r0b.first; s=25; end
        else if (ne(r1a,geEj2)) begin d=r1a.first; s=26; end
        else if (ne(r1b,geEj2)) begin d=r1b.first; s=27; end
        else if (ne(r2a,geEj2)) begin d=r2a.first; s=28; end
        else if (ne(r2b,geEj2)) begin d=r2b.first; s=29; end
        else if (ne(r3a,geEj2)) begin d=r3a.first; s=30; end
        else if (ne(r3b,geEj2)) begin d=r3b.first; s=31; end
        else if (ne(e0,geEj2))  begin d=e0.first;  s=32; end
        else if (ne(e1,geEj2))  begin d=e1.first;  s=33; end
        else if (ne(e2,geEj2))  begin d=e2.first;  s=34; end
        else if (ne(e3,geEj2))  begin d=e3.first;  s=35; end
        out_ext2_rw.wset(d);
        out_ext2_sel.wset(s);
    endrule

    (* fire_when_enabled *)
    rule route_to_ext_3 if (
        ne(t0a,geEj3)||ne(t0b,geEj3)||ne(t1a,geEj3)||ne(t1b,geEj3)||ne(t2a,geEj3)||ne(t2b,geEj3)||ne(t3a,geEj3)||ne(t3b,geEj3)||
        ne(b0a,geEj3)||ne(b0b,geEj3)||ne(b1a,geEj3)||ne(b1b,geEj3)||ne(b2a,geEj3)||ne(b2b,geEj3)||ne(b3a,geEj3)||ne(b3b,geEj3)||
        ne(l0a,geEj3)||ne(l0b,geEj3)||ne(l1a,geEj3)||ne(l1b,geEj3)||ne(l2a,geEj3)||ne(l2b,geEj3)||ne(l3a,geEj3)||ne(l3b,geEj3)||
        ne(r0a,geEj3)||ne(r0b,geEj3)||ne(r1a,geEj3)||ne(r1b,geEj3)||ne(r2a,geEj3)||ne(r2b,geEj3)||ne(r3a,geEj3)||ne(r3b,geEj3)||
        ne(e0,geEj3)||ne(e1,geEj3)||ne(e2,geEj3)||ne(e3,geEj3)
    );
        VCFlit#(data_t) d = ?; Bit#(6) s = ?;
        if      (ne(t0a,geEj3)) begin d=t0a.first; s=0;  end
        else if (ne(t0b,geEj3)) begin d=t0b.first; s=1;  end
        else if (ne(t1a,geEj3)) begin d=t1a.first; s=2;  end
        else if (ne(t1b,geEj3)) begin d=t1b.first; s=3;  end
        else if (ne(t2a,geEj3)) begin d=t2a.first; s=4;  end
        else if (ne(t2b,geEj3)) begin d=t2b.first; s=5;  end
        else if (ne(t3a,geEj3)) begin d=t3a.first; s=6;  end
        else if (ne(t3b,geEj3)) begin d=t3b.first; s=7;  end
        else if (ne(b0a,geEj3)) begin d=b0a.first; s=8;  end
        else if (ne(b0b,geEj3)) begin d=b0b.first; s=9;  end
        else if (ne(b1a,geEj3)) begin d=b1a.first; s=10; end
        else if (ne(b1b,geEj3)) begin d=b1b.first; s=11; end
        else if (ne(b2a,geEj3)) begin d=b2a.first; s=12; end
        else if (ne(b2b,geEj3)) begin d=b2b.first; s=13; end
        else if (ne(b3a,geEj3)) begin d=b3a.first; s=14; end
        else if (ne(b3b,geEj3)) begin d=b3b.first; s=15; end
        else if (ne(l0a,geEj3)) begin d=l0a.first; s=16; end
        else if (ne(l0b,geEj3)) begin d=l0b.first; s=17; end
        else if (ne(l1a,geEj3)) begin d=l1a.first; s=18; end
        else if (ne(l1b,geEj3)) begin d=l1b.first; s=19; end
        else if (ne(l2a,geEj3)) begin d=l2a.first; s=20; end
        else if (ne(l2b,geEj3)) begin d=l2b.first; s=21; end
        else if (ne(l3a,geEj3)) begin d=l3a.first; s=22; end
        else if (ne(l3b,geEj3)) begin d=l3b.first; s=23; end
        else if (ne(r0a,geEj3)) begin d=r0a.first; s=24; end
        else if (ne(r0b,geEj3)) begin d=r0b.first; s=25; end
        else if (ne(r1a,geEj3)) begin d=r1a.first; s=26; end
        else if (ne(r1b,geEj3)) begin d=r1b.first; s=27; end
        else if (ne(r2a,geEj3)) begin d=r2a.first; s=28; end
        else if (ne(r2b,geEj3)) begin d=r2b.first; s=29; end
        else if (ne(r3a,geEj3)) begin d=r3a.first; s=30; end
        else if (ne(r3b,geEj3)) begin d=r3b.first; s=31; end
        else if (ne(e0,geEj3))  begin d=e0.first;  s=32; end
        else if (ne(e1,geEj3))  begin d=e1.first;  s=33; end
        else if (ne(e2,geEj3))  begin d=e2.first;  s=34; end
        else if (ne(e3,geEj3))  begin d=e3.first;  s=35; end
        out_ext3_rw.wset(d);
        out_ext3_sel.wset(s);
    endrule

    // ==== Ack deq rules: separate rules per lane avoid BSC intra-method conflict ====
    // PulseWireOR.send is CF across rules, so both lane deq rules can fire in parallel.

    (* fire_when_enabled *) rule top_deq0 if (top_ack_pw0 &&& out_top_sel0.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule top_deq1 if (top_ack_pw1 &&& out_top_sel1.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule bottom_deq0 if (bottom_ack_pw0 &&& out_bottom_sel0.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule bottom_deq1 if (bottom_ack_pw1 &&& out_bottom_sel1.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule left_deq0 if (left_ack_pw0 &&& out_left_sel0.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule left_deq1 if (left_ack_pw1 &&& out_left_sel1.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule right_deq0 if (right_ack_pw0 &&& out_right_sel0.wget matches tagged Valid .s); dispatch_deq(s); endrule
    (* fire_when_enabled *) rule right_deq1 if (right_ack_pw1 &&& out_right_sel1.wget matches tagged Valid .s); dispatch_deq(s); endrule

    // ---- Per-lane SendCommit output interfaces (mesh directions) ----
    interface SendCommit out_top_0;
        method VCFlit#(data_t) dataout() if (isValid(out_top_rw0.wget)) = fromMaybe(?, out_top_rw0.wget);
        method Action ack(); top_ack_pw0.send(); endmethod
    endinterface
    interface SendCommit out_top_1;
        method VCFlit#(data_t) dataout() if (isValid(out_top_rw1.wget)) = fromMaybe(?, out_top_rw1.wget);
        method Action ack(); top_ack_pw1.send(); endmethod
    endinterface

    interface SendCommit out_bottom_0;
        method VCFlit#(data_t) dataout() if (isValid(out_bottom_rw0.wget)) = fromMaybe(?, out_bottom_rw0.wget);
        method Action ack(); bottom_ack_pw0.send(); endmethod
    endinterface
    interface SendCommit out_bottom_1;
        method VCFlit#(data_t) dataout() if (isValid(out_bottom_rw1.wget)) = fromMaybe(?, out_bottom_rw1.wget);
        method Action ack(); bottom_ack_pw1.send(); endmethod
    endinterface

    interface SendCommit out_left_0;
        method VCFlit#(data_t) dataout() if (isValid(out_left_rw0.wget)) = fromMaybe(?, out_left_rw0.wget);
        method Action ack(); left_ack_pw0.send(); endmethod
    endinterface
    interface SendCommit out_left_1;
        method VCFlit#(data_t) dataout() if (isValid(out_left_rw1.wget)) = fromMaybe(?, out_left_rw1.wget);
        method Action ack(); left_ack_pw1.send(); endmethod
    endinterface

    interface SendCommit out_right_0;
        method VCFlit#(data_t) dataout() if (isValid(out_right_rw0.wget)) = fromMaybe(?, out_right_rw0.wget);
        method Action ack(); right_ack_pw0.send(); endmethod
    endinterface
    interface SendCommit out_right_1;
        method VCFlit#(data_t) dataout() if (isValid(out_right_rw1.wget)) = fromMaybe(?, out_right_rw1.wget);
        method Action ack(); right_ack_pw1.send(); endmethod
    endinterface

    // ---- Single SendCommit output interfaces (ext ports) ----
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

    // ---- Per-sublane put methods (independent guards) ----
    method Action put_top_a(VCFlit#(data_t) flit);    trace_arrive("T", 0, flit); enq_by_vc(t0a, t1a, t2a, t3a, flit); endmethod
    method Action put_top_b(VCFlit#(data_t) flit);    trace_arrive("T", 1, flit); enq_by_vc(t0b, t1b, t2b, t3b, flit); endmethod
    method Action put_bottom_a(VCFlit#(data_t) flit);  trace_arrive("B", 0, flit); enq_by_vc(b0a, b1a, b2a, b3a, flit); endmethod
    method Action put_bottom_b(VCFlit#(data_t) flit);  trace_arrive("B", 1, flit); enq_by_vc(b0b, b1b, b2b, b3b, flit); endmethod
    method Action put_left_a(VCFlit#(data_t) flit);    trace_arrive("L", 0, flit); enq_by_vc(l0a, l1a, l2a, l3a, flit); endmethod
    method Action put_left_b(VCFlit#(data_t) flit);    trace_arrive("L", 1, flit); enq_by_vc(l0b, l1b, l2b, l3b, flit); endmethod
    method Action put_right_a(VCFlit#(data_t) flit);   trace_arrive("R", 0, flit); enq_by_vc(r0a, r1a, r2a, r3a, flit); endmethod
    method Action put_right_b(VCFlit#(data_t) flit);   trace_arrive("R", 1, flit); enq_by_vc(r0b, r1b, r2b, r3b, flit); endmethod

    interface ext_in = cons(e0, cons(e1, cons(e2, cons(e3, nil))));

    method Action set_location(UInt#(32) x, UInt#(32) y) if (!location_set);
        relocated_x <= tagged Valid truncate(x);
        relocated_y <= tagged Valid truncate(y);
        location_set <= True;
    endmethod
    method Bool location_initialized = location_set;

    method UInt#(32) stats_demand_top = stats_dem_t;
    method UInt#(32) stats_demand_bottom = stats_dem_b;
    method UInt#(32) stats_demand_left = stats_dem_l;
    method UInt#(32) stats_demand_right = stats_dem_r;
    method UInt#(32) stats_contention_top = stats_con_t;
    method UInt#(32) stats_contention_bottom = stats_con_b;
    method UInt#(32) stats_contention_left = stats_con_l;
    method UInt#(32) stats_contention_right = stats_con_r;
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
    method Action set_location(UInt#(32) x, UInt#(32) y,
        UInt#(32) chip_x, UInt#(32) chip_y, UInt#(32) corner_x, UInt#(32) corner_y);
    method Bool location_initialized;
    method ActionValue#(VCDataFlit) get_next();
    method Action put_credit(VCCreditFlit credit);
    interface RecvCommit#(DataWithTarget) recv;
    method UInt#(32) stats_blocked_count;
endinterface

module mkVCInputUnit#(Integer initial_credit, Int#(32) x, Int#(32) y, Int#(32) corner_x, Int#(32) corner_y, UInt#(32) chip_x0, UInt#(32) chip_y0, UInt#(32) chip_w, UInt#(32) chip_h, VCID vc_id, Bit#(4) port_id) (VCInputUnitIfc);
    Reg#(Maybe#(Int#(32))) relocated_current_x <- mkConfigReg(tagged Invalid);
    Int#(32) current_x = fromMaybe(x, relocated_current_x);
    Reg#(Maybe#(Int#(32))) relocated_current_y <- mkConfigReg(tagged Invalid);
    Int#(32) current_y = fromMaybe(y, relocated_current_y);
    Reg#(Maybe#(Int#(32))) relocated_current_corner_x <- mkConfigReg(tagged Invalid);
    Int#(32) current_corner_x = fromMaybe(corner_x, relocated_current_corner_x);
    Reg#(Maybe#(Int#(32))) relocated_current_corner_y <- mkConfigReg(tagged Invalid);
    Int#(32) current_corner_y = fromMaybe(corner_y, relocated_current_corner_y);
    Reg#(Maybe#(UInt#(32))) relocated_current_chip_x <- mkConfigReg(tagged Invalid);
    UInt#(32) current_chip_x = fromMaybe(chip_x0, relocated_current_chip_x);
    Reg#(Maybe#(UInt#(32))) relocated_current_chip_y <- mkConfigReg(tagged Invalid);
    UInt#(32) current_chip_y = fromMaybe(chip_y0, relocated_current_chip_y);
    Reg#(Bool) location_set <- mkReg(False);
    XLoc xl = unpack(truncate(pack(current_x)));
    YLoc yl = unpack(truncate(pack(current_y)));

    // This input unit sits at the chip's scheduler-injection corner: such corners
    // inject scheduler traffic without participating in credit flow control.
    Bool is_corner = (current_x == current_corner_x && current_y == current_corner_y);

    Wire#(DataWithTarget) data_attached <- mkWire;
    Wire#(Bool) accepted <- mkDWire(False);
    FIFOF#(DataWithTarget) data_in <- mkPipelineFIFOF;
    Reg#(CreditCount) credit_reg[2] <- mkCReg(2, fromInteger(initial_credit));
    Reg#(Maybe#(Tuple2#(XLoc, YLoc))) last_target <- mkReg(tagged Invalid);

    VCDebugDisplayIfc dbg <- mkVCDebugDisplay;

    Reg#(UInt#(32)) stats_blocked <- mkConfigReg(0);

    Bool is_non_zero_dest = (data_attached.x != 0 || data_attached.y != 0);

    // Credit-less cross-chip streaming: a flit whose target lies outside THIS chip's
    // absolute coordinate window is not credit-controlled (no credit is spent here and,
    // symmetrically, the destination output unit on the other chip emits no return credit).
    // This is what lets MultiChipSystem drop the cross-chip credit-edge bridge safely: no
    // credit flit ever needs to traverse a chip boundary. On-chip streams are unaffected.
    UInt#(32) tgt_x = unpack(zeroExtend(pack(data_attached.x)));
    UInt#(32) tgt_y = unpack(zeroExtend(pack(data_attached.y)));
`ifdef CHIPLET_SYSTEM
    // ChipletSystem connects return-credit edges; remote data spends credits
    // exactly like local data. The legacy MultiChipSystem remains credit-less.
    Bool is_off_chip_target = False;
`else
    Bool is_off_chip_target = is_non_zero_dest &&
        ((tgt_x < current_chip_x) || (tgt_x >= current_chip_x + chip_w) ||
         (tgt_y < current_chip_y) || (tgt_y >= current_chip_y + chip_h));
`endif

    Bool is_credit_relevant = !is_corner && is_non_zero_dest && !vc_data_is_credit_free(data_attached.data) && !is_off_chip_target;

    Bool is_new_target = False;
    if (is_credit_relevant &&& last_target matches tagged Valid {.lx, .ly})
        is_new_target = (lx != data_attached.x || ly != data_attached.y);

    rule handle_input if (credit_reg[1] > 0 || is_corner || !is_non_zero_dest || vc_data_is_credit_free(data_attached.data) || is_off_chip_target || is_new_target);
        `ifdef DEBUG_INTERCONNECT
        let t <- get_time();
        dbg.log_cu_to_ic(data_attached.data, t, port_id, current_x, current_y, unpack(zeroExtend(pack(data_attached.x))), unpack(zeroExtend(pack(data_attached.y))));
        `endif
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

    rule count_iu_blocked if (credit_reg[0] == 0 && !is_corner);
        if (`DEBUG_IC_STATS != 0) stats_blocked <= stats_blocked + 1;
    endrule

    method ActionValue#(VCDataFlit) get_next();
        data_in.deq;
        ChannelMessage cm = unpack(data_in.first.data);
        if (`DEBUG_IC_ORDER != 0)
            $display("[%0t] ICORD INJECT node=(%0d,%0d) vc=%0d ej=%0d dst=(%0d,%0d) fp=%08h msg=",
                     $time, xl, yl, vc_id, pack(cm.id.pid),
                     data_in.first.x, data_in.first.y,
                     vc_flit_fp(data_in.first.data), fshow(cm));
        return VCDataFlit {
            vc: vc_id,                        // source output port i (unchanged)
            eject_port: pack(cm.id.pid),      // destination input port j = target gpid.pid
            data: data_in.first.data,
            src_x: xl, src_y: yl,
            x: data_in.first.x, y: data_in.first.y
        };
    endmethod

    method Action put_credit(VCCreditFlit credit);
        if (!is_corner &&& (credit.src_x != 0 || credit.src_y != 0)) begin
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

    method Action set_location(UInt#(32) new_x, UInt#(32) new_y,
        UInt#(32) chip_x, UInt#(32) chip_y, UInt#(32) new_corner_x, UInt#(32) new_corner_y) if (!location_set);
        relocated_current_x <= tagged Valid unpack(pack(new_x));
        relocated_current_y <= tagged Valid unpack(pack(new_y));
        relocated_current_chip_x <= tagged Valid chip_x;
        relocated_current_chip_y <= tagged Valid chip_y;
        relocated_current_corner_x <= tagged Valid unpack(pack(new_corner_x));
        relocated_current_corner_y <= tagged Valid unpack(pack(new_corner_y));
        location_set <= True;
    endmethod
    method Bool location_initialized = location_set;
    method UInt#(32) stats_blocked_count = stats_blocked;
endmodule

// ============================================================================
// VCOutputUnit
// ============================================================================

interface VCOutputUnitIfc;
    method Action set_location(UInt#(32) x, UInt#(32) y,
        UInt#(32) chip_x, UInt#(32) chip_y);
    method Bool location_initialized;
    method Action put(VCDataFlit data);
    method ActionValue#(VCCreditFlit) get_credit();
    interface SendCommit#(ChannelMessageBits) send;
    // Dedicated egress for privileged control traffic (Tag_Response) so it bypasses
    // the in-order `data_out` FIFO and is never blocked behind stalled data.
    interface SendCommit#(ChannelMessageBits) send_ctrl;
    interface SendCommit#(Maybe#(ChannelMessageBits)) send_maybe;
    method UInt#(32) stats_starved_count;
    method UInt#(32) stats_delivered_count;
    method UInt#(32) stats_consumer_stall_count;
    method UInt#(32) stats_credit_stall_count;
endinterface

module mkVCOutputUnit#(Int#(32) x, Int#(32) y, Integer num_credits, UInt#(32) chip_x0, UInt#(32) chip_y0, UInt#(32) chip_w, UInt#(32) chip_h, VCID vc_id, Bit#(4) port_id) (VCOutputUnitIfc);
    Reg#(Maybe#(Int#(32))) relocated_current_x <- mkConfigReg(tagged Invalid);
    Int#(32) current_x = fromMaybe(x, relocated_current_x);
    Reg#(Maybe#(Int#(32))) relocated_current_y <- mkConfigReg(tagged Invalid);
    Int#(32) current_y = fromMaybe(y, relocated_current_y);
    Reg#(Maybe#(UInt#(32))) relocated_current_chip_x <- mkConfigReg(tagged Invalid);
    UInt#(32) current_chip_x = fromMaybe(chip_x0, relocated_current_chip_x);
    Reg#(Maybe#(UInt#(32))) relocated_current_chip_y <- mkConfigReg(tagged Invalid);
    UInt#(32) current_chip_y = fromMaybe(chip_y0, relocated_current_chip_y);
    Reg#(Bool) location_set <- mkReg(False);
    XLoc xl = unpack(truncate(pack(current_x)));
    YLoc yl = unpack(truncate(pack(current_y)));

    FIFOF#(VCCreditFlit) credit_fifo <- mkPipelineFIFOF;
    FIFOF#(VCDataFlit) data_out <- mkSizedBypassFIFOF(num_credits + 10);
    // Privileged control traffic (Tag_Response) is demuxed here at ingress so it
    // never queues behind data in data_out. It is credit-free, so this lane needs
    // no credit_fifo interaction.
    FIFOF#(VCDataFlit) ctrl_out <- mkSizedBypassFIFOF(num_credits + 10);
    PulseWire ack_pulse <- mkPulseWire;
    PulseWire ctrl_ack_pulse <- mkPulseWire;

    Reg#(Bool) stats_active <- mkConfigReg(False);
    Reg#(UInt#(32)) stats_starved <- mkConfigReg(0);
    Reg#(UInt#(32)) stats_delivered <- mkConfigReg(0);

    `ifdef DEBUG_INTERCONNECT
    VCDebugDisplayIfc dbg <- mkVCDebugDisplay;
    // Separate instance so do_ack and do_ack_ctrl never contend for the same
    // (synthesized) display method in a cycle.
    VCDebugDisplayIfc dbg_ctrl <- mkVCDebugDisplay;
    `endif

    (* fire_when_enabled *)
    rule do_ack if (ack_pulse);
        let data = data_out.first;
        `ifdef DEBUG_INTERCONNECT
        let t <- get_time();
        dbg.log_ic_to_cu(data.data, t, port_id, unpack(zeroExtend(pack(data.src_x))), unpack(zeroExtend(pack(data.src_y))), current_x, current_y);
        `endif
        data_out.deq;
        // Symmetric to the input unit's off-chip check: if this flit originated on another
        // chip, its source spent no credit, so we must emit no return credit (otherwise a
        // credit flit would need to cross the boundary that MultiChipSystem no longer bridges).
        UInt#(32) src_x = unpack(zeroExtend(pack(data.src_x)));
        UInt#(32) src_y = unpack(zeroExtend(pack(data.src_y)));
`ifdef CHIPLET_SYSTEM
        Bool off_chip_source = False;
`else
        Bool off_chip_source =
            (src_x < current_chip_x) || (src_x >= current_chip_x + chip_w) ||
            (src_y < current_chip_y) || (src_y >= current_chip_y + chip_h);
`endif
        if (!vc_data_is_credit_free(data.data) && !off_chip_source)
            credit_fifo.enq(VCCreditFlit {
                vc: vc_id,
                eject_port: data.vc,   // return credit to the source's output port i (data flit's vc)
                src_x: xl, src_y: yl,
                x: data.src_x, y: data.src_y, data: ?
            });
        stats_active <= True;
        stats_delivered <= stats_delivered + 1;
    endrule

    // Privileged-lane egress: drain ctrl_out on ack. Tag_Response is credit-free,
    // so (unlike do_ack) no credit is returned. Kept off the shared stats regs to
    // avoid a scheduling conflict with the fire_when_enabled do_ack.
    (* fire_when_enabled *)
    rule do_ack_ctrl if (ctrl_ack_pulse);
        let data = ctrl_out.first;
        `ifdef DEBUG_INTERCONNECT
        let t <- get_time();
        dbg_ctrl.log_ic_to_cu(data.data, t, port_id, unpack(zeroExtend(pack(data.src_x))), unpack(zeroExtend(pack(data.src_y))), current_x, current_y);
        `endif
        ctrl_out.deq;
    endrule

    rule count_ou_starved if (stats_active && !data_out.notEmpty);
        stats_starved <= stats_starved + 1;
    endrule

    Reg#(UInt#(32)) stats_consumer_stall <- mkConfigReg(0);
    Reg#(UInt#(32)) stats_credit_stall <- mkConfigReg(0);

    rule count_ou_consumer_stall if (data_out.notEmpty && credit_fifo.notFull && !ack_pulse);
        if (`DEBUG_IC_STATS != 0) stats_consumer_stall <= stats_consumer_stall + 1;
    endrule

    rule count_ou_credit_stall if (data_out.notEmpty && !credit_fifo.notFull);
        if (`DEBUG_IC_STATS != 0) stats_credit_stall <= stats_credit_stall + 1;
    endrule

    // Demux privileged control (Tag_Response) onto the bypass lane at ingress, so
    // it never sits behind data in data_out (the head-of-line block).
    method Action put(VCDataFlit data);
        if (vc_data_is_privileged(data.data))
            ctrl_out.enq(data);
        else
            data_out.enq(data);
    endmethod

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

    // Privileged control lane: credit-free, so not gated on credit_fifo. Draining
    // this is independent of data_out, eliminating head-of-line blocking.
    interface SendCommit send_ctrl;
        method ChannelMessageBits dataout() if (ctrl_out.notEmpty);
            return ctrl_out.first.data;
        endmethod
        method Action ack();
            if (ctrl_out.notEmpty)
                ctrl_ack_pulse.send();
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

    method Action set_location(UInt#(32) new_x, UInt#(32) new_y,
        UInt#(32) chip_x, UInt#(32) chip_y) if (!location_set);
        relocated_current_x <= tagged Valid unpack(pack(new_x));
        relocated_current_y <= tagged Valid unpack(pack(new_y));
        relocated_current_chip_x <= tagged Valid chip_x;
        relocated_current_chip_y <= tagged Valid chip_y;
        location_set <= True;
    endmethod
    method Bool location_initialized = location_set;
    method UInt#(32) stats_starved_count = stats_starved;
    method UInt#(32) stats_delivered_count = stats_delivered;
    method UInt#(32) stats_consumer_stall_count = stats_consumer_stall;
    method UInt#(32) stats_credit_stall_count = stats_credit_stall;
endmodule

// ============================================================================
// VCInterconnect
// ============================================================================

interface VCInterconnectIfc#(numeric type width, numeric type height, numeric type num_ports);
    method Action set_location(UInt#(32) x, UInt#(32) y);
    method Bool location_initialized;
    interface Vector#(height, Vector#(width, Vector#(num_ports, RecvCommit#(DataWithTarget)))) recv;
    interface Vector#(height, Vector#(width, Vector#(num_ports, SendCommit#(ChannelMessageBits)))) get;
    // Privileged control egress (Tag_Response), one per (node, port), separate from
    // `get` so responses are never head-of-line blocked behind data.
    interface Vector#(height, Vector#(width, Vector#(num_ports, SendCommit#(ChannelMessageBits)))) get_ctrl;
    interface Vector#(height, Vector#(width, Vector#(num_ports, SendCommit#(Maybe#(ChannelMessageBits))))) get_maybe;
    // Cross-chip boundary edge ports (data + credit networks, both VC sublanes).
    // left/right are indexed by row (height); top/bottom by column (width).
    interface Vector#(height, VCRouterEdge#(ChannelMessageBits)) data_edge_left;
    interface Vector#(height, VCRouterEdge#(ChannelMessageBits)) data_edge_right;
    interface Vector#(width,  VCRouterEdge#(ChannelMessageBits)) data_edge_top;
    interface Vector#(width,  VCRouterEdge#(ChannelMessageBits)) data_edge_bottom;
    interface Vector#(height, VCRouterEdge#(Credit)) credit_edge_left;
    interface Vector#(height, VCRouterEdge#(Credit)) credit_edge_right;
    interface Vector#(width,  VCRouterEdge#(Credit)) credit_edge_top;
    interface Vector#(width,  VCRouterEdge#(Credit)) credit_edge_bottom;
endinterface

// x_off/y_off shift this interconnect's routers into a larger absolute coordinate
// grid so XY routing flows seamlessly across chip boundaries (see mkMultiChipSystem).
module mkVCInterconnect#(Integer initial_credit, UInt#(32) x_off, UInt#(32) y_off) (VCInterconnectIfc#(width, height, num_ports))
    provisos (Add#(1, _a, num_ports), Add#(num_ports, 0, 4));

    Reg#(Bool) location_set <- mkReg(False);
    Int#(32) nports = fromInteger(valueOf(num_ports));
    Int#(32) corner_x = unpack(pack(x_off));
    Int#(32) corner_y = unpack(pack(y_off));

    Vector#(height, Vector#(width, Vector#(num_ports, VCInputUnitIfc))) input_units = newVector;
    Vector#(height, Vector#(width, Vector#(num_ports, VCOutputUnitIfc))) output_units = newVector;
    Vector#(height, Vector#(width, VCRouterIfc#(ChannelMessageBits, num_ports))) data_routers = newVector;
    Vector#(height, Vector#(width, VCRouterIfc#(Credit, num_ports))) credit_routers = newVector;

    Vector#(height, Vector#(width, Reg#(UInt#(32)))) right_util_a = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) right_util_b = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) left_util_a = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) left_util_b = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) down_util_a = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) down_util_b = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) up_util_a = newVector;
    Vector#(height, Vector#(width, Reg#(UInt#(32)))) up_util_b = newVector;
    Vector#(height, Vector#(width, Vector#(num_ports, Reg#(UInt#(32))))) ext_util = newVector;
    Reg#(UInt#(32)) stats_cycle <- mkConfigReg(0);

    for (Integer sy = 0; sy < valueOf(height); sy = sy + 1)
        for (Integer sx = 0; sx < valueOf(width); sx = sx + 1) begin
            right_util_a[sy][sx] <- mkConfigReg(0); right_util_b[sy][sx] <- mkConfigReg(0);
            left_util_a[sy][sx] <- mkConfigReg(0);  left_util_b[sy][sx] <- mkConfigReg(0);
            down_util_a[sy][sx] <- mkConfigReg(0);  down_util_b[sy][sx] <- mkConfigReg(0);
            up_util_a[sy][sx] <- mkConfigReg(0);    up_util_b[sy][sx] <- mkConfigReg(0);
            for (Integer sp = 0; sp < valueOf(num_ports); sp = sp + 1)
                ext_util[sy][sx][sp] <- mkConfigReg(0);
        end

    for (Int#(32) y = 0; y < fromInteger(valueOf(height)); y = y + 1) begin
        for (Int#(32) x = 0; x < fromInteger(valueOf(width)); x = x + 1) begin
            // Absolute coordinates (local index shifted by the chip offset).
            UInt#(32) abs_x_u = x_off + unpack(pack(x));
            UInt#(32) abs_y_u = y_off + unpack(pack(y));
            Int#(32)  abs_x = unpack(pack(abs_x_u));
            Int#(32)  abs_y = unpack(pack(abs_y_u));
            data_routers[y][x] <- mkVCChannelMessageRouter(abs_x_u, abs_y_u);
            credit_routers[y][x] <- mkVCCreditRouter(abs_x_u, abs_y_u);

            for (Int#(32) p = 0; p < nports; p = p + 1) begin
                VCID vc = truncate(pack(p));
                Bit#(4) pid = truncate(pack(p));
                input_units[y][x][p] <- mkVCInputUnit(initial_credit, abs_x, abs_y, corner_x, corner_y, x_off, y_off, fromInteger(valueOf(width)), fromInteger(valueOf(height)), vc, pid);
                output_units[y][x][p] <- mkVCOutputUnit(abs_x, abs_y, initial_credit, x_off, y_off, fromInteger(valueOf(width)), fromInteger(valueOf(height)), vc, pid);

                rule connect_iu_to_dr;
                    let flit <- input_units[y][x][p].get_next();
                    data_routers[y][x].ext_in[p].enq(flit);
                endrule

                rule connect_credit_out;
                    let cr <- output_units[y][x][p].get_credit();
                    credit_routers[y][x].ext_in[p].enq(cr);
                endrule
            end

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

            rule cr_to_iu_0; let f = credit_routers[y][x].out_ext_0.dataout(); credit_routers[y][x].out_ext_0.ack(); input_units[y][x][0].put_credit(f); endrule
            rule cr_to_iu_1; let f = credit_routers[y][x].out_ext_1.dataout(); credit_routers[y][x].out_ext_1.ack(); input_units[y][x][1].put_credit(f); endrule
            rule cr_to_iu_2; let f = credit_routers[y][x].out_ext_2.dataout(); credit_routers[y][x].out_ext_2.ack(); input_units[y][x][2].put_credit(f); endrule
            rule cr_to_iu_3; let f = credit_routers[y][x].out_ext_3.dataout(); credit_routers[y][x].out_ext_3.ack(); input_units[y][x][3].put_credit(f); endrule
        end
    end

    // Horizontal connections (per-lane independent)
    for (Int#(32) y = 0; y < fromInteger(valueOf(height)); y = y + 1) begin
        for (Int#(32) x = 0; x < fromInteger(valueOf(width)) - 1; x = x + 1) begin
            rule connect_data_right_0;
                let f = data_routers[y][x].out_right_0.dataout();
                data_routers[y][x].out_right_0.ack();
                data_routers[y][x+1].put_left_a(f);
                if (`DEBUG_IC_STATS != 0) right_util_a[y][x] <= right_util_a[y][x] + 1;
            endrule
            rule connect_data_right_1;
                let f = data_routers[y][x].out_right_1.dataout();
                data_routers[y][x].out_right_1.ack();
                data_routers[y][x+1].put_left_b(f);
                if (`DEBUG_IC_STATS != 0) right_util_b[y][x] <= right_util_b[y][x] + 1;
            endrule
            rule connect_data_left_0;
                let f = data_routers[y][x+1].out_left_0.dataout();
                data_routers[y][x+1].out_left_0.ack();
                data_routers[y][x].put_right_a(f);
                if (`DEBUG_IC_STATS != 0) left_util_a[y][x+1] <= left_util_a[y][x+1] + 1;
            endrule
            rule connect_data_left_1;
                let f = data_routers[y][x+1].out_left_1.dataout();
                data_routers[y][x+1].out_left_1.ack();
                data_routers[y][x].put_right_b(f);
                if (`DEBUG_IC_STATS != 0) left_util_b[y][x+1] <= left_util_b[y][x+1] + 1;
            endrule
            rule connect_credit_right_0;
                let f = credit_routers[y][x].out_right_0.dataout();
                credit_routers[y][x].out_right_0.ack();
                credit_routers[y][x+1].put_left_a(f);
            endrule
            rule connect_credit_right_1;
                let f = credit_routers[y][x].out_right_1.dataout();
                credit_routers[y][x].out_right_1.ack();
                credit_routers[y][x+1].put_left_b(f);
            endrule
            rule connect_credit_left_0;
                let f = credit_routers[y][x+1].out_left_0.dataout();
                credit_routers[y][x+1].out_left_0.ack();
                credit_routers[y][x].put_right_a(f);
            endrule
            rule connect_credit_left_1;
                let f = credit_routers[y][x+1].out_left_1.dataout();
                credit_routers[y][x+1].out_left_1.ack();
                credit_routers[y][x].put_right_b(f);
            endrule
        end
    end

    // Vertical connections (per-lane independent)
    for (Int#(32) y = 0; y < fromInteger(valueOf(height)) - 1; y = y + 1) begin
        for (Int#(32) x = 0; x < fromInteger(valueOf(width)); x = x + 1) begin
            rule connect_data_down_0;
                let f = data_routers[y][x].out_bottom_0.dataout();
                data_routers[y][x].out_bottom_0.ack();
                data_routers[y+1][x].put_top_a(f);
                if (`DEBUG_IC_STATS != 0) down_util_a[y][x] <= down_util_a[y][x] + 1;
            endrule
            rule connect_data_down_1;
                let f = data_routers[y][x].out_bottom_1.dataout();
                data_routers[y][x].out_bottom_1.ack();
                data_routers[y+1][x].put_top_b(f);
                if (`DEBUG_IC_STATS != 0) down_util_b[y][x] <= down_util_b[y][x] + 1;
            endrule
            rule connect_data_up_0;
                let f = data_routers[y+1][x].out_top_0.dataout();
                data_routers[y+1][x].out_top_0.ack();
                data_routers[y][x].put_bottom_a(f);
                if (`DEBUG_IC_STATS != 0) up_util_a[y+1][x] <= up_util_a[y+1][x] + 1;
            endrule
            rule connect_data_up_1;
                let f = data_routers[y+1][x].out_top_1.dataout();
                data_routers[y+1][x].out_top_1.ack();
                data_routers[y][x].put_bottom_b(f);
                if (`DEBUG_IC_STATS != 0) up_util_b[y+1][x] <= up_util_b[y+1][x] + 1;
            endrule
            rule connect_credit_down_0;
                let f = credit_routers[y][x].out_bottom_0.dataout();
                credit_routers[y][x].out_bottom_0.ack();
                credit_routers[y+1][x].put_top_a(f);
            endrule
            rule connect_credit_down_1;
                let f = credit_routers[y][x].out_bottom_1.dataout();
                credit_routers[y][x].out_bottom_1.ack();
                credit_routers[y+1][x].put_top_b(f);
            endrule
            rule connect_credit_up_0;
                let f = credit_routers[y+1][x].out_top_0.dataout();
                credit_routers[y+1][x].out_top_0.ack();
                credit_routers[y][x].put_bottom_a(f);
            endrule
            rule connect_credit_up_1;
                let f = credit_routers[y+1][x].out_top_1.dataout();
                credit_routers[y+1][x].out_top_1.ack();
                credit_routers[y][x].put_bottom_b(f);
            endrule
        end
    end

    rule ic_stats_tick if (`DEBUG_IC_STATS != 0);
        stats_cycle <= stats_cycle + 1;
        if ((stats_cycle % 256) == 0) begin
            for (Integer iy = 0; iy < valueOf(height); iy = iy + 1)
                for (Integer ix = 0; ix < valueOf(width); ix = ix + 1) begin
                    $display("[IC_STATS CC:%0d] LINK %0d %0d R:%0d L:%0d D:%0d U:%0d E0:%0d E1:%0d E2:%0d E3:%0d",
                        stats_cycle, ix, iy,
                        right_util_a[iy][ix] + right_util_b[iy][ix],
                        left_util_a[iy][ix] + left_util_b[iy][ix],
                        down_util_a[iy][ix] + down_util_b[iy][ix],
                        up_util_a[iy][ix] + up_util_b[iy][ix],
                        ext_util[iy][ix][0], ext_util[iy][ix][1],
                        ext_util[iy][ix][2], ext_util[iy][ix][3]);
                    for (Integer ip = 0; ip < valueOf(num_ports); ip = ip + 1) begin
                        $display("[IC_STATS CC:%0d] OUTPUT %0d %0d %0d STARVED:%0d DELIVERED:%0d CONS_STALL:%0d CRED_STALL:%0d",
                            stats_cycle, ix, iy, ip,
                            output_units[iy][ix][ip].stats_starved_count,
                            output_units[iy][ix][ip].stats_delivered_count,
                            output_units[iy][ix][ip].stats_consumer_stall_count,
                            output_units[iy][ix][ip].stats_credit_stall_count);
                        $display("[IC_STATS CC:%0d] INPUT %0d %0d %0d BLOCKED:%0d",
                            stats_cycle, ix, iy, ip,
                            input_units[iy][ix][ip].stats_blocked_count);
                    end
                    $display("[IC_STATS CC:%0d] ROUTER %0d %0d DEMAND T:%0d B:%0d L:%0d R:%0d CONTENTION T:%0d B:%0d L:%0d R:%0d",
                        stats_cycle, ix, iy,
                        data_routers[iy][ix].stats_demand_top,
                        data_routers[iy][ix].stats_demand_bottom,
                        data_routers[iy][ix].stats_demand_left,
                        data_routers[iy][ix].stats_demand_right,
                        data_routers[iy][ix].stats_contention_top,
                        data_routers[iy][ix].stats_contention_bottom,
                        data_routers[iy][ix].stats_contention_left,
                        data_routers[iy][ix].stats_contention_right);
                end
        end
    endrule

    function RecvCommit#(DataWithTarget) do_recv(VCInputUnitIfc u) = u.recv;
    function SendCommit#(ChannelMessageBits) do_send(VCOutputUnitIfc u) = u.send;
    function SendCommit#(ChannelMessageBits) do_send_ctrl(VCOutputUnitIfc u) = u.send_ctrl;
    function SendCommit#(Maybe#(ChannelMessageBits)) do_send_maybe(VCOutputUnitIfc u) = u.send_maybe;

    // Boundary edge constructors (pick the outermost router in each direction).
    Integer w_last = valueOf(width) - 1;
    Integer h_last = valueOf(height) - 1;

    function VCRouterEdge#(ChannelMessageBits) d_left(Integer i)   = mkRouterEdgeLeft(data_routers[i][0]);
    function VCRouterEdge#(ChannelMessageBits) d_right(Integer i)  = mkRouterEdgeRight(data_routers[i][w_last]);
    function VCRouterEdge#(ChannelMessageBits) d_top(Integer j)    = mkRouterEdgeTop(data_routers[0][j]);
    function VCRouterEdge#(ChannelMessageBits) d_bottom(Integer j) = mkRouterEdgeBottom(data_routers[h_last][j]);
    function VCRouterEdge#(Credit) c_left(Integer i)   = mkRouterEdgeLeft(credit_routers[i][0]);
    function VCRouterEdge#(Credit) c_right(Integer i)  = mkRouterEdgeRight(credit_routers[i][w_last]);
    function VCRouterEdge#(Credit) c_top(Integer j)    = mkRouterEdgeTop(credit_routers[0][j]);
    function VCRouterEdge#(Credit) c_bottom(Integer j) = mkRouterEdgeBottom(credit_routers[h_last][j]);

    // Only method arguments carry runtime coordinates down the hierarchy.
    // Child constructors above deliberately retain the static x_off/y_off.
    method Action set_location(UInt#(32) x, UInt#(32) y) if (!location_set);
        for (Integer iy = 0; iy < valueOf(height); iy = iy + 1)
            for (Integer ix = 0; ix < valueOf(width); ix = ix + 1) begin
                UInt#(32) absolute_x = x + fromInteger(ix);
                UInt#(32) absolute_y = y + fromInteger(iy);
                data_routers[iy][ix].set_location(absolute_x, absolute_y);
                credit_routers[iy][ix].set_location(absolute_x, absolute_y);
                for (Integer ip = 0; ip < valueOf(num_ports); ip = ip + 1) begin
                    input_units[iy][ix][ip].set_location(absolute_x, absolute_y, x, y, x, y);
                    output_units[iy][ix][ip].set_location(absolute_x, absolute_y, x, y);
                end
            end
        location_set <= True;
    endmethod
    method Bool location_initialized = location_set;

    interface recv = map(map(map(do_recv)), input_units);
    interface get = map(map(map(do_send)), output_units);
    interface get_ctrl = map(map(map(do_send_ctrl)), output_units);
    interface get_maybe = map(map(map(do_send_maybe)), output_units);

    interface data_edge_left   = genWith(d_left);
    interface data_edge_right  = genWith(d_right);
    interface data_edge_top    = genWith(d_top);
    interface data_edge_bottom = genWith(d_bottom);
    interface credit_edge_left   = genWith(c_left);
    interface credit_edge_right  = genWith(c_right);
    interface credit_edge_top    = genWith(c_top);
    interface credit_edge_bottom = genWith(c_bottom);
endmodule
