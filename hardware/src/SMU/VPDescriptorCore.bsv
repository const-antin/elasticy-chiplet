package VPDescriptorCore;

// ============================================================================
// mkVPDescriptorCore -- Radius-Independent O(1) 2,048-Entry Active Link-TLB
//
// Secret hidden by this module: how frame-level chain topology
// (NEXT_FRAME / NEXT_SET / NEXT_NONE / NEXT_PENDING) is cached in O(1)
// client-local memory across unbounded self-describing PageHandles
// (VPReference { x, y, vp }) at arbitrary BFS_DEPTH = 1..64, how retired
// pages are recycled in O(1) without RegFile write-port contention or
// stale-retirement hazards, and how chains > 2,048 active pages seamlessly
// refill from BankPageFooter responses.
//
// Geometry: 4-way set-associative (4 x 512 = 2,048 entries = 16,384 tiles):
//   - Set index (9b): vp[8:0] ^ hash9(x, y). All 128 on-chip SRAM sets of any
//     single PMU map 1-to-1 with 0 intra-PMU conflict misses, and up to 16
//     concurrent PMUs (2,048 pages = 16,384 tiles) reside simultaneously.
//   - Separate register validity bitmaps rg_way_valid[4] allow 1-cycle O(1)
//     reset_descriptors() AND 0-write-port same-cycle retire_inval_q clearing
//     even while continuous 1.0 tile/cc stores write way_rf every cycle.
//   - Monotonic birth_seq per idx==0 page allocation protects immediate SRAM
//     page reuse against queued notify_page_retired invalidations.
//   - Pure ASCII comments (macOS bsc -cpp cleanliness).
// ============================================================================

import Vector::*;
import RegFile::*;
import FIFOF::*;
import ConfigReg::*;
import Types::*;
import PMUTypes::*;
import PMUModularIfcs::*;
import PMUPatternCore::*;

typedef 4   TLB_WAYS;
typedef 512 TLB_SETS;
typedef Bit#(9) TlbSetIdx;
typedef Bit#(2) TlbWayIdx;

typedef struct {
    UInt#(16)   birth_seq;
    PageHandle  page;
    Bit#(1)     has_term;
    FrameOffset commit_idx;
    Bool        terminal_none;
    Bit#(1)     has_link;
    FrameOffset link_idx;
    PageHandle  next_page;
} LinkTlbEntry deriving (Bits, Eq, FShow);

typedef struct {
    PageHandle  page;
    FrameOffset idx;
    Bool        is_chunk_term;
} TlbStoreReq deriving (Bits, Eq, FShow);

typedef struct {
    PageHandle  prev_page;
    FrameOffset prev_idx;
    PageHandle  next_page;
} TlbLinkReq deriving (Bits, Eq, FShow);

function TlbSetIdx tlbSetHash(PageHandle p);
    Bit#(9) vp9 = resize(pack(p.vp));
    Bit#(9) x9  = resize(pack(p.x));
    Bit#(9) y9  = resize(pack(p.y));
    Bit#(9) xy_mix = ((x9 ^ (y9 << 1)) << 7) ^ (x9 << 3) ^ (y9 << 5) ^ (x9 << 1) ^ y9;
    return vp9 ^ xy_mix;
endfunction

