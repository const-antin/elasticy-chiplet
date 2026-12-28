package PMUSpillMeshRouter;

// ============================================================================
// mkPMUSpillMeshRouter -- Module 4 of the Modular Multi-Hop PMU Architecture
//
// Responsibilities:
//   1. Hole-aware XY point-to-point routing (routingDirection) for Dealloc,
//      ReqData, Upd, and AccumAck across arbitrary multi-hop chiplets.
//   2. Canonical XY Spanning-Tree ReqSpace Broadcast & RspSpace Reduction for
//      arbitrary BFS_DEPTH = 1..64:
//        - Origin -> {E, W, N, S} & nbr
//        - From W -> {E, N, S}    & nbr
//        - From E -> {W, N, S}    & nbr
//        - From S -> {N}          & nbr
//        - From N -> {S}          & nbr
//      Visits every reachable PMU within Manhattan radius BFS_DEPTH at most
//      once (0 exponential 3^D storm, 100% acyclic XY channel DAG), checks
//      local donor FIRST before downstream fanout, selects the closest
//      Manhattan-distance Yes lease, and returns any surplus Yes leases via
//      msgDealloc.
//   3. Bulk NoC demux (load/footer responses -> clientPort, remote AccumAck ->
//      clientPort, remote Store/Close/Accum -> donorPort) and fair round-robin
//      outbound NoC mux (donor replies <-> client stores/accum/close).
//
// Pure ASCII comments only. Zero manual urgency pragmas.
// ============================================================================

import Vector::*;
import FIFOF::*;
import ConfigReg::*;
import GetPut::*;

import Parameters::*;
import PMUTypes::*;
import PMUModularIfcs::*;

typedef enum {
    TR_IDLE       = 2'd0,
    TR_WAIT_LOCAL = 2'd1,
    TR_FANOUT     = 2'd2
} TransitSpaceState deriving (Bits, Eq, FShow);

function Get#(t) fifofToGet(FIFOF#(t) f) provisos (Bits#(t, wt));
    return interface Get;
        method ActionValue#(t) get() if (f.notEmpty);
            f.deq;
            return f.first;
        endmethod
    endinterface;
endfunction

function Put#(t) fifofToPut(FIFOF#(t) f) provisos (Bits#(t, wt));
    return interface Put;
        method Action put(t x) if (f.notFull);
            f.enq(x);
        endmethod
    endinterface;
endfunction

function UInt#(8) manhattanDist(PMUCoord x1, PMUCoord y1, PMUCoord x2, PMUCoord y2);
    PMUCoord dx = (x1 > x2) ? (x1 - x2) : (x2 - x1);
    PMUCoord dy = (y1 > y2) ? (y1 - y2) : (y2 - y1);
    return extend(dx) + extend(dy);
endfunction

// PMUDir encoding (PMUTypes.bsv): 0 = DIR_N (+y), 1 = DIR_S (-y), 2 = DIR_W (-x), 3 = DIR_E (+x)
function Bit#(NUM_DIRS) xySpanningChildren(Bit#(2) in_dir);
    return case (in_dir)
        2'd2: 4'b1011; // From W (moving East)  -> {E(3), S(1), N(0)}
        2'd3: 4'b0111; // From E (moving West)  -> {W(2), S(1), N(0)}
        2'd1: 4'b0001; // From S (moving North) -> {N(0)}
        2'd0: 4'b0010; // From N (moving South) -> {S(1)}
    endcase;
endfunction

