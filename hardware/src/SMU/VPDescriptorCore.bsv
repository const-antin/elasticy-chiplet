package VPDescriptorCore;

// ============================================================================
// mkVPDescriptorCore -- Tagless 2,048-Slot Multi-Queue Descriptor Pool
//                       + 32-Slot Circular FIFO Refill Ring (> 2,048 Pages)
//
// Secret hidden by this module: how frame-level chain topology
// (NEXT_FRAME / NEXT_SET / NEXT_NONE / NEXT_PENDING) is tracked in O(1)
// client-local memory across unbounded self-describing PageHandles
// (VPReference { x, y, vp }) at arbitrary BFS_DEPTH = 1..64 WITHOUT any
// cache characteristics:
//   - 0 hash functions, 0 set-associative cache ways, 0 conflict misses,
//     0 tag comparators on the 2,048-slot pool, 0 ABA birth_seq counters,
//     and 0 deferred-link write-port stalls!
//   - Direct QSlotIdx (0..2047) ticket allocated from a tagless FIFO freelist
//     (rg_bump_idx for 1-cycle reset + free_q_rf recycled on retirement).
//   - Split descriptor tables q_term_rf (written only on store/close) and
//     q_link_rf (written only on predecessor link) eliminate write-port
//     contention completely.
//   - When > 2,048 pages (> 16,384 tiles) are simultaneously active, excess
//     pages get QSlotTicket = 12'd0 (Head-Keep: pages 0..2047 remain queued)
//     and stream seamlessly through a 32-slot circular FIFO refill ring fed
//     by chained BankPageFooter prefetch walkers.
//
// Pure ASCII comments (macOS bsc -cpp cleanliness).
// ============================================================================

import Vector::*;
import RegFile::*;
import FIFOF::*;
import ConfigReg::*;
import PMUTypes::*;
import PMUModularIfcs::*;
import PMUPatternCore::*;

typedef struct {
    PageHandle  page;
    QSlotTicket qslot;
    FrameOffset idx;
    Bool        is_chunk_term;
} VpdStoreReq deriving (Bits, Eq, FShow);

typedef struct {
    PageHandle  prev_page;
    QSlotTicket prev_qslot;
    FrameOffset prev_idx;
    PageHandle  next_page;
    QSlotTicket next_qslot;
} VpdLinkReq deriving (Bits, Eq, FShow);