function Bool testTlbBit(Bit#(TLB_SETS) bm, TlbSetIdx idx);
    return (bm[idx] == 1'b1);
endfunction

function Bit#(TLB_SETS) setTlbBit(Bit#(TLB_SETS) bm, TlbSetIdx idx, Bool val);
    Bit#(TLB_SETS) m = (fromInteger(1) << idx);
    return val ? (bm | m) : (bm & ~m);
endfunction

(* synthesize *)
module mkVPDescriptorCore(VPDescriptorCoreIfc);

    Vector#(TLB_WAYS, RegFile#(TlbSetIdx, LinkTlbEntry)) way_rf <- replicateM(mkRegFileFull);
    Vector#(TLB_WAYS, Reg#(Bit#(TLB_SETS))) rg_way_valid <- replicateM(mkConfigReg(0));
    RegFile#(TlbSetIdx, TlbWayIdx) rr_way_rf <- mkRegFileFull;

    Reg#(UInt#(16)) rg_write_seq <- mkConfigReg(1);
    Reg#(Bit#(2))   rg_gen_ctr   <- mkConfigReg(0);
    Reg#(Maybe#(TlbLinkReq)) rg_deferred_link <- mkConfigReg(tagged Invalid);

    RWire#(TlbStoreReq) w_store <- mkRWire;
    RWire#(TlbStoreReq) w_close <- mkRWire;
    RWire#(TlbLinkReq)  w_link  <- mkRWire;
    PulseWire           pw_reset_epoch <- mkPulseWire;

    // Unguarded O(1) queues so canon_apply has zero implicit conditions while
    // enqueue methods keep explicit notFull ready signals.
    FIFOF#(PageFooterRsp)                  refill_q       <- mkUGSizedFIFOF(16);
    FIFOF#(Tuple2#(PageHandle, UInt#(16))) retire_inval_q <- mkUGSizedFIFOF(32);

    function Vector#(TLB_WAYS, LinkTlbEntry) readSet(TlbSetIdx s);
        Vector#(TLB_WAYS, LinkTlbEntry) v = newVector;
        for (Integer w = 0; w < valueOf(TLB_WAYS); w = w + 1)
            v[w] = way_rf[w].sub(s);
        return v;
    endfunction

    function Bit#(TLB_WAYS) readSetValid(Vector#(TLB_WAYS, Bit#(TLB_SETS)) vbm, TlbSetIdx s);
        Bit#(TLB_WAYS) v = 0;
        for (Integer w = 0; w < valueOf(TLB_WAYS); w = w + 1)
            v[w] = vbm[w][s];
        return v;
    endfunction

    function Maybe#(Tuple2#(TlbWayIdx, LinkTlbEntry)) matchSet(
            Vector#(TLB_WAYS, LinkTlbEntry) entries, Bit#(TLB_WAYS) vmask, PageHandle pg);
        Maybe#(Tuple2#(TlbWayIdx, LinkTlbEntry)) hit = tagged Invalid;
        for (Integer w = 0; w < valueOf(TLB_WAYS); w = w + 1) begin
            LinkTlbEntry e = entries[w];
            if (vmask[w] == 1'b1 && e.page == pg)
                hit = tagged Valid tuple2(fromInteger(w), e);
        end
        return hit;
    endfunction

    function TlbWayIdx chooseWayFromEntries(
            Bit#(TLB_WAYS) vmask, TlbSetIdx s, TlbWayIdx rr_in, Maybe#(TlbWayIdx) avoid_way);
        Maybe#(TlbWayIdx) free_w = tagged Invalid;
        TlbWayIdx base_w = s[1:0];
        for (Integer w = 0; w < valueOf(TLB_WAYS); w = w + 1) begin
            TlbWayIdx wi = base_w + fromInteger(w);
            Bool banned = (avoid_way matches tagged Valid .aw ? (aw == wi) : False);
            if (!isValid(free_w) && !banned && vmask[wi] == 1'b0)
                free_w = tagged Valid wi;
        end
        TlbWayIdx rr = rr_in;
        if (avoid_way matches tagged Valid .aw &&& rr == aw)
            rr = rr + 1;
        return fromMaybe(rr, free_w);
    endfunction

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_apply (pw_reset_epoch || isValid(w_store.wget) || isValid(w_close.wget)
                      || isValid(w_link.wget) || isValid(rg_deferred_link)
                      || refill_q.notEmpty || retire_inval_q.notEmpty);
        if (pw_reset_epoch) begin
            for (Integer w = 0; w < valueOf(TLB_WAYS); w = w + 1)
                rg_way_valid[w] <= 0;
            rg_deferred_link <= tagged Invalid;
            refill_q.clear;
            retire_inval_q.clear;
        end else begin
            Vector#(TLB_WAYS, Bit#(TLB_SETS)) cur_vbm  = readVReg(rg_way_valid);
            Vector#(TLB_WAYS, Bit#(TLB_SETS)) next_vbm = cur_vbm;
            UInt#(16) cur_seq = rg_write_seq;
            UInt#(16) next_seq = cur_seq;
            Maybe#(TlbLinkReq) next_deferred_link = rg_deferred_link;

            Vector#(TLB_WAYS, Bool) way_busy = replicate(False);
            Maybe#(Tuple2#(TlbSetIdx, TlbWayIdx)) store_touch = tagged Invalid;
            Maybe#(Tuple2#(TlbSetIdx, TlbWayIdx)) link_touch  = tagged Invalid;
            Maybe#(Tuple2#(TlbSetIdx, TlbWayIdx)) rr_upd      = tagged Invalid;

            // Merge store and close if both arrive in the same cycle
            Maybe#(TlbStoreReq) eff_store = tagged Invalid;
            case (tuple2(w_store.wget, w_close.wget)) matches
                {tagged Valid .s, tagged Valid .c}: begin
                    TlbStoreReq m = s;
                    if (s.page == c.page) m.is_chunk_term = True;
                    eff_store = tagged Valid m;
                end
                {tagged Valid .s, .*}: eff_store = tagged Valid s;
                {.*, tagged Valid .c}: eff_store = tagged Valid c;
            endcase

            Maybe#(TlbLinkReq) eff_link = isValid(w_link.wget) ? w_link.wget : rg_deferred_link;

            Bool same_page_link = False;
            if (eff_store matches tagged Valid .sr &&& eff_link matches tagged Valid .lr) begin
                if (sr.page == lr.prev_page)
                    same_page_link = True;
            end

            // Pre-lookup predecessor link way (Read port #2) so any new store allocation
            // in ANY set avoids colliding with wp_sel on way_rf[wp_sel] write port!
            Maybe#(TlbWayIdx) link_target_way = tagged Invalid;
            TlbSetIdx link_set = 0;
            Vector#(TLB_WAYS, LinkTlbEntry) p_entries = replicate(unpack(0));
            Bit#(TLB_WAYS) p_vmask = 0;
            Maybe#(Tuple2#(TlbWayIdx, LinkTlbEntry)) hit_p = tagged Invalid;
            if (!same_page_link &&& eff_link matches tagged Valid .lr_pre) begin
                link_set  = tlbSetHash(lr_pre.prev_page);
                p_entries = readSet(link_set);
                p_vmask   = readSetValid(cur_vbm, link_set);
                hit_p     = matchSet(p_entries, p_vmask, lr_pre.prev_page);
                TlbWayIdx wp_pre = (hit_p matches tagged Valid {.hw, .*}
                    ? hw
                    : chooseWayFromEntries(p_vmask, link_set, rr_way_rf.sub(link_set), tagged Invalid));
                link_target_way = tagged Valid wp_pre;
            end

            // 1. Highest priority: active datapath store / tail close (Read port #1)
            if (eff_store matches tagged Valid .sr) begin
                TlbSetIdx s = tlbSetHash(sr.page);
                Vector#(TLB_WAYS, LinkTlbEntry) s_entries = readSet(s);
                Bit#(TLB_WAYS) s_vmask = readSetValid(cur_vbm, s);
                Bool is_new_page = (sr.idx == 0) && !isValid(w_close.wget);
                if (is_new_page)
                    next_seq = cur_seq + 1;

                let hit = matchSet(s_entries, s_vmask, sr.page);
                TlbWayIdx w_sel = ?;
                LinkTlbEntry upd_e = LinkTlbEntry {
                    birth_seq: is_new_page ? next_seq : cur_seq,
                    page: sr.page,
                    has_term: 1,
                    commit_idx: sr.idx,
                    terminal_none: sr.is_chunk_term,
                    has_link: 0,
                    link_idx: 0,
                    next_page: unpack(0)
                };
                if (hit matches tagged Valid {.hw, .he}) begin
                    w_sel = hw;
                    if (!is_new_page) begin
                        upd_e.birth_seq     = he.birth_seq;
                        upd_e.commit_idx    = (he.has_term == 1 && he.commit_idx > sr.idx) ? he.commit_idx : sr.idx;
                        upd_e.terminal_none = (he.has_term == 1 ? he.terminal_none : False) || sr.is_chunk_term;
                        upd_e.has_link      = he.has_link;
                        upd_e.link_idx      = he.link_idx;
                        upd_e.next_page     = he.next_page;
                    end
                end else begin
                    w_sel  = chooseWayFromEntries(s_vmask, s, rr_way_rf.sub(s), link_target_way);
                    rr_upd = tagged Valid tuple2(s, w_sel + 1);
                end

                if (same_page_link &&& eff_link matches tagged Valid .lr_same) begin
                    upd_e.has_link  = 1;
                    upd_e.link_idx  = lr_same.prev_idx;
                    upd_e.next_page = lr_same.next_page;
                    if (!isValid(w_link.wget))
                        next_deferred_link = tagged Invalid;
                end

                way_rf[w_sel].upd(s, upd_e);
                next_vbm[w_sel] = setTlbBit(next_vbm[w_sel], s, True);
                way_busy[w_sel] = True;
                store_touch     = tagged Valid tuple2(s, w_sel);
            end

            // 2. Predecessor page link update (uses pre-looked-up Read port #2; never dropped!)
            if (!same_page_link &&& eff_link matches tagged Valid .lr &&& link_target_way matches tagged Valid .wp_sel) begin
                LinkTlbEntry upd_p = LinkTlbEntry {
                    birth_seq: cur_seq,
                    page: lr.prev_page,
                    has_term: 1,
                    commit_idx: lr.prev_idx,
                    terminal_none: False,
                    has_link: 1,
                    link_idx: lr.prev_idx,
                    next_page: lr.next_page
                };
                if (hit_p matches tagged Valid {.*, .he}) begin
                    upd_p.birth_seq     = he.birth_seq;
                    upd_p.has_term      = 1;
                    upd_p.commit_idx    = (he.has_term == 1 && he.commit_idx > lr.prev_idx) ? he.commit_idx : lr.prev_idx;
                    upd_p.terminal_none = (he.has_term == 1) ? he.terminal_none : False;
                end else if (!isValid(rr_upd)) begin
                    rr_upd = tagged Valid tuple2(link_set, wp_sel + 1);
                end

                if (!way_busy[wp_sel]) begin
                    way_rf[wp_sel].upd(link_set, upd_p);
                    next_vbm[wp_sel] = setTlbBit(next_vbm[wp_sel], link_set, True);
                    way_busy[wp_sel] = True;
                    link_touch       = tagged Valid tuple2(link_set, wp_sel);
                    next_deferred_link = tagged Invalid;
                end else begin
                    next_deferred_link = tagged Valid lr;
                end
            end

            // 3. Shared background port (Read port #3: <= 5 total RegFile.sub ports!):
            //    Footer refill takes priority over 0-write-port retirement invalidation.
            Bool do_refill = refill_q.notEmpty;
            Bool do_retire = !do_refill && retire_inval_q.notEmpty;
            if (do_refill || do_retire) begin
                PageHandle bg_pg = do_refill ? refill_q.first.page : tpl_1(retire_inval_q.first);
                TlbSetIdx sb = tlbSetHash(bg_pg);
                Vector#(TLB_WAYS, LinkTlbEntry) b_entries = readSet(sb);
                Bit#(TLB_WAYS) b_vmask = readSetValid(cur_vbm, sb);
                let hit_b = matchSet(b_entries, b_vmask, bg_pg);
                if (do_refill) begin
                    PageFooterRsp rsp = refill_q.first;
                    TlbWayIdx wr_sel = ?;
                    LinkTlbEntry upd_r = LinkTlbEntry {
                        birth_seq: cur_seq,
                        page: rsp.page,
                        has_term: 1,
                        commit_idx: rsp.footer.commit_idx,
                        terminal_none: rsp.footer.terminal_none,
                        has_link: pack(rsp.footer.has_link),
                        link_idx: rsp.footer.link_idx,
                        next_page: rsp.footer.next_ref
                    };
                    if (hit_b matches tagged Valid {.hw, .he}) begin
                        wr_sel = hw;
                        upd_r.birth_seq     = he.birth_seq;
                        upd_r.commit_idx    = (he.has_term == 1 && he.commit_idx > rsp.footer.commit_idx)
                                                ? he.commit_idx : rsp.footer.commit_idx;
                        upd_r.terminal_none = (he.has_term == 1 ? he.terminal_none : False) || rsp.footer.terminal_none;
                        if (he.has_link == 1) begin
                            upd_r.has_link  = 1;
                            upd_r.link_idx  = he.link_idx;
                            upd_r.next_page = he.next_page;
                        end
                    end else begin
                        wr_sel = chooseWayFromEntries(b_vmask, sb, rr_way_rf.sub(sb), tagged Invalid);
                    end
                    if (!way_busy[wr_sel]) begin
                        way_rf[wr_sel].upd(sb, upd_r);
                        next_vbm[wr_sel] = setTlbBit(next_vbm[wr_sel], sb, True);
                        way_busy[wr_sel] = True;
                        if (!isValid(hit_b) && !isValid(rr_upd))
                            rr_upd = tagged Valid tuple2(sb, wr_sel + 1);
                        refill_q.deq;
                    end
                end else begin
                    UInt#(16) ret_seq = tpl_2(retire_inval_q.first);
                    if (hit_b matches tagged Valid {.hw, .he}) begin
                        Tuple2#(TlbSetIdx, TlbWayIdx) sw = tuple2(sb, hw);
                        Bool touched_now = (store_touch == tagged Valid sw)
                                        || (link_touch  == tagged Valid sw);
                        if (!touched_now && he.birth_seq <= ret_seq) begin
                            next_vbm[hw] = setTlbBit(next_vbm[hw], sb, False);
                        end
                    end
                    retire_inval_q.deq;
                end
            end

            if (rr_upd matches tagged Valid {.rs, .rw})
                rr_way_rf.upd(rs, rw);

            writeVReg(rg_way_valid, next_vbm);
            rg_write_seq     <= next_seq;
            rg_deferred_link <= next_deferred_link;
        end
    endrule

    method ActionValue#(Bit#(2)) init_page_gen(PageHandle freshly_leased_page);
        Bit#(2) g = rg_gen_ctr + 1;
        rg_gen_ctr <= g;
        return g;
    endmethod

    method Action write_slot(TaggedPage cur, FrameOffset idx, Bool is_chunk_term,
                             Maybe#(Tuple2#(TaggedPage, FrameOffset)) prev_to_link);
        w_store.wset(TlbStoreReq { page: cur.page, idx: idx, is_chunk_term: is_chunk_term });
        if (prev_to_link matches tagged Valid {.pv, .pidx})
            w_link.wset(TlbLinkReq { prev_page: pv.page, prev_idx: pidx, next_page: cur.page });
    endmethod

    method Action close_open_tail(TaggedPage tail_page, FrameOffset tail_idx);
        w_close.wset(TlbStoreReq { page: tail_page.page, idx: tail_idx, is_chunk_term: True });
    endmethod

    method Action install_refilled_footer(PageFooterRspBits rsp_bits) if (refill_q.notFull);
        refill_q.enq(unpack(rsp_bits));
    endmethod

    method Action notify_page_retired(PageHandle retired_page) if (retire_inval_q.notFull);
        retire_inval_q.enq(tuple2(retired_page, rg_write_seq));
    endmethod

    // Read port #4: returns tuple3(tlb_hit, has_link, next_page) for chained lookahead walking
    method Tuple3#(Bool, Bool, PageHandle) lookup_cached_link(PageHandle page);
        Bool hit = False;
        Bool hlink = False;
        PageHandle npg = unpack(0);
        TlbSetIdx s = tlbSetHash(page);
        Vector#(TLB_WAYS, Bit#(TLB_SETS)) vbm = readVReg(rg_way_valid);
        if (matchSet(readSet(s), readSetValid(vbm, s), page) matches tagged Valid {.*, .e}) begin
            hit   = True;
            hlink = (e.has_link == 1);
            npg   = e.next_page;
        end
        if (rg_deferred_link matches tagged Valid .dl &&& dl.prev_page == page) begin
            hit   = True;
            hlink = True;
            npg   = dl.next_page;
        end
        return tuple3(hit, hlink, npg);
    endmethod

    // Read port #5
    method VPTraverseResBits traverse_next(PageSlotId slot);
        VPTraverseRes res = VPTraverseRes {
            tlb_hit: False,
            payload_ready: False,
            nk: NEXT_PENDING,
            next_page: tagged Invalid
        };
        Maybe#(TlbLinkReq) def_match = tagged Invalid;
        if (rg_deferred_link matches tagged Valid .dl &&& dl.prev_page == slot.page)
            def_match = tagged Valid dl;

        TlbSetIdx s = tlbSetHash(slot.page);
        Vector#(TLB_WAYS, Bit#(TLB_SETS)) vbm = readVReg(rg_way_valid);
        if (matchSet(readSet(s), readSetValid(vbm, s), slot.page) matches tagged Valid {.*, .e}) begin
            Bit#(1) eff_has_link = e.has_link;
            FrameOffset eff_lidx = e.link_idx;
            PageHandle eff_npg   = e.next_page;
            FrameOffset eff_cidx = e.commit_idx;
            if (def_match matches tagged Valid .dl) begin
                eff_has_link = 1;
                eff_lidx     = dl.prev_idx;
                eff_npg      = dl.next_page;
                if (dl.prev_idx > eff_cidx) eff_cidx = dl.prev_idx;
            end
            PageTermEntry t = PageTermEntry {
                gen: 1, commit_idx: eff_cidx, terminal_none: e.terminal_none
            };
            PageLinkEntry l = PageLinkEntry {
                gen: 1, link_idx: eff_lidx, next_vpage: eff_npg
            };
            match {.rdy, .nk, .nxt} = pcResolveFrameLink(e.has_term == 1, t, eff_has_link == 1, l, slot.offset);
            res = VPTraverseRes {
                tlb_hit: True,
                payload_ready: rdy,
                nk: nk,
                next_page: (eff_has_link == 1) ? tagged Valid eff_npg : nxt
            };
        end else if (def_match matches tagged Valid .dl) begin
            PageTermEntry t = PageTermEntry {
                gen: 1, commit_idx: dl.prev_idx, terminal_none: False
            };
            PageLinkEntry l = PageLinkEntry {
                gen: 1, link_idx: dl.prev_idx, next_vpage: dl.next_page
            };
            match {.rdy, .nk, .nxt} = pcResolveFrameLink(True, t, True, l, slot.offset);
            res = VPTraverseRes {
                tlb_hit: True,
                payload_ready: rdy,
                nk: nk,
                next_page: tagged Valid dl.next_page
            };
        end
        return pack(res);
    endmethod

    method Action reset_descriptors();
        pw_reset_epoch.send();
    endmethod

endmodule

endpackage