(* synthesize *)
module mkPMUSpillMeshRouter#(PMUCoord px_loc, PMUCoord py_loc, Bit#(NUM_DIRS) nbr_loc)(PMUSpillMeshRouterIfc);

    Reg#(PMUCoord)       rg_ox         <- mkConfigReg(0);
    Reg#(PMUCoord)       rg_oy         <- mkConfigReg(0);
    Reg#(Bit#(NUM_DIRS)) rg_cross_dirs <- mkConfigReg(0);

    PMUCoord       px  = px_loc + rg_ox;
    PMUCoord       py  = py_loc + rg_oy;
    Bit#(NUM_DIRS) nbr = nbr_loc | rg_cross_dirs;

    // External directional mesh FIFOs (all unguarded internally, guarded on external Get/Put)
    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits))        fifo_in_req_space  <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUReqSpaceBits))        fifo_out_req_space <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits))        fifo_in_rsp_space  <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMURspSpaceBits))        fifo_out_rsp_space <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))         fifo_in_dealloc    <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUDeallocBits))         fifo_out_dealloc   <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))             fifo_in_upd        <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUUpdBits))             fifo_out_upd       <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUAccumCompletionBits)) fifo_in_accum_ack  <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUAccumCompletionBits)) fifo_out_accum_ack <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))         fifo_in_req_data   <- replicateM(mkUGSizedFIFOF(4));
    Vector#(NUM_DIRS, FIFOF#(PMUReqDataBits))         fifo_out_req_data  <- replicateM(mkUGSizedFIFOF(4));
    FIFOF#(PMUNocBits)                                noc_in_fifo        <- mkUGSizedFIFOF(4);
    FIFOF#(PMUNocBits)                                noc_out_fifo       <- mkUGSizedFIFOF(4);

    // Client-side decoupled queues
    Reg#(Maybe#(Tuple2#(Bit#(NUM_DIRS), PMUReqSpaceBits))) rg_cli_sreq[2] <- mkCReg(2, tagged Invalid);
    FIFOF#(Tuple2#(Bit#(2), PMURspSpaceBits))              cli_srsp_q     <- mkUGSizedFIFOF(8);
    FIFOF#(PMUDeallocBits)                                 cli_dealloc_q  <- mkUGSizedFIFOF(4);
    FIFOF#(PMUReqDataBits)                                 cli_req_data_q <- mkUGSizedFIFOF(4);
    FIFOF#(PMUUpdBits)                                     cli_upd_q      <- mkUGSizedFIFOF(4);
    FIFOF#(PMUNocBits)                                     cli_noc_raw_q  <- mkUGSizedFIFOF(4);
    FIFOF#(PMUNocBits)                                     cli_load_rsp_q <- mkUGSizedFIFOF(4);
    FIFOF#(PMUAccumCompletionBits)                         cli_accum_ack_q <- mkUGSizedFIFOF(8);

    // Donor-side decoupled queues
    FIFOF#(Tuple2#(Bit#(2), PMUReqSpaceBits))              dnr_sreq_q      <- mkUGSizedFIFOF(4);
    FIFOF#(Tuple2#(Bit#(2), PMURspSpaceBits))              dnr_srsp_q      <- mkUGSizedFIFOF(4);
    FIFOF#(VirtualPointer)                                 dnr_dealloc_q   <- mkUGSizedFIFOF(8);
    FIFOF#(PMUReqDataBits)                                 dnr_req_data_q  <- mkUGSizedFIFOF(8);
    FIFOF#(PMUNocBits)                                     dnr_noc_in_q    <- mkUGSizedFIFOF(4);
    FIFOF#(PMUNocBits)                                     dnr_noc_reply_q <- mkUGSizedFIFOF(4);
    FIFOF#(PMUAccumCompletionBits)                         dnr_accum_ack_q <- mkUGSizedFIFOF(4);

    // Internal helper queues for single-writer ownership
    FIFOF#(VPReference)                                    surplus_dealloc_q <- mkUGSizedFIFOF(16);
    FIFOF#(PMUNocBits)                                     local_upd_noc_q   <- mkUGSizedFIFOF(4);
    FIFOF#(PMUAccumCompletionBits)                         noc_accum_ack_q   <- mkUGSizedFIFOF(4);

    // Per-out_dir response-owner FIFO: 3'd0..3'd3 = transit in_dir, 3'd4 = clientPort
    Vector#(NUM_DIRS, FIFOF#(Bit#(3)))                     rsp_owner_q <- replicateM(mkUGSizedFIFOF(8));

    // Per-in_dir independent spanning-tree transit collectors
    Vector#(NUM_DIRS, Reg#(TransitSpaceState))   tr_state     <- replicateM(mkReg(TR_IDLE));
    Vector#(NUM_DIRS, Reg#(PMUReqSpaceMsg))      tr_req       <- replicateM(mkRegU);
    Vector#(NUM_DIRS, Reg#(Bit#(NUM_DIRS)))      tr_to_send   <- replicateM(mkReg(0));
    Vector#(NUM_DIRS, Reg#(Bit#(NUM_DIRS)))      tr_pend_rsp  <- replicateM(mkReg(0));
    Vector#(NUM_DIRS, Reg#(Maybe#(VPReference))) tr_best_yes  <- replicateM(mkReg(tagged Invalid));
    Vector#(NUM_DIRS, Reg#(UInt#(8)))            tr_best_dist <- replicateM(mkReg(255));
    Reg#(Bit#(NUM_DIRS))                         rg_cli_synth_no <- mkReg(0);

    // Round-robin pointers
    Reg#(Bit#(2)) rg_sreq_rr      <- mkReg(0);
    Reg#(Bit#(2)) rg_srsp_rr      <- mkReg(0);
    Reg#(Bit#(2)) rg_dealloc_rr   <- mkReg(0);
    Reg#(Bit#(2)) rg_req_data_rr  <- mkReg(0);
    Reg#(Bit#(2)) rg_upd_rr       <- mkReg(0);
    Reg#(Bit#(2)) rg_accum_ack_rr <- mkReg(0);
    Reg#(Bool)    rg_noc_out_rr   <- mkReg(False);

    // ========================================================================
    // Rule 1: Canonical XY Spanning-Tree ReqSpace Broadcast & RspSpace Harvest
    // (Single syntactic enq/deq call site per FIFO -> O(1) BSC schedule time!)
    // ========================================================================
    Bool space_tree_active = isValid(rg_cli_sreq[0]) || (rg_cli_synth_no != 0) || dnr_srsp_q.notEmpty
        || (tr_state[0] != TR_IDLE) || (tr_state[1] != TR_IDLE) || (tr_state[2] != TR_IDLE) || (tr_state[3] != TR_IDLE)
        || fifo_in_req_space[0].notEmpty || fifo_in_req_space[1].notEmpty || fifo_in_req_space[2].notEmpty || fifo_in_req_space[3].notEmpty
        || fifo_in_rsp_space[0].notEmpty || fifo_in_rsp_space[1].notEmpty || fifo_in_rsp_space[2].notEmpty || fifo_in_rsp_space[3].notEmpty;

    rule step_space_tree (space_tree_active);
        Vector#(NUM_DIRS, TransitSpaceState)   nxt_state = readVReg(tr_state);
        Vector#(NUM_DIRS, Bit#(NUM_DIRS))      nxt_send  = readVReg(tr_to_send);
        Vector#(NUM_DIRS, Bit#(NUM_DIRS))      nxt_pend  = readVReg(tr_pend_rsp);
        Vector#(NUM_DIRS, Maybe#(VPReference)) nxt_best  = readVReg(tr_best_yes);
        Vector#(NUM_DIRS, UInt#(8))            nxt_dist  = readVReg(tr_best_dist);
        Bit#(NUM_DIRS)                         nxt_synth = rg_cli_synth_no;

        Vector#(NUM_DIRS, Bool)                                      has_out_req  = replicate(False);
        Vector#(NUM_DIRS, Tuple2#(Bit#(3), PMUReqSpaceBits))         out_req_val  = replicate(?);
        Vector#(NUM_DIRS, Bool)                                      has_out_rsp  = replicate(False);
        Vector#(NUM_DIRS, PMURspSpaceBits)                           out_rsp_val  = replicate(?);
        Vector#(NUM_DIRS, Bool)                                      pop_in_rsp   = replicate(False);
        Vector#(NUM_DIRS, Bool)                                      pop_in_req   = replicate(False);
        Bool                                                         has_cli_srsp = False;
        Tuple2#(Bit#(2), PMURspSpaceBits)                            cli_srsp_val = ?;
        Bool                                                         has_surplus  = False;
        VPReference                                                  surplus_val  = ?;
        Bool                                                         has_dnr_sreq = False;
        Tuple2#(Bit#(2), PMUReqSpaceBits)                            dnr_sreq_val = ?;
        Bool                                                         pop_dnr_srsp = False;
        Bool                                                         clear_cli_sreq = False;

        // Phase 1a: Launch local client ReqSpace broadcast across requested dir_mask
        if (rg_cli_sreq[0] matches tagged Valid {.dir_mask, .req_bits}) begin
            Bit#(NUM_DIRS) real_dirs = (valueOf(BFS_DEPTH) > 0) ? (dir_mask & nbr) : 4'b0000;
            Bit#(NUM_DIRS) fake_dirs = dir_mask & ~real_dirs;
            Bool all_rdy = (nxt_synth == 0);
            for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
                if (real_dirs[d] == 1'b1 && (!fifo_out_req_space[d].notFull || !rsp_owner_q[d].notFull))
                    all_rdy = False;
            end
            if (all_rdy) begin
                clear_cli_sreq = True;
                nxt_synth      = fake_dirs;
                for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
                    if (real_dirs[d] == 1'b1) begin
                        has_out_req[d] = True;
                        out_req_val[d] = tuple2(3'd4, req_bits);
                    end
                end
            end
        end

        // Phase 1b: Launch downstream spanning-tree child ReqSpace packets
        for (Integer in_i = 0; in_i < valueOf(NUM_DIRS); in_i = in_i + 1) begin
            if (nxt_state[in_i] == TR_FANOUT && nxt_send[in_i] != 0) begin
                PMUReqSpaceMsg fwd_msg = tr_req[in_i];
                fwd_msg.body.current_depth = fwd_msg.body.current_depth + 1;
                for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
                    if (nxt_send[in_i][d] == 1'b1 && !has_out_req[d]
                        && fifo_out_req_space[d].notFull && rsp_owner_q[d].notFull) begin
                        has_out_req[d]    = True;
                        out_req_val[d]    = tuple2(fromInteger(in_i), pack(fwd_msg));
                        nxt_send[in_i][d] = 1'b0;
                    end
                end
            end
        end

        // Phase 2a: Drain any synthetic No responses for unpopulated client dirs
        if (nxt_synth != 0 && cli_srsp_q.notFull) begin
            for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
                if (!has_cli_srsp && nxt_synth[d] == 1'b1) begin
                    has_cli_srsp = True;
                    cli_srsp_val = tuple2(fromInteger(d), pack(msgRspNo(px, py)));
                    nxt_synth[d] = 1'b0;
                end
            end
        end

        // Phase 2b: Round-robin harvest 1 ready incoming RspSpace packet per cycle
        Bool found_rsp = False;
        Bit#(2) rsp_d  = 0;
        for (Integer k = 0; k < valueOf(NUM_DIRS); k = k + 1) begin
            Bit#(2) d = rg_srsp_rr + fromInteger(k);
            if (!found_rsp && fifo_in_rsp_space[d].notEmpty && rsp_owner_q[d].notEmpty) begin
                Bit#(3) ow = rsp_owner_q[d].first;
                if (ow == 3'd4) begin
                    if (!has_cli_srsp && cli_srsp_q.notFull) begin
                        found_rsp = True;
                        rsp_d     = d;
                    end
                end else if (surplus_dealloc_q.notFull) begin
                    found_rsp = True;
                    rsp_d     = d;
                end
            end
        end

        if (found_rsp) begin
            Bit#(3) owner = rsp_owner_q[rsp_d].first;
            PMURspSpaceBits rbits = fifo_in_rsp_space[rsp_d].first;
            PMURspSpaceMsg rmsg = unpack(rbits);
            rg_srsp_rr <= rsp_d + 1;
            for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
                if (rsp_d == fromInteger(d))
                    pop_in_rsp[d] = True;
            end
            if (owner == 3'd4) begin
                has_cli_srsp = True;
                cli_srsp_val = tuple2(rsp_d, rbits);
            end else begin
                Bit#(2) in_d = truncate(owner);
                for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
                    if (in_d == fromInteger(i)) begin
                        nxt_pend[i] = nxt_pend[i] & ~(4'b0001 << rsp_d);
                        if (rmsg.body matches tagged Valid .sp) begin
                            UInt#(8) mdist = manhattanDist(
                                sp.loc.x, sp.loc.y,
                                tr_req[i].hdr.origin_x, tr_req[i].hdr.origin_y
                            );
                            if (nxt_best[i] matches tagged Valid .cur_best) begin
                                has_surplus = True;
                                if (mdist < nxt_dist[i]) begin
                                    surplus_val = cur_best;
                                    nxt_best[i] = tagged Valid sp.loc;
                                    nxt_dist[i] = mdist;
                                end else begin
                                    surplus_val = sp.loc;
                                end
                            end else begin
                                nxt_best[i] = tagged Valid sp.loc;
                                nxt_dist[i] = mdist;
                            end
                        end
                    end
                end
            end
        end

        // Phase 3: Emit reduced spanning-tree reply upstream once all children replied
        for (Integer in_i = 0; in_i < valueOf(NUM_DIRS); in_i = in_i + 1) begin
            if (nxt_state[in_i] == TR_FANOUT && nxt_send[in_i] == 0 && nxt_pend[in_i] == 0) begin
                if (fifo_out_rsp_space[in_i].notFull) begin
                    PMURspSpaceMsg upr = isValid(nxt_best[in_i])
                        ? msgRspYes(px, py, fromMaybe(?, nxt_best[in_i]))
                        : msgRspNo(px, py);
                    has_out_rsp[in_i] = True;
                    out_rsp_val[in_i] = pack(upr);
                    nxt_state[in_i]   = TR_IDLE;
                    nxt_best[in_i]    = tagged Invalid;
                end
            end
        end

        // Phase 4: Process local donor space response (local hit -> immediate Yes; else XY fanout)
        if (dnr_srsp_q.notEmpty) begin
            let {in_d, lrsp_bits} = dnr_srsp_q.first;
            PMURspSpaceMsg lrsp = unpack(lrsp_bits);
            UInt#(8) max_d = fromInteger(valueOf(BFS_DEPTH));
            for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
                if (in_d == fromInteger(i)) begin
                    Bit#(NUM_DIRS) children = (tr_req[i].body.current_depth < max_d)
                        ? (xySpanningChildren(fromInteger(i)) & nbr)
                        : 4'b0000;
                    if (isValid(lrsp.body)) begin
                        if (!has_out_rsp[i] && fifo_out_rsp_space[i].notFull) begin
                            pop_dnr_srsp   = True;
                            has_out_rsp[i] = True;
                            out_rsp_val[i] = lrsp_bits;
                            nxt_state[i]   = TR_IDLE;
                        end
                    end else if (children == 0) begin
                        if (!has_out_rsp[i] && fifo_out_rsp_space[i].notFull) begin
                            pop_dnr_srsp   = True;
                            has_out_rsp[i] = True;
                            out_rsp_val[i] = pack(msgRspNo(px, py));
                            nxt_state[i]   = TR_IDLE;
                        end
                    end else begin
                        pop_dnr_srsp = True;
                        nxt_state[i] = TR_FANOUT;
                        nxt_send[i]  = children;
                        nxt_pend[i]  = children;
                        nxt_best[i]  = tagged Invalid;
                        nxt_dist[i]  = 255;
                    end
                end
            end
        end

        // Phase 5: Admit next incoming ReqSpace to local donor check first
        if (dnr_sreq_q.notFull) begin
            Bool found_req = False;
            Bit#(2) pick_d = 0;
            for (Integer k = 0; k < valueOf(NUM_DIRS); k = k + 1) begin
                Bit#(2) cand = rg_sreq_rr + fromInteger(k);
                if (!found_req && nxt_state[cand] == TR_IDLE && fifo_in_req_space[cand].notEmpty) begin
                    found_req = True;
                    pick_d    = cand;
                end
            end
            if (found_req) begin
                for (Integer i = 0; i < valueOf(NUM_DIRS); i = i + 1) begin
                    if (pick_d == fromInteger(i)) begin
                        pop_in_req[i] = True;
                        has_dnr_sreq  = True;
                        dnr_sreq_val  = tuple2(fromInteger(i), fifo_in_req_space[i].first);
                        nxt_state[i]  = TR_WAIT_LOCAL;
                    end
                end
            end
        end

        // Commit single-call actions
        if (clear_cli_sreq)
            rg_cli_sreq[0] <= tagged Invalid;
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
            if (has_out_req[d]) begin
                let {otag, obits} = out_req_val[d];
                fifo_out_req_space[d].enq(obits);
                rsp_owner_q[d].enq(otag);
            end
            if (pop_in_rsp[d]) begin
                fifo_in_rsp_space[d].deq;
                rsp_owner_q[d].deq;
            end
            if (has_out_rsp[d]) begin
                fifo_out_rsp_space[d].enq(out_rsp_val[d]);
            end
            if (pop_in_req[d]) begin
                fifo_in_req_space[d].deq;
                tr_req[d] <= unpack(fifo_in_req_space[d].first);
            end
        end
        if (has_cli_srsp) cli_srsp_q.enq(cli_srsp_val);
        if (has_surplus)  surplus_dealloc_q.enq(surplus_val);
        if (pop_dnr_srsp) dnr_srsp_q.deq;
        if (has_dnr_sreq) begin
            let {acand, abits} = dnr_sreq_val;
            dnr_sreq_q.enq(tuple2(acand, abits));
            rg_sreq_rr <= acand + 1;
        end

        writeVReg(tr_state, nxt_state);
        writeVReg(tr_to_send, nxt_send);
        writeVReg(tr_pend_rsp, nxt_pend);
        writeVReg(tr_best_yes, nxt_best);
        writeVReg(tr_best_dist, nxt_dist);
        rg_cli_synth_no <= nxt_synth;
    endrule

    // ========================================================================
    // Rule 2: Hole-Aware XY Dealloc Router (surplus leases + client + transit)
    // ========================================================================
    rule route_dealloc (surplus_dealloc_q.notEmpty || cli_dealloc_q.notEmpty
                        || fifo_in_dealloc[0].notEmpty || fifo_in_dealloc[1].notEmpty
                        || fifo_in_dealloc[2].notEmpty || fifo_in_dealloc[3].notEmpty);
        Bool have_pkt = False;
        Bit#(3) src_tag = 0; // 1 = surplus, 2 = client, 4+d = in_dealloc[d]
        PMUDeallocMsg dmsg = ?;

        function Bool canRouteDealloc(PMUCoord tx, PMUCoord ty);
            if (tx == px && ty == py)
                return dnr_dealloc_q.notFull;
            else if (routingDirection(px, py, tx, ty) matches tagged Valid .dd)
                return fifo_out_dealloc[pack(dd)].notFull;
            else
                return True;
        endfunction

        // Prefer ready transit/ejection over local injection to prevent 2-node HOL deadlocks
        for (Integer k = 0; k < valueOf(NUM_DIRS); k = k + 1) begin
            Bit#(2) d = rg_dealloc_rr + fromInteger(k);
            if (!have_pkt && fifo_in_dealloc[d].notEmpty) begin
                PMUDeallocMsg cand = unpack(fifo_in_dealloc[d].first);
                if (canRouteDealloc(cand.hdr.target_x, cand.hdr.target_y)) begin
                    dmsg     = cand;
                    have_pkt = True;
                    src_tag  = 3'd4 | zeroExtend(d);
                end
            end
        end
        if (!have_pkt && surplus_dealloc_q.notEmpty) begin
            VPReference vr = surplus_dealloc_q.first;
            if (canRouteDealloc(vr.x, vr.y)) begin
                dmsg     = msgDealloc(px, py, vr, vr.x, vr.y);
                have_pkt = True;
                src_tag  = 3'd1;
            end
        end
        if (!have_pkt && cli_dealloc_q.notEmpty) begin
            PMUDeallocMsg cand = unpack(cli_dealloc_q.first);
            if (canRouteDealloc(cand.hdr.target_x, cand.hdr.target_y)) begin
                dmsg     = cand;
                have_pkt = True;
                src_tag  = 3'd2;
            end
        end

        if (have_pkt) begin
            Bool can_pop = False;
            if (dmsg.hdr.target_x == px && dmsg.hdr.target_y == py) begin
                if (dnr_dealloc_q.notFull) begin
                    dnr_dealloc_q.enq(dmsg.body.loc.vp);
                    can_pop = True;
                end
            end else if (routingDirection(px, py, dmsg.hdr.target_x, dmsg.hdr.target_y) matches tagged Valid .dd) begin
                if (fifo_out_dealloc[pack(dd)].notFull) begin
                    fifo_out_dealloc[pack(dd)].enq(pack(dmsg));
                    can_pop = True;
                end
            end else begin
                can_pop = True;
            end

            if (can_pop) begin
                if (src_tag == 3'd1) begin
                    surplus_dealloc_q.deq;
                end else if (src_tag == 3'd2) begin
                    cli_dealloc_q.deq;
                end else begin
                    Bit#(2) d = truncate(src_tag);
                    fifo_in_dealloc[d].deq;
                    rg_dealloc_rr <= d + 1;
                end
            end
        end
    endrule

    // ========================================================================
    // Rule 3: Hole-Aware XY ReqData Router (client + transit + local donor)
    // ========================================================================
    rule route_req_data (cli_req_data_q.notEmpty
                         || fifo_in_req_data[0].notEmpty || fifo_in_req_data[1].notEmpty
                         || fifo_in_req_data[2].notEmpty || fifo_in_req_data[3].notEmpty);
        Bool have_pkt = False;
        Bool from_cli = False;
        Bit#(2) in_d  = 0;
        PMUReqDataMsg rmsg = ?;

        function Bool canRouteReqData(PMUCoord tx, PMUCoord ty);
            if (tx == px && ty == py)
                return dnr_req_data_q.notFull;
            else if (routingDirection(px, py, tx, ty) matches tagged Valid .dd)
                return fifo_out_req_data[pack(dd)].notFull;
            else
                return True;
        endfunction

        // Prefer ready transit/ejection over local injection to prevent 2-node HOL deadlocks
        for (Integer k = 0; k < valueOf(NUM_DIRS); k = k + 1) begin
            Bit#(2) d = rg_req_data_rr + fromInteger(k);
            if (!have_pkt && fifo_in_req_data[d].notEmpty) begin
                PMUReqDataMsg cand = unpack(fifo_in_req_data[d].first);
                if (canRouteReqData(cand.hdr.target_x, cand.hdr.target_y)) begin
                    rmsg     = cand;
                    have_pkt = True;
                    from_cli = False;
                    in_d     = d;
                end
            end
        end
        if (!have_pkt && cli_req_data_q.notEmpty) begin
            PMUReqDataMsg cand = unpack(cli_req_data_q.first);
            if (canRouteReqData(cand.hdr.target_x, cand.hdr.target_y)) begin
                rmsg     = cand;
                have_pkt = True;
                from_cli = True;
            end
        end

        if (have_pkt) begin
            Bool can_pop = False;
            if (rmsg.hdr.target_x == px && rmsg.hdr.target_y == py) begin
                if (dnr_req_data_q.notFull) begin
                    dnr_req_data_q.enq(pack(rmsg));
                    can_pop = True;
                end
            end else if (routingDirection(px, py, rmsg.hdr.target_x, rmsg.hdr.target_y) matches tagged Valid .dd) begin
                if (fifo_out_req_data[pack(dd)].notFull) begin
                    fifo_out_req_data[pack(dd)].enq(pack(rmsg));
                    can_pop = True;
                end
            end else begin
                can_pop = True;
            end

            if (can_pop) begin
                if (from_cli) begin
                    cli_req_data_q.deq;
                end else begin
                    fifo_in_req_data[in_d].deq;
                    rg_req_data_rr <= in_d + 1;
                end
            end
        end
    endrule

    // ========================================================================
    // Rule 4: Hole-Aware XY Upd Router (cross-page link updates)
    // ========================================================================
    rule route_upd (cli_upd_q.notEmpty
                    || fifo_in_upd[0].notEmpty || fifo_in_upd[1].notEmpty
                    || fifo_in_upd[2].notEmpty || fifo_in_upd[3].notEmpty);
        Bool have_pkt = False;
        Bool from_cli = False;
        Bit#(2) in_d  = 0;
        PMUUpdMsg umsg = ?;

        function Bool canRouteUpd(PMUCoord tx, PMUCoord ty);
            if (tx == px && ty == py)
                return local_upd_noc_q.notFull;
            else if (routingDirection(px, py, tx, ty) matches tagged Valid .dd)
                return fifo_out_upd[pack(dd)].notFull;
            else
                return True;
        endfunction

        // Prefer ready transit/ejection over local injection to prevent 2-node HOL deadlocks
        for (Integer k = 0; k < valueOf(NUM_DIRS); k = k + 1) begin
            Bit#(2) d = rg_upd_rr + fromInteger(k);
            if (!have_pkt && fifo_in_upd[d].notEmpty) begin
                PMUUpdMsg cand = unpack(fifo_in_upd[d].first);
                if (canRouteUpd(cand.hdr.target_x, cand.hdr.target_y)) begin
                    umsg     = cand;
                    have_pkt = True;
                    from_cli = False;
                    in_d     = d;
                end
            end
        end
        if (!have_pkt && cli_upd_q.notEmpty) begin
            PMUUpdMsg cand = unpack(cli_upd_q.first);
            if (canRouteUpd(cand.hdr.target_x, cand.hdr.target_y)) begin
                umsg     = cand;
                have_pkt = True;
                from_cli = True;
            end
        end

        if (have_pkt) begin
            Bool can_pop = False;
            if (umsg.hdr.target_x == px && umsg.hdr.target_y == py) begin
                if (local_upd_noc_q.notFull) begin
                    PageHandle ph = VPReference { x: px, y: py, vp: umsg.body.prev.vp };
                    FrameOffset fidx = truncate(pack(umsg.body.prev.idx));
                    PMUNocMsg link_nm = encodeRemoteLinkOrCloseMsg(
                        umsg.hdr.origin_x, umsg.hdr.origin_y,
                        ph, fidx, tagged Valid umsg.body.next_ref, False, 7
                    );
                    local_upd_noc_q.enq(pack(link_nm));
                    can_pop = True;
                end
            end else if (routingDirection(px, py, umsg.hdr.target_x, umsg.hdr.target_y) matches tagged Valid .dd) begin
                if (fifo_out_upd[pack(dd)].notFull) begin
                    fifo_out_upd[pack(dd)].enq(pack(umsg));
                    can_pop = True;
                end
            end else begin
                can_pop = True;
            end

            if (can_pop) begin
                if (from_cli) begin
                    cli_upd_q.deq;
                end else begin
                    fifo_in_upd[in_d].deq;
                    rg_upd_rr <= in_d + 1;
                end
            end
        end
    endrule

    // ========================================================================
    // Rule 5: Hole-Aware XY AccumAck Router (donor + NoC + directional mesh)
    // ========================================================================
    rule route_accum_ack (dnr_accum_ack_q.notEmpty || noc_accum_ack_q.notEmpty
                          || fifo_in_accum_ack[0].notEmpty || fifo_in_accum_ack[1].notEmpty
                          || fifo_in_accum_ack[2].notEmpty || fifo_in_accum_ack[3].notEmpty);
        Bool have_pkt = False;
        Bit#(3) src_tag = 0; // 1 = dnr_accum_ack_q, 2 = noc_accum_ack_q, 4+d = in_accum_ack[d]
        PMUAccumCompletion cmsg = ?;

        function Bool canRouteAccumAck(PMUCoord tx, PMUCoord ty);
            if (tx == px && ty == py)
                return cli_accum_ack_q.notFull;
            else if (routingDirection(px, py, tx, ty) matches tagged Valid .dd)
                return fifo_out_accum_ack[pack(dd)].notFull;
            else
                return True;
        endfunction

        // Prefer ready transit/ejection over local injection to prevent 2-node HOL deadlocks
        for (Integer k = 0; k < valueOf(NUM_DIRS); k = k + 1) begin
            Bit#(2) d = rg_accum_ack_rr + fromInteger(k);
            if (!have_pkt && fifo_in_accum_ack[d].notEmpty) begin
                PMUAccumCompletion cand = unpack(fifo_in_accum_ack[d].first);
                if (canRouteAccumAck(cand.target_x, cand.target_y)) begin
                    cmsg     = cand;
                    have_pkt = True;
                    src_tag  = 3'd4 | zeroExtend(d);
                end
            end
        end
        if (!have_pkt && dnr_accum_ack_q.notEmpty) begin
            PMUAccumCompletion cand = unpack(dnr_accum_ack_q.first);
            if (canRouteAccumAck(cand.target_x, cand.target_y)) begin
                cmsg     = cand;
                have_pkt = True;
                src_tag  = 3'd1;
            end
        end
        if (!have_pkt && noc_accum_ack_q.notEmpty) begin
            PMUAccumCompletion cand = unpack(noc_accum_ack_q.first);
            if (canRouteAccumAck(cand.target_x, cand.target_y)) begin
                cmsg     = cand;
                have_pkt = True;
                src_tag  = 3'd2;
            end
        end

        if (have_pkt) begin
            Bool can_pop = False;
            if (cmsg.target_x == px && cmsg.target_y == py) begin
                if (cli_accum_ack_q.notFull) begin
                    cli_accum_ack_q.enq(pack(cmsg));
                    can_pop = True;
                end
            end else if (routingDirection(px, py, cmsg.target_x, cmsg.target_y) matches tagged Valid .dd) begin
                if (fifo_out_accum_ack[pack(dd)].notFull) begin
                    fifo_out_accum_ack[pack(dd)].enq(pack(cmsg));
                    can_pop = True;
                end
            end else begin
                can_pop = True;
            end

            if (can_pop) begin
                if (src_tag == 3'd1) begin
                    dnr_accum_ack_q.deq;
                end else if (src_tag == 3'd2) begin
                    noc_accum_ack_q.deq;
                end else begin
                    Bit#(2) d = truncate(src_tag);
                    fifo_in_accum_ack[d].deq;
                    rg_accum_ack_rr <= d + 1;
                end
            end
        end
    endrule

    // ========================================================================
    // Rule 6: Fair Round-Robin Outbound Bulk NoC Mux (donor replies <-> client)
    // ========================================================================
    rule route_noc_out (noc_out_fifo.notFull && (dnr_noc_reply_q.notEmpty || cli_noc_raw_q.notEmpty));
        Bool pick_dnr = dnr_noc_reply_q.notEmpty && (!cli_noc_raw_q.notEmpty || !rg_noc_out_rr);
        if (pick_dnr) begin
            noc_out_fifo.enq(dnr_noc_reply_q.first);
            dnr_noc_reply_q.deq;
            rg_noc_out_rr <= True;
        end else begin
            noc_out_fifo.enq(cli_noc_raw_q.first);
            cli_noc_raw_q.deq;
            rg_noc_out_rr <= False;
        end
    endrule

    // ========================================================================
    // Rule 7: Inbound Bulk NoC & Translated Local Upd Demux
    // ========================================================================
    rule route_noc_in (local_upd_noc_q.notEmpty || noc_in_fifo.notEmpty);
        if (local_upd_noc_q.notEmpty && dnr_noc_in_q.notFull) begin
            dnr_noc_in_q.enq(local_upd_noc_q.first);
            local_upd_noc_q.deq;
        end else if (noc_in_fifo.notEmpty) begin
            PMUNocBits nbits = noc_in_fifo.first;
            PMUNocMsg nm = unpack(nbits);
            if (nm.is_load) begin
                if (cli_load_rsp_q.notFull) begin
                    cli_load_rsp_q.enq(nbits);
                    noc_in_fifo.deq;
                end
            end else if (nm.operation == NocAccumAck) begin
                if (noc_accum_ack_q.notFull) begin
                    PMUAccumCompletion ac = PMUAccumCompletion {
                        target_x: px,
                        target_y: py,
                        loc:      nm.body.loc,
                        next:     nm.body.next,
                        st:       nm.body.data.st,
                        t_st:     nm.body.data.t_st,
                        et:       nm.body.data.et
                    };
                    noc_accum_ack_q.enq(pack(ac));
                    noc_in_fifo.deq;
                end
            end else begin
                if (dnr_noc_in_q.notFull) begin
                    dnr_noc_in_q.enq(nbits);
                    noc_in_fifo.deq;
                end
            end
        end
    endrule

    function Bool calcHasRemoteOutput();
        Bool pend = noc_out_fifo.notEmpty || cli_noc_raw_q.notEmpty || dnr_noc_reply_q.notEmpty
                 || cli_upd_q.notEmpty || cli_dealloc_q.notEmpty || cli_req_data_q.notEmpty
                 || dnr_accum_ack_q.notEmpty || surplus_dealloc_q.notEmpty || isValid(rg_cli_sreq[0]);
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
            pend = pend || fifo_out_req_space[d].notEmpty || fifo_out_rsp_space[d].notEmpty
                        || fifo_out_dealloc[d].notEmpty   || fifo_out_upd[d].notEmpty
                        || fifo_out_accum_ack[d].notEmpty || fifo_out_req_data[d].notEmpty;
        end
        return pend;
    endfunction

    // ========================================================================
    // Interface Definitions
    // ========================================================================
    method Action set_spill_origin(PMUCoord ox, PMUCoord oy, Bit#(NUM_DIRS) cross_dirs);
        rg_ox         <= ox;
        rg_oy         <= oy;
        rg_cross_dirs <= cross_dirs;
    endmethod

    interface SpillMeshClientSideIfc clientPort;
        method Bool can_send_space_req(Bit#(NUM_DIRS) dir_mask);
            return !isValid(rg_cli_sreq[1]);
        endmethod
        method Action send_space_req(Bit#(NUM_DIRS) dir_mask, PMUReqSpaceBits req_bits) if (!isValid(rg_cli_sreq[1]));
            rg_cli_sreq[1] <= tagged Valid tuple2(dir_mask, req_bits);
        endmethod
        method Bool has_space_rsp() = cli_srsp_q.notEmpty;
        method Tuple2#(Bit#(2), PMURspSpaceBits) peek_space_rsp() = cli_srsp_q.first;
        method Action ack_space_rsp() if (cli_srsp_q.notEmpty);
            cli_srsp_q.deq;
        endmethod
        interface send_dealloc   = fifofToPut(cli_dealloc_q);
        interface send_req_data  = fifofToPut(cli_req_data_q);
        interface Put send_noc;
            method Action put(PMUNocBits bits) if (cli_noc_raw_q.notFull && cli_upd_q.notFull);
                PMUNocMsg nm = unpack(bits);
                if (nm.operation == NocClose && !nm.is_load && !nm.body.eos && isValid(nm.body.next)) begin
                    VPStorageLoc nl = fromMaybe(?, nm.body.next);
                    VPReference nref = VPReference { x: nl.x, y: nl.y, vp: nl.vp };
                    PMUUpdMsg umsg = msgUpdNext(
                        nm.hdr.origin_x, nm.hdr.origin_y,
                        nm.body.loc, nref,
                        nm.hdr.target_x, nm.hdr.target_y
                    );
                    cli_upd_q.enq(pack(umsg));
                end else begin
                    cli_noc_raw_q.enq(bits);
                end
            endmethod
        endinterface
        interface recv_load_rsp  = fifofToGet(cli_load_rsp_q);
        interface recv_accum_ack = fifofToGet(cli_accum_ack_q);
    endinterface

    interface SpillMeshDonorSideIfc donorPort;
        interface donor_space_req = fifofToGet(dnr_sreq_q);
        interface donor_space_rsp = fifofToPut(dnr_srsp_q);
        interface donor_dealloc   = fifofToGet(dnr_dealloc_q);
        interface donor_req_data  = fifofToGet(dnr_req_data_q);
        interface donor_noc_in    = fifofToGet(dnr_noc_in_q);
        interface donor_noc_reply = fifofToPut(dnr_noc_reply_q);
        interface donor_accum_ack = fifofToPut(dnr_accum_ack_q);
    endinterface

    interface out_req_space = map(fifofToGet, fifo_out_req_space);
    interface out_rsp_space = map(fifofToGet, fifo_out_rsp_space);
    interface out_dealloc   = map(fifofToGet, fifo_out_dealloc);
    interface out_upd       = map(fifofToGet, fifo_out_upd);
    interface out_accum_ack = map(fifofToGet, fifo_out_accum_ack);
    interface out_req_data  = map(fifofToGet, fifo_out_req_data);

    interface in_req_space  = map(fifofToPut, fifo_in_req_space);
    interface in_rsp_space  = map(fifofToPut, fifo_in_rsp_space);
    interface in_dealloc    = map(fifofToPut, fifo_in_dealloc);
    interface in_upd        = map(fifofToPut, fifo_in_upd);
    interface in_accum_ack  = map(fifofToPut, fifo_in_accum_ack);
    interface in_req_data   = map(fifofToPut, fifo_in_req_data);

    interface noc_out       = fifofToGet(noc_out_fifo);
    interface noc_in        = fifofToPut(noc_in_fifo);

    method Bool has_remote_output() = calcHasRemoteOutput();

    method Bool mesh_queues_empty();
        Bool emp = !calcHasRemoteOutput()
                && !noc_in_fifo.notEmpty && !cli_load_rsp_q.notEmpty && !cli_accum_ack_q.notEmpty
                && !cli_srsp_q.notEmpty && !dnr_sreq_q.notEmpty && !dnr_srsp_q.notEmpty
                && !dnr_dealloc_q.notEmpty && !dnr_req_data_q.notEmpty && !dnr_noc_in_q.notEmpty
                && !local_upd_noc_q.notEmpty && !noc_accum_ack_q.notEmpty && (rg_cli_synth_no == 0);
        for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
            emp = emp && (tr_state[d] == TR_IDLE) && !rsp_owner_q[d].notEmpty
                      && !fifo_in_req_space[d].notEmpty && !fifo_in_rsp_space[d].notEmpty
                      && !fifo_in_dealloc[d].notEmpty   && !fifo_in_upd[d].notEmpty
                      && !fifo_in_accum_ack[d].notEmpty && !fifo_in_req_data[d].notEmpty;
        end
        return emp;
    endmethod

endmodule

endpackage