function Bool testQBit(Vector#(32, Bit#(64)) bm, QSlotIdx idx);
    Bit#(5) bank = idx[10:6];
    Bit#(6) off  = idx[5:0];
    return (bm[bank][off] == 1'b1);
endfunction

function Vector#(32, Bit#(64)) setQBit(Vector#(32, Bit#(64)) bm, QSlotIdx idx, Bool val);
    Vector#(32, Bit#(64)) res = bm;
    Bit#(5)  bank = idx[10:6];
    Bit#(6)  off  = idx[5:0];
    Bit#(64) mask = (64'd1 << off);
    res[bank]     = val ? (bm[bank] | mask) : (bm[bank] & ~mask);
    return res;
endfunction

(* noinline *)
function Maybe#(BankPageFooter) lookupRefillRing(Vector#(64, PageFooterRsp) ring,
                                                 Bit#(64) vbm,
                                                 PageHandle pg);
    Maybe#(BankPageFooter) hit = tagged Invalid;
    for (Integer i = 0; i < 64; i = i + 1) begin
        if (vbm[i] == 1'b1 && ring[i].page == pg)
            hit = tagged Valid ring[i].footer;
    end
    return hit;
endfunction

(* noinline *)
function Tuple3#(Vector#(64, PageFooterRsp), Bit#(64), Bit#(6)) insertRefillRing(
        Vector#(64, PageFooterRsp) ring_in,
        Bit#(64) vbm_in,
        Bit#(6)  wptr_in,
        PageFooterRsp rsp);
    Vector#(64, PageFooterRsp) ring = ring_in;
    Bit#(64) vbm  = vbm_in;
    Bit#(6)  wptr = wptr_in;

    Maybe#(Bit#(6)) existing_idx = tagged Invalid;
    Maybe#(Bit#(6)) free_idx     = tagged Invalid;
    for (Integer i = 0; i < 64; i = i + 1) begin
        if (vbm[i] == 1'b1 && ring[i].page == rsp.page)
            existing_idx = tagged Valid fromInteger(i);
        Bit#(6) cand = wptr + fromInteger(i);
        if (!isValid(free_idx) && vbm[cand] == 1'b0)
            free_idx = tagged Valid cand;
    end

    if (existing_idx matches tagged Valid .ei) begin
        BankPageFooter old_f = ring[ei].footer;
        BankPageFooter new_f = rsp.footer;
        BankPageFooter m_f   = new_f;
        m_f.commit_idx    = (old_f.commit_idx > new_f.commit_idx) ? old_f.commit_idx : new_f.commit_idx;
        m_f.terminal_none = old_f.terminal_none || new_f.terminal_none;
        if (old_f.has_link) begin
            m_f.has_link = True;
            m_f.link_idx = old_f.link_idx;
            m_f.next_ref = old_f.next_ref;
        end
        ring[ei] = PageFooterRsp { page: rsp.page, footer: m_f };
    end else if (free_idx matches tagged Valid .fi) begin
        ring[fi] = rsp;
        vbm      = vbm | (64'd1 << fi);
        wptr     = fi + 1;
    end else begin
        ring[wptr] = rsp;
        vbm        = vbm | (64'd1 << wptr);
        wptr       = wptr + 1;
    end
    return tuple3(ring, vbm, wptr);
endfunction

(* synthesize *)
module mkVPDescriptorCore(VPDescriptorCoreIfc);

    // ------------------------------------------------------------------------
    // 1. Tagless 2,048-Slot Direct Queue Pool + Split Writer RegFiles
    // ------------------------------------------------------------------------
    RegFile#(QSlotIdx, Tuple2#(FrameOffset, Bool))                       q_term_rf <- mkRegFileFull;
    RegFile#(QSlotIdx, Tuple3#(FrameOffset, PageHandle, QSlotTicket))    q_link_rf <- mkRegFileFull;

    Vector#(32, Reg#(Bit#(64))) rg_qslot_valid    <- replicateM(mkConfigReg(0));
    Vector#(32, Reg#(Bit#(64))) rg_qslot_has_term <- replicateM(mkConfigReg(0));
    Vector#(32, Reg#(Bit#(64))) rg_qslot_has_link <- replicateM(mkConfigReg(0));

    // Tagless FIFO Freelist (1-cycle reset via rg_bump_idx)
    RegFile#(QSlotIdx, QSlotIdx) free_q_rf   <- mkRegFileFull;
    Reg#(UInt#(12))              rg_bump_idx <- mkConfigReg(0);
    Reg#(QSlotIdx)               rg_fq_head  <- mkConfigReg(0);
    Reg#(QSlotIdx)               rg_fq_tail  <- mkConfigReg(0);
    Reg#(UInt#(12))              rg_fq_cnt   <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // 2. Spilled Overflow (> 2,048 Active Pages) 64-Slot Circular FIFO Ring
    // ------------------------------------------------------------------------
    Vector#(64, Reg#(PageFooterRsp)) refill_ring       <- replicateM(mkConfigReg(unpack(0)));
    Reg#(Bit#(64))                   rg_rf_valid       <- mkConfigReg(0);
    Reg#(Bit#(6))                    rg_rf_wptr        <- mkConfigReg(0);
    Reg#(Bool)                       rg_spill_cur_val  <- mkConfigReg(False);
    Reg#(PageHandle)                 rg_spill_cur_pg   <- mkConfigReg(unpack(0));
    Reg#(FrameOffset)                rg_spill_cur_cidx <- mkConfigReg(0);
    Reg#(Bool)                       rg_spill_cur_term <- mkConfigReg(False);

    // ------------------------------------------------------------------------
    // 3. Canonical Action Wires & Staging Queues (100% CF Method Matrix)
    // ------------------------------------------------------------------------
    RWire#(Tuple2#(QSlotIdx, Bool)) w_alloc <- mkRWire;
    RWire#(VpdStoreReq)             w_store <- mkRWire;
    RWire#(VpdStoreReq)             w_close <- mkRWire;
    RWire#(VpdLinkReq)              w_link  <- mkRWire;
    PulseWire                       pw_reset_epoch <- mkPulseWire;

    FIFOF#(PageFooterRsp)                  refill_q <- mkUGSizedFIFOF(16);
    FIFOF#(Tuple2#(PageHandle, QSlotTicket)) retire_q <- mkUGSizedFIFOF(32);

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_apply (pw_reset_epoch || isValid(w_alloc.wget)
                      || isValid(w_store.wget) || isValid(w_close.wget) || isValid(w_link.wget)
                      || refill_q.notEmpty || retire_q.notEmpty);
        if (pw_reset_epoch) begin
            for (Integer b = 0; b < 32; b = b + 1) begin
                rg_qslot_valid[b]    <= 0;
                rg_qslot_has_term[b] <= 0;
                rg_qslot_has_link[b] <= 0;
            end
            rg_bump_idx       <= 0;
            rg_fq_head        <= 0;
            rg_fq_tail        <= 0;
            rg_fq_cnt         <= 0;
            rg_rf_valid       <= 0;
            rg_rf_wptr        <= 0;
            rg_spill_cur_val  <= False;
            rg_spill_cur_term <= False;
            refill_q.clear;
            retire_q.clear;
        end else begin
            Vector#(32, Bit#(64)) next_valid    = readVReg(rg_qslot_valid);
            Vector#(32, Bit#(64)) next_has_term = readVReg(rg_qslot_has_term);
            Vector#(32, Bit#(64)) next_has_link = readVReg(rg_qslot_has_link);

            UInt#(12) next_bump = rg_bump_idx;
            Bool      fq_deq    = False;
            Bool      fq_enq    = False;

            Vector#(64, PageFooterRsp) next_ring = readVReg(refill_ring);
            Bit#(64)  next_rf_valid  = rg_rf_valid;
            Bit#(6)   next_rf_wptr   = rg_rf_wptr;
            Bool      ring_busy      = False;

            Bool        next_sc_val  = rg_spill_cur_val;
            PageHandle  next_sc_pg   = rg_spill_cur_pg;
            FrameOffset next_sc_cidx = rg_spill_cur_cidx;
            Bool        next_sc_term = rg_spill_cur_term;

            // Step 1: Fresh QSlotIdx allocation (runs BEFORE eff_store so same-cycle
            //         init_page_gen + write_slot starts with clean has_term/has_link = 0!)
            if (w_alloc.wget matches tagged Valid {.aidx, .from_fq}) begin
                next_valid    = setQBit(next_valid,    aidx, True);
                next_has_term = setQBit(next_has_term, aidx, False);
                next_has_link = setQBit(next_has_link, aidx, False);
                if (from_fq)
                    fq_deq = True;
                else
                    next_bump = rg_bump_idx + 1;
            end

            // Merge w_store and w_close if both fire in the same cycle
            Maybe#(VpdStoreReq) eff_store = tagged Invalid;
            case (tuple2(w_store.wget, w_close.wget)) matches
                {tagged Valid .s, tagged Valid .c}: begin
                    VpdStoreReq m = s;
                    if (s.page == c.page)
                        m.is_chunk_term = True;
                    eff_store = tagged Valid m;
                end
                {tagged Valid .s, .*}: eff_store = tagged Valid s;
                {.*, tagged Valid .c}: eff_store = tagged Valid c;
            endcase

            // Step 2: Predecessor page link update (dedicated q_link_rf write port!)
            if (w_link.wget matches tagged Valid .lr) begin
                if (isQueuedTicket(lr.prev_qslot)) begin
                    QSlotIdx pidx = ticketToQSlot(lr.prev_qslot);
                    q_link_rf.upd(pidx, tuple3(lr.prev_idx, lr.next_page, lr.next_qslot));
                    next_has_link = setQBit(next_has_link, pidx, True);
                    next_valid    = setQBit(next_valid,    pidx, True);
                end else begin
                    PageFooterRsp lr_rsp = PageFooterRsp {
                        page: lr.prev_page,
                        footer: BankPageFooter {
                            has_link: True,
                            next_ref: lr.next_page,
                            link_idx: lr.prev_idx,
                            commit_idx: lr.prev_idx,
                            terminal_none: False
                        }
                    };
                    match {.r1, .v1, .w1} = insertRefillRing(next_ring, next_rf_valid, next_rf_wptr, lr_rsp);
                    next_ring     = r1;
                    next_rf_valid = v1;
                    next_rf_wptr  = w1;
                    ring_busy     = True;
                    if (next_sc_val && next_sc_pg == lr.prev_page)
                        next_sc_val = False;
                end
            end

            // Step 3: Active datapath store / tail close (dedicated q_term_rf write port!)
            if (eff_store matches tagged Valid .sr) begin
                if (isQueuedTicket(sr.qslot)) begin
                    QSlotIdx sidx = ticketToQSlot(sr.qslot);
                    Bool had_term = testQBit(next_has_term, sidx);
                    let {old_cidx, old_term} = q_term_rf.sub(sidx);
                    FrameOffset new_cidx = (had_term && old_cidx > sr.idx) ? old_cidx : sr.idx;
                    Bool        new_term = (had_term ? old_term : False) || sr.is_chunk_term;
                    q_term_rf.upd(sidx, tuple2(new_cidx, new_term));
                    next_has_term = setQBit(next_has_term, sidx, True);
                    next_valid    = setQBit(next_valid,    sidx, True);
                end else begin
                    Bool same_sc = next_sc_val && (next_sc_pg == sr.page);
                    FrameOffset sc_cidx = (same_sc && next_sc_cidx > sr.idx) ? next_sc_cidx : sr.idx;
                    Bool        sc_term = (same_sc ? next_sc_term : False) || sr.is_chunk_term;
                    next_sc_val  = !sc_term;
                    next_sc_pg   = sr.page;
                    next_sc_cidx = sc_cidx;
                    next_sc_term = sc_term;
                    if (sc_term) begin
                        PageFooterRsp sr_rsp = PageFooterRsp {
                            page: sr.page,
                            footer: BankPageFooter {
                                has_link: False,
                                next_ref: unpack(0),
                                link_idx: 0,
                                commit_idx: sc_cidx,
                                terminal_none: True
                            }
                        };
                        match {.r2, .v2, .w2} = insertRefillRing(next_ring, next_rf_valid, next_rf_wptr, sr_rsp);
                        next_ring     = r2;
                        next_rf_valid = v2;
                        next_rf_wptr  = w2;
                        ring_busy     = True;
                    end
                end
            end

            // Step 4: Retire queue slot back to free_q_rf (or clear spilled refill_ring slot)
            if (retire_q.notEmpty) begin
                let {rpg, rqs} = retire_q.first;
                retire_q.deq;
                if (isQueuedTicket(rqs)) begin
                    QSlotIdx ridx = ticketToQSlot(rqs);
                    if (testQBit(next_valid, ridx)) begin
                        next_valid    = setQBit(next_valid,    ridx, False);
                        next_has_term = setQBit(next_has_term, ridx, False);
                        next_has_link = setQBit(next_has_link, ridx, False);
                        free_q_rf.upd(rg_fq_tail, ridx);
                        fq_enq = True;
                    end
                end else begin
                    for (Integer i = 0; i < 64; i = i + 1) begin
                        if (next_rf_valid[i] == 1'b1 && next_ring[i].page == rpg)
                            next_rf_valid[i] = 1'b0;
                    end
                    if (next_sc_val && next_sc_pg == rpg)
                        next_sc_val = False;
                end
            end

            // Step 5: Spilled BankPageFooter refill insertion into 32-slot FIFO ring
            if (!ring_busy && refill_q.notEmpty) begin
                PageFooterRsp rsp = refill_q.first;
                refill_q.deq;
                match {.r3, .v3, .w3} = insertRefillRing(next_ring, next_rf_valid, next_rf_wptr, rsp);
                next_ring     = r3;
                next_rf_valid = v3;
                next_rf_wptr  = w3;
            end

            writeVReg(rg_qslot_valid,    next_valid);
            writeVReg(rg_qslot_has_term, next_has_term);
            writeVReg(rg_qslot_has_link, next_has_link);

            rg_bump_idx <= next_bump;
            if (fq_deq) rg_fq_head <= rg_fq_head + 1;
            if (fq_enq) rg_fq_tail <= rg_fq_tail + 1;
            rg_fq_cnt   <= rg_fq_cnt + (fq_enq ? 1 : 0) - (fq_deq ? 1 : 0);

            writeVReg(refill_ring, next_ring);
            rg_rf_valid       <= next_rf_valid;
            rg_rf_wptr        <= next_rf_wptr;
            rg_spill_cur_val  <= next_sc_val;
            rg_spill_cur_pg   <= next_sc_pg;
            rg_spill_cur_cidx <= next_sc_cidx;
            rg_spill_cur_term <= next_sc_term;
        end
    endrule

    method ActionValue#(QSlotTicket) init_page_gen(PageHandle freshly_leased_page);
        let _unused = freshly_leased_page;
        if (rg_bump_idx < fromInteger(valueOf(VPD_QUEUE_SLOTS))) begin
            QSlotIdx bidx = truncate(pack(rg_bump_idx));
            w_alloc.wset(tuple2(bidx, False));
            return makeQSlotTicket(bidx);
        end else if (rg_fq_cnt != 0) begin
            QSlotIdx fidx = free_q_rf.sub(rg_fq_head);
            w_alloc.wset(tuple2(fidx, True));
            return makeQSlotTicket(fidx);
        end else begin
            // > 2,048 simultaneously live pages: Head-Keep (pages 0..2047 stay queued!)
            return 12'd0;
        end
    endmethod

    method Action write_slot(TaggedPage cur, FrameOffset idx, Bool is_chunk_term,
                             Maybe#(Tuple2#(TaggedPage, FrameOffset)) prev_to_link);
        w_store.wset(VpdStoreReq {
            page: cur.page, qslot: cur.qslot, idx: idx, is_chunk_term: is_chunk_term
        });
        if (prev_to_link matches tagged Valid {.pv, .pidx}) begin
            w_link.wset(VpdLinkReq {
                prev_page: pv.page,
                prev_qslot: pv.qslot,
                prev_idx: pidx,
                next_page: cur.page,
                next_qslot: cur.qslot
            });
        end
    endmethod

    method Action close_open_tail(TaggedPage tail_page, FrameOffset tail_idx);
        w_close.wset(VpdStoreReq {
            page: tail_page.page, qslot: tail_page.qslot, idx: tail_idx, is_chunk_term: True
        });
    endmethod

    method Action install_refilled_footer(PageFooterRspBits rsp_bits) if (refill_q.notFull);
        refill_q.enq(unpack(rsp_bits));
    endmethod

    method Action notify_page_retired(PageHandle retired_page, QSlotTicket retired_qslot) if (retire_q.notFull);
        retire_q.enq(tuple2(retired_page, retired_qslot));
    endmethod

    method Tuple4#(Bool, Bool, PageHandle, QSlotTicket) lookup_cached_link(PageHandle page, QSlotTicket qslot);
        Bool hit         = False;
        Bool hlink       = False;
        PageHandle npg   = unpack(0);
        QSlotTicket nqs  = 0;

        if (isQueuedTicket(qslot)) begin
            QSlotIdx qidx = ticketToQSlot(qslot);
            Bool v  = testQBit(readVReg(rg_qslot_valid),    qidx);
            Bool hl = testQBit(readVReg(rg_qslot_has_link), qidx);
            let {.*, l_npg, l_nqs} = q_link_rf.sub(qidx);
            if (v) begin
                hit = True;
                if (hl) begin
                    hlink = True;
                    npg   = l_npg;
                    nqs   = l_nqs;
                end
            end
        end

        if (!hit) begin
            Maybe#(BankPageFooter) m_ftr = lookupRefillRing(readVReg(refill_ring), rg_rf_valid, page);
            if (!isValid(m_ftr) && refill_q.notEmpty && refill_q.first.page == page)
                m_ftr = tagged Valid refill_q.first.footer;

            if (m_ftr matches tagged Valid .ftr) begin
                hit   = True;
                hlink = ftr.has_link;
                npg   = ftr.next_ref;
                nqs   = 0;
            end else if (rg_spill_cur_val && rg_spill_cur_pg == page && rg_spill_cur_term) begin
                hit   = True;
                hlink = False;
            end
        end
        return tuple4(hit, hlink, npg, nqs);
    endmethod

    method VPTraverseResBits traverse_next(PageSlotId slot, QSlotTicket qslot);
        VPTraverseRes res = VPTraverseRes {
            tlb_hit: False,
            payload_ready: False,
            nk: NEXT_PENDING,
            next_page: tagged Invalid,
            next_qslot: 0
        };

        Bool resolved = False;
        if (isQueuedTicket(qslot)) begin
            QSlotIdx qidx = ticketToQSlot(qslot);
            Bool v  = testQBit(readVReg(rg_qslot_valid),    qidx);
            Bool ht = testQBit(readVReg(rg_qslot_has_term), qidx);
            Bool hl = testQBit(readVReg(rg_qslot_has_link), qidx);
            let {cidx, tnone}     = q_term_rf.sub(qidx);
            let {lidx, npg, nqs}  = q_link_rf.sub(qidx);
            if (v) begin
                resolved = True;
                FrameOffset eff_cidx = (ht && (!hl || cidx >= lidx)) ? cidx : (hl ? lidx : 0);
                PageTermEntry t = PageTermEntry {
                    gen: 1, commit_idx: eff_cidx, terminal_none: ht ? tnone : False
                };
                PageLinkEntry l = PageLinkEntry {
                    gen: 1, link_idx: lidx, next_vpage: npg
                };
                match {.rdy, .nk, .nxt} = pcResolveFrameLink(ht || hl, t, hl, l, slot.offset);
                res = VPTraverseRes {
                    tlb_hit: True,
                    payload_ready: rdy,
                    nk: nk,
                    next_page: hl ? tagged Valid npg : nxt,
                    next_qslot: hl ? nqs : 0
                };
            end
        end

        if (!resolved) begin
            Maybe#(BankPageFooter) m_ftr = lookupRefillRing(readVReg(refill_ring), rg_rf_valid, slot.page);
            if (!isValid(m_ftr) && refill_q.notEmpty && refill_q.first.page == slot.page)
                m_ftr = tagged Valid refill_q.first.footer;

            if (m_ftr matches tagged Valid .ftr) begin
                FrameOffset eff_cidx = (ftr.has_link && ftr.link_idx > ftr.commit_idx)
                                         ? ftr.link_idx : ftr.commit_idx;
                PageTermEntry t = PageTermEntry {
                    gen: 1, commit_idx: eff_cidx, terminal_none: ftr.terminal_none
                };
                PageLinkEntry l = PageLinkEntry {
                    gen: 1, link_idx: ftr.link_idx, next_vpage: ftr.next_ref
                };
                match {.rdy, .nk, .nxt} = pcResolveFrameLink(True, t, ftr.has_link, l, slot.offset);
                res = VPTraverseRes {
                    tlb_hit: True,
                    payload_ready: rdy,
                    nk: nk,
                    next_page: ftr.has_link ? tagged Valid ftr.next_ref : nxt,
                    next_qslot: 0
                };
            end else if (rg_spill_cur_val && rg_spill_cur_pg == slot.page) begin
                PageTermEntry t = PageTermEntry {
                    gen: 1, commit_idx: rg_spill_cur_cidx, terminal_none: rg_spill_cur_term
                };
                PageLinkEntry l = PageLinkEntry {
                    gen: 1, link_idx: 0, next_vpage: unpack(0)
                };
                match {.rdy, .nk, .nxt} = pcResolveFrameLink(True, t, False, l, slot.offset);
                res = VPTraverseRes {
                    tlb_hit: True,
                    payload_ready: rdy,
                    nk: nk,
                    next_page: nxt,
                    next_qslot: 0
                };
            end
        end

        return pack(res);
    endmethod

    method Action reset_descriptors();
        pw_reset_epoch.send();
    endmethod

endmodule

endpackage
