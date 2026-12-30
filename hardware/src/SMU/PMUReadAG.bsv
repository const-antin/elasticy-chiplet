package PMUReadAG;

// ============================================================================
// mkReadAG -- Synthesized Drain, Traversal, Repeat & Reorder Generator
// (Module 3 of the 9-Module Modular PMU; implements PMUModularIfcs::ReadAGIfc)
//
// Secret hidden by this module (Parnas): all read-side traversal and stop-token
// reconstruction algebra over self-describing PageSlotId { PageHandle page; FrameOffset offset }:
//   - Linked Bufferize & Release-on-EndToken (TRAV_SEQ_NEXT, token_rel_st, promote_tst)
//   - Internal Repeat + 64-deep token lookahead FIFO with 0-cycle chunk chaining
//   - SmallPool 2-cycle terminal lookahead catch-up wait (rg_small_read_wait)
//   - Passthrough self-drain (TRAV_PT_PREVIEW on live unlinked tail -> 0-portB
//     TRAV_PT_RESOLVE once link/end settles, TRAV_SEQ_NEXT when already linked)
//   - 256-Head Parallel L2B / B2L & par_accum (cur_cursor_rf + sect_cursor_rf +
//     O(1) 256-bit dirty/section bitmaps, pcParallelStamp, self-loop tokens)
//   - 128-Bucket Shuffle drain (1-hot ShuffleBucket selector via pending_self_token,
//     strict mask-ack handshake before bucket data, final_tile/tail overrides)
//   - 2D RetileTranspose strided batch reader (16-entry rt_batch_rf, Phase 15
//     ragged OOB synthetic_zero, block/split2d/accum2d Stage-3 beat metadata)
//
// Schedule: all value methods read ConfigReg / RegFile.sub; all Action methods
// feed one canonical sink rule canon_read_ag with single-assignment next_*
// updates (1.00 write fan-in, 0 G0004 conflicts, 100% CF method matrix!).
// Pure ASCII comments and apostrophe-free literals for bsc -cpp cleanliness.
// ============================================================================

import RegFile::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUTokenDescriptor::*;
import Configs::*;
import PMUModularIfcs::*;
import PMUPatternCore::*;

typedef struct {
    PageHandle  page;
    QSlotTicket qslot;
    Bool        dealloc;
    StopToken   st;
} RagTokEntry deriving (Bits, Eq, FShow);

function PageSlotId ragRtVaddrToSlot(UInt#(14) vaddr);
    UInt#(11) vpg = unpack(pack(vaddr)[13:3]);
    FrameOffset off = pack(vaddr)[2:0];
    return PageSlotId { page: VPReference { x: 0, y: 0, vp: vpg }, offset: off };
endfunction

function UInt#(14) ragRtHandleToBase(PageHandle h);
    Bit#(11) hi = pack(h.vp);
    Bit#(3)  lo = pack(h.x)[2:0];
    return unpack({ hi, lo });
endfunction

function UInt#(12) ragRtUnpackNtok(RT2DBatchDesc d);
    Bit#(7) hi7 = resize(pack(d.base_page.y));
    Bit#(5) lo5 = pack(d.n_tok);
    return unpack({ hi7, lo5 });
endfunction

(* synthesize *)
module mkReadAG(ReadAGIfc);

    // ------------------------------------------------------------------------
    // Mode Configuration & Pre-Decoded Predicates
    // ------------------------------------------------------------------------
    Reg#(PMUModeConfig) rg_cfg               <- mkConfigReg(unpack(0));
    Reg#(Bool)          rg_par_active        <- mkConfigReg(False);
    Reg#(Bool)          rg_par_l2b           <- mkConfigReg(True);
    Reg#(UInt#(16))     rg_par_n             <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_m             <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_rpmg          <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_heads_per_mg  <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_n_chunks      <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_cols_per_chk  <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_mg_per_blk    <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_eff_repeat_max    <- mkConfigReg(0);
    Reg#(Bool)          rg_small_collapses   <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_use_mem_stage  <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_is_accum2d     <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_is_split2d     <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_is_unblock     <- mkConfigReg(False);
    Reg#(UInt#(16))     rg_rt_rep_cnt        <- mkConfigReg(1);

    // ------------------------------------------------------------------------
    // Stream Closure, Active Sequential Cursor, Repeat & SmallPool Wait
    // ------------------------------------------------------------------------
    Reg#(Bool)               rg_token_stream_closed <- mkConfigReg(False);
    Reg#(Bool)               rg_data_stream_closed  <- mkConfigReg(False);
    Reg#(Maybe#(PageSlotId)) rg_et_last_slot        <- mkConfigReg(tagged Invalid);

    Reg#(Bool)               rg_seq_active          <- mkConfigReg(False);
    Reg#(PageSlotId)         rg_cur_slot            <- mkConfigReg(unpack(0));
    Reg#(QSlotTicket)        rg_cur_qslot           <- mkConfigReg(0);
    Reg#(Bool)               rg_cur_dealloc         <- mkConfigReg(True);
    Reg#(StopToken)          rg_cur_tok_st          <- mkConfigReg(0);

    Reg#(PageHandle)         rg_repeat_base_pg      <- mkConfigReg(unpack(0));
    Reg#(QSlotTicket)        rg_repeat_base_qslot   <- mkConfigReg(0);
    Reg#(Bool)               rg_repeat_orig_dealloc <- mkConfigReg(True);
    Reg#(StopToken)          rg_repeat_orig_st      <- mkConfigReg(0);
    Reg#(UInt#(16))          rg_loads_initiated     <- mkConfigReg(0);

    Reg#(UInt#(2))           rg_small_read_wait     <- mkConfigReg(0);
    Reg#(Bool)               rg_pt_reading          <- mkConfigReg(False);
    Reg#(Bool)               rg_pt_tail_sent        <- mkConfigReg(False);

    // 64-deep Token Lookahead FIFO
    RegFile#(Bit#(6), RagTokEntry) tok_la_rf  <- mkRegFileFull;
    Reg#(Bit#(6))                  rg_la_rptr <- mkConfigReg(0);
    Reg#(Bit#(6))                  rg_la_wptr <- mkConfigReg(0);
    Reg#(UInt#(7))                 rg_la_cnt  <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // 256-Head Parallel L2B / B2L & Section-Repeat State
    // ------------------------------------------------------------------------
    RegFile#(Bit#(8), Tuple2#(PageSlotId, QSlotTicket)) cur_cursor_rf  <- mkRegFileFull;
    RegFile#(Bit#(8), Tuple2#(PageSlotId, QSlotTicket)) sect_cursor_rf <- mkRegFileFull;
    Reg#(Bit#(256))  rg_cur_valid             <- mkConfigReg(0);
    Reg#(Bit#(256))  rg_cur_from_sect         <- mkConfigReg(0);
    Reg#(Bit#(256))  rg_sect_valid            <- mkConfigReg(0);

    Reg#(Bool)       rg_pr_reading            <- mkConfigReg(False);
    Reg#(Bool)       rg_par_wait_mat_retire   <- mkConfigReg(False);
    Reg#(Bool)       rg_par_capturing_sect    <- mkConfigReg(True);
    Reg#(UInt#(16))  rg_pr_mgroup_idx         <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_pr_mg_in_blk          <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_pr_chunk_col          <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_pr_row_in_mg          <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_pr_tile_in_chk        <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_sect_start_mg         <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_sect_start_mg_in_blk  <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_sect_start_cc         <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_par_repeat_ctr        <- mkConfigReg(0);
    Reg#(StopToken)  rg_par_mat_head_st       <- mkConfigReg(0);

    // Shared self-emitted token slot (Parallel continuation/replay OR ShuffleBucket)
    Reg#(Maybe#(PMUTokenDescriptor)) rg_self_token <- mkConfigReg(tagged Invalid);

    // ------------------------------------------------------------------------
    // 128-Bucket Shuffle Drain State
    // ------------------------------------------------------------------------
    RegFile#(Bit#(7), PageSlotId) shuf_tail_rf  <- mkRegFileFull;
    RegFile#(Bit#(7), PageSlotId) shuf_final_rf <- mkRegFileFull;
    Reg#(Bit#(128))  rg_shuf_valid       <- mkConfigReg(0);
    Reg#(Bool)       rg_shuf_draining    <- mkConfigReg(False);
    Reg#(Bool)       rg_shuf_reading     <- mkConfigReg(False);
    Reg#(Bool)       rg_shuf_use_head    <- mkConfigReg(False);
    Reg#(Bool)       rg_shuf_in_final    <- mkConfigReg(False);
    Reg#(UInt#(7))   rg_shuf_bucket      <- mkConfigReg(0);
    Reg#(StopToken)  rg_shuf_region_st   <- mkConfigReg(0);
    Reg#(TileSt)     rg_shuf_region_tst  <- mkConfigReg(0);
    Reg#(StopToken)  rg_shuf_out_st      <- mkConfigReg(0);
    Reg#(TileSt)     rg_shuf_out_tst     <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // 2D RetileTranspose Strided Batch Reader State (16-entry Batch Queue)
    // ------------------------------------------------------------------------
    RegFile#(Bit#(4), RT2DBatchDesc) rt_batch_rf <- mkRegFileFull;
    Reg#(Bit#(4))   rg_rtb_rptr       <- mkConfigReg(0);
    Reg#(Bit#(4))   rg_rtb_wptr       <- mkConfigReg(0);
    Reg#(UInt#(5))  rg_rtb_cnt        <- mkConfigReg(0);
    Reg#(UInt#(12)) rg_rt_mem_rd_t    <- mkConfigReg(0);
    Reg#(UInt#(12)) rg_rt_mem_rd_b    <- mkConfigReg(0);
    Reg#(UInt#(16)) rg_rt_mem_rep_idx <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // Canonical Action Wires
    // ------------------------------------------------------------------------
    RWire#(PMUModeConfig)                                    w_reconfig       <- mkRWire;
    RWire#(PMUTokenDescBits)                                 w_accept_tok     <- mkRWire;
    PulseWire                                                pw_accept_end    <- mkPulseWire;
    RWire#(Tuple2#(PageHandle, QSlotTicket))                 w_notify_pt_head <- mkRWire;
    RWire#(Maybe#(PageSlotId))                               w_notify_end_loc <- mkRWire;
    RWire#(RT2DBatchDesc)                                    w_push_batch     <- mkRWire;
    RWire#(Tuple5#(NextKind, Maybe#(PageHandle), QSlotTicket, PageSlotId, QSlotTicket)) w_commit <- mkRWire;
    RWire#(ModeRetireEntry)                                  w_retire         <- mkRWire;
    PulseWire                                                pw_ack_self_tok  <- mkPulseWire;

    GlobalPortID gid0 = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    function PMUTokenDescriptor mkSelfRefTok(PageHandle pg);
        Ref_Inner ref_bits = zeroExtend(pack(pg));
        return PMUTokenDescriptor {
            payload: tagged Reference tuple2(ref_bits, True),
            stop: 0,
            tile_stop: 0,
            id: gid0
        };
    endfunction

    function PMUTokenDescriptor mkShuffleBucketTok(UInt#(7) b, Bit#(128) valid_mask,
                                                   StopToken reg_st, TileSt reg_tst,
                                                   StopToken rank, StopToken lrank);
        Bit#(128) one128 = 1;
        Bool final_b = ((valid_mask & ~(one128 << pack(b))) == 0);
        StopToken b_st = final_b ? (reg_st - (rank - 1)) : 0;
        TileSt   b_tst = final_b ? (reg_tst - (lrank - 1)) : 0;
        return PMUTokenDescriptor {
            payload: tagged ShuffleBucket b,
            stop: b_st,
            tile_stop: b_tst,
            id: gid0
        };
    endfunction

    // Current head table lookup index (shared by Parallel and Shuffle)
    function Bit#(8) currentHeadIdx();
        if (rg_cfg.shuffle_enabled) begin
            return zeroExtend(pack(rg_shuf_bucket));
        end else begin
            UInt#(16) h16 = rg_pr_mgroup_idx * rg_par_heads_per_mg + rg_pr_row_in_mg;
            return truncate(pack(h16));
        end
    endfunction

    // Resolves starting slot & qslot for current Parallel row (or ongoing frame within row)
    function Tuple2#(PageSlotId, QSlotTicket) resolveParSlot(Bit#(8) h8, PageSlotId head_slot, QSlotTicket head_qslot);
        if (rg_pr_tile_in_chk != 0) begin
            return tuple2(rg_cur_slot, rg_cur_qslot);
        end else if (rg_cur_valid[h8] == 1) begin
            return cur_cursor_rf.sub(h8);
        end else if (rg_cur_from_sect[h8] == 1) begin
            return sect_cursor_rf.sub(h8);
        end else begin
            return tuple2(head_slot, head_qslot);
        end
    endfunction

    function Bool isSmallTerminalWaiting();
        PMUModeConfig c = rg_cfg;
        Bool small_term = rg_small_collapses
            || (zeroExtend(unpack(rg_cur_slot.offset)) + 1 >= c.small_length);
        return c.active && !rg_rt_use_mem_stage && !c.shuffle_enabled && !rg_par_active && !c.passthrough
            && c.small_enabled && rg_seq_active && small_term
            && (c.small_length <= 3) && (c.small_repeats <= 1)
            && (rg_la_cnt == 0) && !rg_token_stream_closed && !rg_data_stream_closed
            && (rg_small_read_wait < 2);
    endfunction

    // ------------------------------------------------------------------------
    // Pure Combinational Read-Issue Planner
    // ------------------------------------------------------------------------
    function Maybe#(ReadIssuePlan) computeIssue(Bool payload_ready, NextKind nk,
                                                Maybe#(PageHandle) next_page,
                                                QSlotTicket next_qslot,
                                                PageSlotId head_slot,
                                                QSlotTicket head_qslot);
        let _unused_np  = next_page;
        let _unused_nqs = next_qslot;
        PMUModeConfig c = rg_cfg;
        ReadIssuePlan plan = ReadIssuePlan {
            op: TRAV_SEQ_NEXT,
            target_slot: rg_cur_slot,
            target_qslot: rg_cur_qslot,
            dealloc_page: False,
            is_final_chunk_read: False,
            is_final_par_tile: False,
            is_final_matrix_beat: False,
            is_et_last_beat: False,
            out_st_override: 0,
            use_st_override: False,
            out_tst_override: 0,
            use_tst_override: False,
            promote_tst: False,
            token_rel_st: 0,
            par_read: False,
            synthetic_zero: False,
            retire_head_idx: 0,
            rt_blk_len: 0,
            rt_split2d_row: 0,
            rt_t_last: False,
            rt_batch_last: False,
            rt_rep_last: False
        };

        if (!c.active) begin
            return tagged Invalid;
        end

        // 1. 2D RetileTranspose Strided Batch Read
        else if (rg_rt_use_mem_stage) begin
            if (rg_rtb_cnt == 0) begin
                return tagged Invalid;
            end else begin
                RT2DBatchDesc bd = rt_batch_rf.sub(rg_rtb_rptr);
                UInt#(14) base_v = ragRtHandleToBase(bd.base_page);
                UInt#(12) n_tok  = ragRtUnpackNtok(bd);
                UInt#(12) b_cnt  = bd.b_cnt;
                UInt#(16) t16    = zeroExtend(rg_rt_mem_rd_t);
                UInt#(16) b16    = zeroExtend(b_cnt);
                UInt#(16) n16    = zeroExtend(n_tok);
                UInt#(16) o16    = (rg_rt_is_unblock || rg_rt_is_accum2d)
                    ? (zeroExtend(rg_rt_mem_rd_b) * n16 + t16)
                    : (rg_rt_is_split2d ? t16 : (t16 * b16 + zeroExtend(rg_rt_mem_rd_b)));
                Bool oob         = (o16 >= bd.entries);
                UInt#(14) raddr  = base_v + truncate(o16);

                Bool t_last   = (rg_rt_mem_rd_t + 1 >= n_tok);
                Bool b_last   = (rg_rt_mem_rd_b + 1 >= b_cnt);
                Bool rep_last = (rg_rt_mem_rep_idx + 1 >= rg_rt_rep_cnt);
                UInt#(5) chunk_pos = zeroExtend(unpack(pack(rg_rt_mem_rd_t)[3:0]));
                Bool chunk_end     = t_last || (chunk_pos == fromInteger(valueOf(TILE_SIZE) - 1));
                UInt#(5) chunk_len = chunk_pos + 1;
                Bool meta_t_last   = (rg_rt_is_accum2d || rg_rt_is_split2d) ? t_last : chunk_end;
                Bool meta_b_last   = (rg_rt_is_accum2d || rg_rt_is_split2d) ? b_last : (t_last && b_last);

                plan.op              = TRAV_SEEK_OFFSET;
                plan.target_slot     = ragRtVaddrToSlot(raddr);
                plan.target_qslot    = 0;
                plan.synthetic_zero  = oob;
                plan.dealloc_page    = (t_last && b_last && rep_last);
                plan.is_et_last_beat = (t_last && b_last && rep_last)
                                       && (rg_rtb_cnt == 1) && rg_data_stream_closed;
                plan.rt_blk_len      = rg_rt_is_accum2d ? truncate(n_tok) : chunk_len;
                plan.rt_split2d_row  = truncate(rg_rt_mem_rd_b);
                plan.rt_t_last       = meta_t_last;
                plan.rt_batch_last   = meta_b_last;
                plan.rt_rep_last     = rep_last;
                return tagged Valid plan;
            end
        end

        // 2. 128-Bucket Shuffle Drain
        else if (c.shuffle_enabled) begin
            if (!rg_shuf_draining || !rg_shuf_reading) begin
                return tagged Invalid;
            end else begin
                Bit#(7) b7         = pack(rg_shuf_bucket);
                PageSlotId cur     = rg_shuf_use_head ? head_slot : rg_cur_slot;
                QSlotTicket cur_qs = rg_shuf_use_head ? head_qslot : rg_cur_qslot;
                PageSlotId tail    = shuf_tail_rf.sub(b7);
                PageSlotId fts     = shuf_final_rf.sub(b7);
                Bool at_tail       = (cur == tail);
                Bool in_ft         = rg_shuf_in_final || (cur == fts);
                NextKind eff_nk    = at_tail ? NEXT_NONE : nk;

                if (payload_ready && eff_nk == NEXT_PENDING) begin
                    return tagged Invalid;
                end else begin
                    plan.op               = rg_shuf_use_head ? TRAV_SEEK_HEAD : TRAV_SEQ_NEXT;
                    plan.target_slot      = cur;
                    plan.target_qslot     = cur_qs;
                    plan.dealloc_page     = (eff_nk != NEXT_FRAME);
                    plan.use_st_override  = at_tail;
                    plan.out_st_override  = rg_shuf_out_st;
                    plan.use_tst_override = in_ft;
                    plan.out_tst_override = rg_shuf_out_tst;
                    plan.retire_head_idx  = zeroExtend(b7);
                    return tagged Valid plan;
                end
            end
        end

        // 3. 256-Head Parallel L2B / B2L & par_accum
        else if (rg_par_active) begin
            if (!rg_pr_reading) begin
                return tagged Invalid;
            end else begin
                Bit#(8) h8 = currentHeadIdx();
                match {.cur, .cur_qs} = resolveParSlot(h8, head_slot, head_qslot);
                if (payload_ready && nk == NEXT_PENDING) begin
                    return tagged Invalid;
                end else begin
                    Bool is_last_rpt = (rg_eff_repeat_max <= 1)
                        || (rg_par_repeat_ctr + 1 >= rg_eff_repeat_max);
                    let {st_out, et_out} = pcParallelStamp(
                        PcParStampCfg {
                            linear_to_blocked: rg_par_l2b,
                            cols_per_chunk: rg_par_cols_per_chk,
                            rows_per_mgroup: rg_par_rpmg,
                            n: rg_par_n,
                            m: rg_par_mg_per_blk,
                            matrix_head_st: rg_par_mat_head_st,
                            repeat_promotes: c.repeat_promotes,
                            repeat_rank: c.repeat_rank,
                            is_last_repeat: is_last_rpt,
                            matrix_et: 1
                        },
                        PcParPos {
                            tile_in_chunk: rg_pr_tile_in_chk,
                            row_in_mgroup: rg_pr_row_in_mg,
                            chunk_col: rg_pr_chunk_col,
                            mg_in_block: rg_pr_mg_in_blk
                        }
                    );
                    Bool is_term = (et_out == 1);
                    plan.op                   = (rg_pr_tile_in_chk == 0) ? TRAV_SEEK_HEAD : TRAV_SEQ_NEXT;
                    plan.target_slot          = cur;
                    plan.target_qslot         = cur_qs;
                    plan.dealloc_page         = is_last_rpt && (nk != NEXT_FRAME);
                    plan.is_final_par_tile    = is_last_rpt;
                    plan.is_final_matrix_beat = is_term;
                    plan.is_et_last_beat      = is_term && rg_data_stream_closed;
                    plan.use_st_override      = True;
                    plan.out_st_override      = st_out;
                    plan.par_read             = True;
                    plan.retire_head_idx      = h8;
                    return tagged Valid plan;
                end
            end
        end

        // 4. Passthrough Self-Drain (Preview + 0-portB Resolve + Normal Linked)
        else if (c.passthrough) begin
            if (!rg_seq_active) begin
                return tagged Invalid;
            end else if (!payload_ready) begin
                plan.op           = TRAV_SEQ_NEXT;
                plan.target_slot  = rg_cur_slot;
                plan.target_qslot = rg_cur_qslot;
                return tagged Valid plan;
            end else begin
                Bool link_settled = (nk == NEXT_FRAME) || (nk == NEXT_SET)
                                    || (rg_data_stream_closed && nk == NEXT_NONE);
                if (!link_settled) begin
                    if (!rg_pt_tail_sent) begin
                        plan.op           = TRAV_PT_PREVIEW;
                        plan.target_slot  = rg_cur_slot;
                        plan.target_qslot = rg_cur_qslot;
                        plan.dealloc_page = False;
                        return tagged Valid plan;
                    end else begin
                        return tagged Invalid;
                    end
                end else begin
                    plan.op              = rg_pt_tail_sent ? TRAV_PT_RESOLVE : TRAV_SEQ_NEXT;
                    plan.target_slot     = rg_cur_slot;
                    plan.target_qslot    = rg_cur_qslot;
                    plan.dealloc_page    = (nk != NEXT_FRAME);
                    plan.is_et_last_beat = rg_data_stream_closed && (nk == NEXT_NONE);
                    return tagged Valid plan;
                end
            end
        end

        // 5. Ordinary Bufferize / Release-on-ET / Accum / Internal Repeat / SmallPool
        else begin
            if (!rg_seq_active || isSmallTerminalWaiting()) begin
                return tagged Invalid;
            end else begin
                NextKind eff_nk = nk;
                if (c.small_enabled) begin
                    Bool sm_last = rg_small_collapses
                        || (zeroExtend(unpack(rg_cur_slot.offset)) + 1 >= c.small_length);
                    eff_nk = sm_last ? NEXT_NONE : NEXT_FRAME;
                end else if (c.release_on_et && rg_data_stream_closed
                             && (rg_et_last_slot == tagged Valid rg_cur_slot)) begin
                    eff_nk = NEXT_NONE;
                end

                if (payload_ready && eff_nk == NEXT_PENDING) begin
                    return tagged Invalid;
                end else begin
                    Bool is_last_rep  = (rg_eff_repeat_max <= 1)
                                        || (rg_loads_initiated >= rg_eff_repeat_max);
                    Bool eff_dealloc  = is_last_rep ? rg_cur_dealloc : False;
                    StopToken eff_st  = is_last_rep ? rg_cur_tok_st : 0;
                    Bool is_chunk_end = (eff_nk == NEXT_NONE);

                    plan.op                  = TRAV_SEQ_NEXT;
                    plan.target_slot         = rg_cur_slot;
                    plan.target_qslot        = rg_cur_qslot;
                    plan.dealloc_page        = eff_dealloc && (eff_nk != NEXT_FRAME);
                    plan.is_final_chunk_read = eff_dealloc && is_chunk_end;
                    plan.is_et_last_beat     = eff_dealloc && is_chunk_end && rg_data_stream_closed
                                               && (rg_et_last_slot == tagged Valid rg_cur_slot);
                    plan.token_rel_st        = eff_st;
                    plan.promote_tst         = c.token_promotes_t_st && eff_dealloc;
                    if (is_chunk_end && !c.release_on_et) begin
                        plan.use_st_override = True;
                        plan.out_st_override = isValid(c.accum_rank) ? eff_st : (c.rank + eff_st);
                    end
                    return tagged Valid plan;
                end
            end
        end
    endfunction

    // ------------------------------------------------------------------------
    // Single Canonical State-Update Rule (Write Fan-In = 1.00, 0 G0004!)
    // ------------------------------------------------------------------------
    Bool rag_has_work = isValid(w_reconfig.wget)
                     || pw_accept_end
                     || isValid(w_notify_end_loc.wget)
                     || isValid(w_retire.wget)
                     || pw_ack_self_tok
                     || isValid(w_push_batch.wget)
                     || isValid(w_notify_pt_head.wget)
                     || isValid(w_commit.wget)
                     || isValid(w_accept_tok.wget)
                     || (rg_la_cnt != 0)
                     || (rg_seq_active && rg_cfg.small_enabled);

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_read_ag (rag_has_work);
        if (w_reconfig.wget matches tagged Valid .nc) begin
            rg_cfg <= nc;
            Bool p_act = isValid(nc.parallel_cfg);
            ParallelConfig pcfg = fromMaybe(unpack(0), nc.parallel_cfg);
            Bool p_l2b = (pcfg.mode == Linear_To_Blocked);
            UInt#(16) pn    = (pcfg.n == 0) ? 1 : pcfg.n;
            UInt#(16) pm    = (pcfg.m == 0) ? 1 : pcfg.m;
            UInt#(16) prpmg = (pcfg.rows_per_mgroup == 0) ? 1 : pcfg.rows_per_mgroup;
            UInt#(16) pcpc  = (pcfg.cols_per_chunk == 0) ? 1 : pcfg.cols_per_chunk;
            rg_par_active       <= p_act;
            rg_par_l2b          <= p_l2b;
            rg_par_n            <= p_act ? pn : 1;
            rg_par_m            <= p_act ? pm : 1;
            rg_par_rpmg         <= p_act ? prpmg : 1;
            rg_par_heads_per_mg <= p_act ? (p_l2b ? prpmg : pn) : 1;
            rg_par_n_chunks     <= p_act ? (p_l2b ? pn : prpmg) : 1;
            rg_par_cols_per_chk <= p_act ? pcpc : 1;
            rg_par_mg_per_blk   <= p_act ? pm : 1;

            UInt#(16) eff_rep = nc.small_enabled ? nc.small_repeats : nc.internal_repeat;
            rg_eff_repeat_max  <= eff_rep;
            rg_small_collapses <= isValid(nc.accum_rank) && (pcNpDrain(fromMaybe(0, nc.accum_rank)) <= 1);

            Bool rt_mem = False;
            Bool rt_a2d = False;
            Bool rt_s2d = False;
            Bool rt_unb = False;
            UInt#(16) rt_rep = 1;
            if (nc.rt_cfg matches tagged Valid .rt) begin
                Bool is_blk = (rt.mode == Retile_Reblock || rt.mode == Retile_Unblock);
                rt_a2d = (rt.mode == Retile_AccumRows && rt.rank >= 3);
                rt_s2d = (rt.mode == Retile_SplitRows && rt.rank == 0);
                rt_unb = (rt.mode == Retile_Unblock);
                rt_mem = (is_blk && rt.rank >= 2) || rt_a2d || rt_s2d;
                rt_rep = (rt.repeat_count == 0) ? 1 : rt.repeat_count;
            end
            rg_rt_use_mem_stage <= rt_mem;
            rg_rt_is_accum2d    <= rt_a2d;
            rg_rt_is_split2d    <= rt_s2d;
            rg_rt_is_unblock    <= rt_unb;
            rg_rt_rep_cnt       <= rt_rep;

            rg_token_stream_closed  <= False;
            rg_data_stream_closed   <= False;
            rg_et_last_slot         <= tagged Invalid;
            rg_seq_active           <= False;
            rg_cur_slot             <= unpack(0);
            rg_cur_qslot            <= 0;
            rg_cur_dealloc          <= True;
            rg_cur_tok_st           <= 0;
            rg_repeat_base_pg       <= unpack(0);
            rg_repeat_base_qslot    <= 0;
            rg_repeat_orig_dealloc  <= True;
            rg_repeat_orig_st       <= 0;
            rg_loads_initiated      <= 0;
            rg_small_read_wait      <= 0;
            rg_pt_reading           <= False;
            rg_pt_tail_sent         <= False;
            rg_la_rptr              <= 0;
            rg_la_wptr              <= 0;
            rg_la_cnt               <= 0;

            rg_cur_valid            <= 0;
            rg_cur_from_sect        <= 0;
            rg_sect_valid           <= 0;
            rg_pr_reading           <= False;
            rg_par_wait_mat_retire  <= False;
            rg_par_capturing_sect   <= True;
            rg_pr_mgroup_idx        <= 0;
            rg_pr_mg_in_blk         <= 0;
            rg_pr_chunk_col         <= 0;
            rg_pr_row_in_mg         <= 0;
            rg_pr_tile_in_chk       <= 0;
            rg_sect_start_mg        <= 0;
            rg_sect_start_mg_in_blk <= 0;
            rg_sect_start_cc        <= 0;
            rg_par_repeat_ctr       <= 0;
            rg_par_mat_head_st      <= 0;
            rg_self_token           <= tagged Invalid;

            rg_shuf_valid           <= 0;
            rg_shuf_draining        <= False;
            rg_shuf_reading         <= False;
            rg_shuf_use_head        <= False;
            rg_shuf_in_final        <= False;
            rg_shuf_bucket          <= 0;
            rg_shuf_region_st       <= 0;
            rg_shuf_region_tst      <= 0;
            rg_shuf_out_st          <= 0;
            rg_shuf_out_tst         <= 0;

            rg_rtb_rptr             <= 0;
            rg_rtb_wptr             <= 0;
            rg_rtb_cnt              <= 0;
            rg_rt_mem_rd_t          <= 0;
            rg_rt_mem_rd_b          <= 0;
            rg_rt_mem_rep_idx       <= 0;
        end else begin
            PMUModeConfig c = rg_cfg;
            Bool par_accum  = isValid(c.accum_rank) && rg_par_active;

            // Initialize single-assignment next-state variables
            Bool               next_tok_closed     = rg_token_stream_closed;
            Bool               next_data_closed    = rg_data_stream_closed;
            Maybe#(PageSlotId) next_et_last_slot   = rg_et_last_slot;

            Bool               next_seq_active     = rg_seq_active;
            PageSlotId         next_cur_slot       = rg_cur_slot;
            QSlotTicket        next_cur_qslot      = rg_cur_qslot;
            Bool               next_cur_dealloc    = rg_cur_dealloc;
            StopToken          next_cur_tok_st     = rg_cur_tok_st;
            PageHandle         next_rep_base_pg    = rg_repeat_base_pg;
            QSlotTicket        next_rep_base_qslot = rg_repeat_base_qslot;
            Bool               next_rep_orig_deall = rg_repeat_orig_dealloc;
            StopToken          next_rep_orig_st    = rg_repeat_orig_st;
            UInt#(16)          next_loads_init     = rg_loads_initiated;
            UInt#(2)           next_small_wait     = rg_small_read_wait;
            Bool               next_pt_reading     = rg_pt_reading;
            Bool               next_pt_tail_sent   = rg_pt_tail_sent;

            Bool               la_enq              = False;
            Bool               la_deq              = False;
            Bool               la_clear            = False;

            Bit#(256)          next_cur_valid      = rg_cur_valid;
            Bit#(256)          next_cur_from_sect  = rg_cur_from_sect;
            Bit#(256)          next_sect_valid     = rg_sect_valid;
            Bool               next_pr_reading     = rg_pr_reading;
            Bool               next_par_wait_ret   = rg_par_wait_mat_retire;
            Bool               next_par_capt_sect  = rg_par_capturing_sect;
            UInt#(16)          next_pr_mg_idx      = rg_pr_mgroup_idx;
            UInt#(16)          next_pr_mg_in_blk   = rg_pr_mg_in_blk;
            UInt#(16)          next_pr_chunk_col   = rg_pr_chunk_col;
            UInt#(16)          next_pr_row_in_mg   = rg_pr_row_in_mg;
            UInt#(16)          next_pr_tile_in_chk = rg_pr_tile_in_chk;
            UInt#(16)          next_sect_start_mg  = rg_sect_start_mg;
            UInt#(16)          next_sect_mg_in_blk = rg_sect_start_mg_in_blk;
            UInt#(16)          next_sect_start_cc  = rg_sect_start_cc;
            UInt#(16)          next_par_rep_ctr    = rg_par_repeat_ctr;
            StopToken          next_par_mat_hst    = rg_par_mat_head_st;
            Maybe#(PMUTokenDescriptor) next_self_tok = rg_self_token;

            Bit#(128)          next_shuf_valid     = rg_shuf_valid;
            Bool               next_shuf_draining  = rg_shuf_draining;
            Bool               next_shuf_reading   = rg_shuf_reading;
            Bool               next_shuf_use_head  = rg_shuf_use_head;
            Bool               next_shuf_in_final  = rg_shuf_in_final;
            UInt#(7)           next_shuf_bucket    = rg_shuf_bucket;
            StopToken          next_shuf_reg_st    = rg_shuf_region_st;
            TileSt             next_shuf_reg_tst   = rg_shuf_region_tst;
            StopToken          next_shuf_out_st    = rg_shuf_out_st;
            TileSt             next_shuf_out_tst   = rg_shuf_out_tst;

            Bool               rtb_enq             = False;
            Bool               rtb_deq             = False;
            UInt#(12)          next_rt_rd_t        = rg_rt_mem_rd_t;
            UInt#(12)          next_rt_rd_b        = rg_rt_mem_rd_b;
            UInt#(16)          next_rt_rep_idx     = rg_rt_mem_rep_idx;

            // 1. Stream-end notifications
            if (pw_accept_end)
                next_tok_closed = True;

            if (w_notify_end_loc.wget matches tagged Valid .m_slot) begin
                next_data_closed  = True;
                next_et_last_slot = m_slot;
            end

            // 2. Retirement callback (Parallel matrix_done OR Shuffle bucket_done)
            if (w_retire.wget matches tagged Valid .ret) begin
                if (ret.matrix_done && rg_par_active) begin
                    next_par_wait_ret = False;
                    next_par_mat_hst  = 0;
                end
                if (ret.shuffle_bucket_done && c.shuffle_enabled) begin
                    Bit#(128) one128 = 1;
                    Bit#(7) rb7 = ret.head_idx[6:0];
                    Bit#(128) rem_valid = next_shuf_valid & ~(one128 << rb7);
                    next_shuf_valid   = rem_valid;
                    next_shuf_reading = False;
                    if (rem_valid == 0) begin
                        next_shuf_draining = False;
                        next_self_tok      = tagged Invalid;
                    end else begin
                        UInt#(7) nb = fromMaybe(0, pcFirstBit128(rem_valid));
                        next_shuf_bucket = nb;
                        next_self_tok    = tagged Valid mkShuffleBucketTok(
                            nb, rem_valid, next_shuf_reg_st, next_shuf_reg_tst,
                            c.rank, c.shuffle_logical_rank
                        );
                    end
                end
            end

            // 3. Self-token acknowledgement
            if (pw_ack_self_tok) begin
                next_self_tok = tagged Invalid;
                if (c.shuffle_enabled && next_shuf_draining && !next_shuf_reading) begin
                    Bit#(128) one128 = 1;
                    Bool final_b = ((next_shuf_valid & ~(one128 << pack(next_shuf_bucket))) == 0);
                    next_shuf_reading  = True;
                    next_shuf_use_head = True;
                    next_shuf_in_final = False;
                    next_shuf_out_st   = final_b ? (next_shuf_reg_st + 1) : c.rank;
                    next_shuf_out_tst  = final_b ? (next_shuf_reg_tst + 1) : c.shuffle_logical_rank;
                end
            end

            // 4. 2D-RT batch push OR Shuffle tile/region notification
            if (w_push_batch.wget matches tagged Valid .bdesc) begin
                if (next_data_closed && !(isValid(w_notify_end_loc.wget))) begin
                    next_data_closed  = False;
                    next_et_last_slot = tagged Invalid;
                end
                if (rg_rt_use_mem_stage) begin
                    rt_batch_rf.upd(rg_rtb_wptr, bdesc);
                    rtb_enq = True;
                end else if (c.shuffle_enabled) begin
                    Bit#(5) flags    = pack(bdesc.n_tok);
                    Bool has_tile    = (flags[0] == 1);
                    Bool upd_final   = (flags[1] == 1);
                    Bool reg_close   = (flags[2] == 1);
                    Bit#(7) b7       = truncate(pack(bdesc.b_cnt));
                    PageSlotId sslot = PageSlotId {
                        page: bdesc.base_page,
                        offset: truncate(pack(bdesc.entries))
                    };
                    if (has_tile) begin
                        Bit#(128) one128 = 1;
                        shuf_tail_rf.upd(b7, sslot);
                        if (upd_final || (next_shuf_valid[b7] == 0))
                            shuf_final_rf.upd(b7, sslot);
                        next_shuf_valid = next_shuf_valid | (one128 << b7);
                    end
                    if (reg_close && next_shuf_valid != 0) begin
                        UInt#(7) b_first  = fromMaybe(0, pcFirstBit128(next_shuf_valid));
                        next_shuf_draining = True;
                        next_shuf_reading  = False;
                        next_shuf_bucket   = b_first;
                        next_shuf_reg_st   = bdesc.batch_st;
                        next_shuf_reg_tst  = bdesc.batch_tst;
                        next_self_tok      = tagged Valid mkShuffleBucketTok(
                            b_first, next_shuf_valid, bdesc.batch_st, bdesc.batch_tst,
                            c.rank, c.shuffle_logical_rank
                        );
                    end
                end
            end

            // 5. Passthrough stream head notification
            if (w_notify_pt_head.wget matches tagged Valid {.pt_pg, .pt_qs}) begin
                if (c.passthrough && !rg_pt_reading && !rg_seq_active) begin
                    if (next_data_closed && !isValid(w_notify_end_loc.wget)) begin
                        next_data_closed  = False;
                        next_et_last_slot = tagged Invalid;
                    end
                    next_seq_active   = True;
                    next_pt_reading   = True;
                    next_pt_tail_sent = False;
                    next_cur_slot     = PageSlotId { page: pt_pg, offset: 0 };
                    next_cur_qslot    = pt_qs;
                    next_cur_dealloc  = True;
                    next_cur_tok_st   = 0;
                end
            end

            // 6. SmallPool 2-cc terminal delay counter
            if (isSmallTerminalWaiting() && !isValid(w_commit.wget)) begin
                next_small_wait = rg_small_read_wait + 1;
            end

            // 7. Commit issue step
            if (w_commit.wget matches tagged Valid {.nk, .next_page, .next_qslot, .head_slot, .head_qslot}) begin
                next_small_wait = 0;

                // 7a. 2D RetileTranspose advance
                if (rg_rt_use_mem_stage) begin
                    RT2DBatchDesc bd = rt_batch_rf.sub(rg_rtb_rptr);
                    UInt#(12) n_tok  = ragRtUnpackNtok(bd);
                    UInt#(12) b_cnt  = bd.b_cnt;
                    Bool t_last   = (rg_rt_mem_rd_t + 1 >= n_tok);
                    Bool b_last   = (rg_rt_mem_rd_b + 1 >= b_cnt);
                    Bool rep_last = (rg_rt_mem_rep_idx + 1 >= rg_rt_rep_cnt);
                    if (t_last && b_last) begin
                        next_rt_rd_t = 0;
                        next_rt_rd_b = 0;
                        if (rep_last) begin
                            rtb_deq         = True;
                            next_rt_rep_idx = 0;
                        end else begin
                            next_rt_rep_idx = rg_rt_mem_rep_idx + 1;
                        end
                    end else if (t_last) begin
                        next_rt_rd_t = 0;
                        next_rt_rd_b = rg_rt_mem_rd_b + 1;
                    end else begin
                        next_rt_rd_t = rg_rt_mem_rd_t + 1;
                    end
                end

                // 7b. 128-Bucket Shuffle advance
                else if (c.shuffle_enabled) begin
                    Bit#(7) b7         = pack(rg_shuf_bucket);
                    PageSlotId cur     = rg_shuf_use_head ? head_slot : rg_cur_slot;
                    QSlotTicket cur_qs = rg_shuf_use_head ? head_qslot : rg_cur_qslot;
                    PageSlotId tail    = shuf_tail_rf.sub(b7);
                    PageSlotId fts     = shuf_final_rf.sub(b7);
                    Bool at_tail       = (cur == tail);
                    Bool in_ft         = rg_shuf_in_final || (cur == fts);
                    NextKind eff_nk    = at_tail ? NEXT_NONE : nk;

                    next_shuf_use_head = False;
                    next_shuf_in_final = in_ft;
                    if (eff_nk == NEXT_FRAME) begin
                        next_cur_slot  = PageSlotId { page: cur.page, offset: cur.offset + 1 };
                        next_cur_qslot = cur_qs;
                    end else if (eff_nk == NEXT_SET &&& next_page matches tagged Valid .npg) begin
                        next_cur_slot  = PageSlotId { page: npg, offset: 0 };
                        next_cur_qslot = next_qslot;
                    end else begin
                        // End of bucket chain; wait for on_retire(shuffle_bucket_done)
                        next_shuf_reading = False;
                    end
                end

                // 7c. 256-Head Parallel L2B / B2L advance
                else if (rg_par_active) begin
                    Bit#(8) h8 = currentHeadIdx();
                    match {.cur, .cur_qs} = resolveParSlot(h8, head_slot, head_qslot);
                    Bit#(256) one256 = 1;
                    Bit#(256) hmask  = one256 << h8;

                    if (rg_par_capturing_sect && rg_pr_tile_in_chk == 0 && rg_pr_chunk_col != 0) begin
                        sect_cursor_rf.upd(h8, tuple2(cur, cur_qs));
                        next_sect_valid = next_sect_valid | hmask;
                    end

                    Maybe#(Tuple2#(PageSlotId, QSlotTicket)) m_nxt_slot = tagged Invalid;
                    if (nk == NEXT_FRAME)
                        m_nxt_slot = tagged Valid tuple2(PageSlotId { page: cur.page, offset: cur.offset + 1 }, cur_qs);
                    else if (nk == NEXT_SET &&& next_page matches tagged Valid .npg)
                        m_nxt_slot = tagged Valid tuple2(PageSlotId { page: npg, offset: 0 }, next_qslot);

                    UInt#(16) next_tile = rg_pr_tile_in_chk + 1;
                    Bool row_done = (next_tile >= rg_par_cols_per_chk);
                    if (!row_done) begin
                        next_pr_tile_in_chk = next_tile;
                        let {ns_cur, nqs_cur} = fromMaybe(tuple2(cur, cur_qs), m_nxt_slot);
                        next_cur_slot       = ns_cur;
                        next_cur_qslot      = nqs_cur;
                    end else begin
                        next_pr_tile_in_chk = 0;
                        if (m_nxt_slot matches tagged Valid .ns_pair) begin
                            cur_cursor_rf.upd(h8, ns_pair);
                            next_cur_valid = next_cur_valid | hmask;
                        end
                        UInt#(16) next_row = rg_pr_row_in_mg + 1;
                        if (next_row < rg_par_heads_per_mg) begin
                            next_pr_row_in_mg = next_row;
                        end else begin
                            // Sub-block complete!
                            next_pr_row_in_mg = 0;
                            next_pr_reading   = False;

                            Bool last_cc = (rg_pr_chunk_col + 1 >= rg_par_n_chunks);
                            Bool last_mg = (rg_pr_mg_in_blk + 1 >= rg_par_mg_per_blk);
                            StopToken sect_st = rg_par_l2b
                                ? ((last_cc && last_mg) ? 4 : (last_cc ? 3 : 2))
                                : ((last_cc && last_mg) ? 2 : 1);
                            Bool is_sect_end = (sect_st >= c.repeat_rank);
                            Bool reps_rem    = (rg_eff_repeat_max > 1)
                                               && (rg_par_repeat_ctr + 1 < rg_eff_repeat_max);

                            if (is_sect_end && reps_rem) begin
                                next_par_rep_ctr   = rg_par_repeat_ctr + 1;
                                next_par_capt_sect = False;
                                next_pr_chunk_col  = rg_sect_start_cc;
                                next_pr_mg_idx     = rg_sect_start_mg;
                                next_pr_mg_in_blk  = rg_sect_start_mg_in_blk;
                                next_cur_valid     = 0;
                                next_cur_from_sect = (rg_sect_start_cc == 0) ? 0 : next_sect_valid;
                                next_self_tok      = tagged Valid mkSelfRefTok(cur.page);
                            end else begin
                                UInt#(16) eff_old_rep = rg_par_repeat_ctr;
                                if (is_sect_end) begin
                                    next_par_rep_ctr   = 0;
                                    next_par_capt_sect = True;
                                    next_sect_valid    = 0;
                                    next_cur_from_sect = 0;
                                end
                                UInt#(16) next_cc = rg_pr_chunk_col + 1;
                                if (next_cc < rg_par_n_chunks) begin
                                    next_pr_chunk_col = next_cc;
                                    if (is_sect_end) begin
                                        next_sect_start_cc  = next_cc;
                                        next_sect_start_mg  = rg_pr_mgroup_idx;
                                        next_sect_mg_in_blk = rg_pr_mg_in_blk;
                                    end
                                    next_self_tok = tagged Valid mkSelfRefTok(cur.page);
                                end else begin
                                    next_pr_chunk_col  = 0;
                                    next_cur_valid     = 0;
                                    next_cur_from_sect = 0;
                                    UInt#(16) next_mg  = rg_pr_mgroup_idx + 1;
                                    UInt#(16) next_mib = pcMgInBlockNext(rg_pr_mg_in_blk, rg_par_mg_per_blk);
                                    if (next_mg >= rg_par_m) begin
                                        // Full matrix read on final repeat!
                                        next_pr_mg_idx      = 0;
                                        next_pr_mg_in_blk   = 0;
                                        next_sect_start_mg  = 0;
                                        next_sect_mg_in_blk = 0;
                                        next_sect_start_cc  = 0;
                                        next_par_capt_sect  = True;
                                        next_sect_valid     = 0;
                                        next_par_rep_ctr    = 0;
                                        next_par_wait_ret   = True;
                                        next_self_tok       = tagged Invalid;
                                        la_clear            = True;
                                    end else begin
                                        next_pr_mg_idx    = next_mg;
                                        next_pr_mg_in_blk = next_mib;
                                        if (is_sect_end) begin
                                            next_sect_start_cc  = 0;
                                            next_sect_start_mg  = next_mg;
                                            next_sect_mg_in_blk = next_mib;
                                        end
                                        if ((!is_sect_end && eff_old_rep > 0) || par_accum) begin
                                            next_self_tok = tagged Valid mkSelfRefTok(cur.page);
                                        end
                                    end
                                end
                            end
                        end
                    end
                end

                // 7d. Passthrough advance
                else if (c.passthrough) begin
                    Bool link_settled = (nk == NEXT_FRAME) || (nk == NEXT_SET)
                                        || (rg_data_stream_closed && nk == NEXT_NONE);
                    if (!link_settled) begin
                        // Previewed open tail: stay parked on rg_cur_slot
                        next_pt_tail_sent = True;
                    end else begin
                        next_pt_tail_sent = False;
                        if (nk == NEXT_FRAME) begin
                            next_cur_slot  = PageSlotId { page: rg_cur_slot.page, offset: rg_cur_slot.offset + 1 };
                            next_cur_qslot = rg_cur_qslot;
                        end else if (nk == NEXT_SET &&& next_page matches tagged Valid .npg) begin
                            next_cur_slot  = PageSlotId { page: npg, offset: 0 };
                            next_cur_qslot = next_qslot;
                        end else begin
                            // End of passthrough stream (NEXT_NONE after Tag_EndToken)
                            next_seq_active = False;
                            next_pt_reading = False;
                        end
                    end
                end

                // 7e. Ordinary Bufferize / Release-on-ET / Accum / Repeat / SmallPool advance
                else begin
                    NextKind eff_nk = nk;
                    if (c.small_enabled) begin
                        Bool sm_last = rg_small_collapses
                            || (zeroExtend(unpack(rg_cur_slot.offset)) + 1 >= c.small_length);
                        eff_nk = sm_last ? NEXT_NONE : NEXT_FRAME;
                    end else if (c.release_on_et && rg_data_stream_closed
                                 && (rg_et_last_slot == tagged Valid rg_cur_slot)) begin
                        eff_nk = NEXT_NONE;
                    end

                    if (eff_nk == NEXT_FRAME) begin
                        next_cur_slot  = PageSlotId { page: rg_cur_slot.page, offset: rg_cur_slot.offset + 1 };
                        next_cur_qslot = rg_cur_qslot;
                    end else if (eff_nk == NEXT_SET &&& next_page matches tagged Valid .npg) begin
                        next_cur_slot  = PageSlotId { page: npg, offset: 0 };
                        next_cur_qslot = next_qslot;
                    end else begin
                        // Chunk reached NEXT_NONE: replay internal repeat or chain lookahead!
                        if (rg_eff_repeat_max > 1 && rg_loads_initiated < rg_eff_repeat_max) begin
                            UInt#(16) n_init = rg_loads_initiated + 1;
                            Bool is_last     = (n_init >= rg_eff_repeat_max);
                            next_loads_init  = n_init;
                            next_cur_slot    = PageSlotId { page: rg_repeat_base_pg, offset: 0 };
                            next_cur_qslot   = rg_repeat_base_qslot;
                            next_cur_dealloc = is_last ? rg_repeat_orig_dealloc : False;
                            next_cur_tok_st  = rg_repeat_orig_st;
                        end else if (rg_la_cnt > 0) begin
                            RagTokEntry la = tok_la_rf.sub(rg_la_rptr);
                            la_deq         = True;
                            next_cur_slot  = PageSlotId { page: la.page, offset: 0 };
                            next_cur_qslot = la.qslot;
                            if (rg_eff_repeat_max > 1) begin
                                next_rep_base_pg    = la.page;
                                next_rep_base_qslot = la.qslot;
                                next_rep_orig_deall = la.dealloc;
                                next_rep_orig_st    = la.st;
                                next_loads_init     = 1;
                                next_cur_dealloc    = False;
                                next_cur_tok_st     = la.st;
                            end else begin
                                next_loads_init  = 1;
                                next_cur_dealloc = la.dealloc;
                                next_cur_tok_st  = la.st;
                            end
                        end else begin
                            next_seq_active = False;
                            next_loads_init = 0;
                        end
                    end
                end
            end

            // 8. Wake from 64-deep lookahead queue when reader is idle
            if (!la_clear && !la_deq && (rg_la_cnt > 0) && !rg_rt_use_mem_stage && !c.shuffle_enabled && !c.passthrough) begin
                if (rg_par_active) begin
                    if (!next_pr_reading && !next_par_wait_ret) begin
                        la_deq              = True;
                        next_pr_reading     = True;
                        next_pr_row_in_mg   = 0;
                        next_pr_tile_in_chk = 0;
                        if (next_par_capt_sect && next_pr_chunk_col == 0) begin
                            next_sect_start_mg  = next_pr_mg_idx;
                            next_sect_mg_in_blk = next_pr_mg_in_blk;
                            next_sect_start_cc  = 0;
                        end
                    end
                end else if (!next_seq_active) begin
                    RagTokEntry la  = tok_la_rf.sub(rg_la_rptr);
                    la_deq          = True;
                    next_seq_active = True;
                    next_cur_slot   = PageSlotId { page: la.page, offset: 0 };
                    next_cur_qslot  = la.qslot;
                    if (rg_eff_repeat_max > 1) begin
                        next_rep_base_pg    = la.page;
                        next_rep_base_qslot = la.qslot;
                        next_rep_orig_deall = la.dealloc;
                        next_rep_orig_st    = la.st;
                        next_loads_init     = 1;
                        next_cur_dealloc    = False;
                        next_cur_tok_st     = la.st;
                    end else begin
                        next_loads_init  = 1;
                        next_cur_dealloc = la.dealloc;
                        next_cur_tok_st  = la.st;
                    end
                end
            end

            // 9. Accept incoming token (0-cycle start if idle & queue empty, else push to 64-deep tok_la_rf)
            if (w_accept_tok.wget matches tagged Valid .tok_bits) begin
                PMUTokenDescriptor td = unpack(tok_bits);
                if (td.payload matches tagged Reference {.ref_bits, .deall}) begin
                    QSlotTicket qslot = ref_bits[55:44];
                    Bit#(64) clean_ref = ref_bits;
                    clean_ref[63:44]   = 0;
                    PageHandle pg      = unpack(truncate(clean_ref));
                    if (rg_par_active && ref_bits[60] == 1) begin
                        next_par_mat_hst = unpack(ref_bits[59:56]);
                    end

                    UInt#(7) rem_la = la_clear ? 0 : (rg_la_cnt - (la_deq ? 1 : 0));
                    if (rg_par_active) begin
                        if (!next_pr_reading && !next_par_wait_ret && rem_la == 0) begin
                            next_pr_reading     = True;
                            next_pr_row_in_mg   = 0;
                            next_pr_tile_in_chk = 0;
                            if (next_par_capt_sect && next_pr_chunk_col == 0) begin
                                next_sect_start_mg  = next_pr_mg_idx;
                                next_sect_mg_in_blk = next_pr_mg_in_blk;
                                next_sect_start_cc  = 0;
                            end
                        end else if (!la_clear) begin
                            tok_la_rf.upd(rg_la_wptr, RagTokEntry { page: pg, qslot: qslot, dealloc: deall, st: td.stop });
                            la_enq = True;
                        end
                    end else begin
                        if (!next_seq_active && rem_la == 0) begin
                            next_seq_active = True;
                            next_cur_slot   = PageSlotId { page: pg, offset: 0 };
                            next_cur_qslot  = qslot;
                            if (rg_eff_repeat_max > 1) begin
                                next_rep_base_pg    = pg;
                                next_rep_base_qslot = qslot;
                                next_rep_orig_deall = deall;
                                next_rep_orig_st    = td.stop;
                                next_loads_init     = 1;
                                next_cur_dealloc    = False;
                                next_cur_tok_st     = td.stop;
                            end else begin
                                next_loads_init  = 1;
                                next_cur_dealloc = deall;
                                next_cur_tok_st  = td.stop;
                            end
                        end else begin
                            tok_la_rf.upd(rg_la_wptr, RagTokEntry { page: pg, qslot: qslot, dealloc: deall, st: td.stop });
                            la_enq = True;
                        end
                    end
                end
            end

            // Commit all registers once
            rg_token_stream_closed  <= next_tok_closed;
            rg_data_stream_closed   <= next_data_closed;
            rg_et_last_slot         <= next_et_last_slot;
            rg_seq_active           <= next_seq_active;
            rg_cur_slot             <= next_cur_slot;
            rg_cur_qslot            <= next_cur_qslot;
            rg_cur_dealloc          <= next_cur_dealloc;
            rg_cur_tok_st           <= next_cur_tok_st;
            rg_repeat_base_pg       <= next_rep_base_pg;
            rg_repeat_base_qslot    <= next_rep_base_qslot;
            rg_repeat_orig_dealloc  <= next_rep_orig_deall;
            rg_repeat_orig_st       <= next_rep_orig_st;
            rg_loads_initiated      <= next_loads_init;
            rg_small_read_wait      <= next_small_wait;
            rg_pt_reading           <= next_pt_reading;
            rg_pt_tail_sent         <= next_pt_tail_sent;

            if (la_clear) begin
                rg_la_rptr <= 0;
                rg_la_wptr <= 0;
                rg_la_cnt  <= 0;
            end else begin
                rg_la_rptr <= rg_la_rptr + (la_deq ? 1 : 0);
                rg_la_wptr <= rg_la_wptr + (la_enq ? 1 : 0);
                rg_la_cnt  <= rg_la_cnt  + (la_enq ? 1 : 0) - (la_deq ? 1 : 0);
            end

            rg_cur_valid            <= next_cur_valid;
            rg_cur_from_sect        <= next_cur_from_sect;
            rg_sect_valid           <= next_sect_valid;
            rg_pr_reading           <= next_pr_reading;
            rg_par_wait_mat_retire  <= next_par_wait_ret;
            rg_par_capturing_sect   <= next_par_capt_sect;
            rg_pr_mgroup_idx        <= next_pr_mg_idx;
            rg_pr_mg_in_blk         <= next_pr_mg_in_blk;
            rg_pr_chunk_col         <= next_pr_chunk_col;
            rg_pr_row_in_mg         <= next_pr_row_in_mg;
            rg_pr_tile_in_chk       <= next_pr_tile_in_chk;
            rg_sect_start_mg        <= next_sect_start_mg;
            rg_sect_start_mg_in_blk <= next_sect_mg_in_blk;
            rg_sect_start_cc        <= next_sect_start_cc;
            rg_par_repeat_ctr       <= next_par_rep_ctr;
            rg_par_mat_head_st      <= next_par_mat_hst;
            rg_self_token           <= next_self_tok;

            rg_shuf_valid           <= next_shuf_valid;
            rg_shuf_draining        <= next_shuf_draining;
            rg_shuf_reading         <= next_shuf_reading;
            rg_shuf_use_head        <= next_shuf_use_head;
            rg_shuf_in_final        <= next_shuf_in_final;
            rg_shuf_bucket          <= next_shuf_bucket;
            rg_shuf_region_st       <= next_shuf_reg_st;
            rg_shuf_region_tst      <= next_shuf_reg_tst;
            rg_shuf_out_st          <= next_shuf_out_st;
            rg_shuf_out_tst         <= next_shuf_out_tst;

            rg_rtb_rptr             <= rg_rtb_rptr + (rtb_deq ? 1 : 0);
            rg_rtb_wptr             <= rg_rtb_wptr + (rtb_enq ? 1 : 0);
            rg_rtb_cnt              <= rg_rtb_cnt  + (rtb_enq ? 1 : 0) - (rtb_deq ? 1 : 0);
            rg_rt_mem_rd_t          <= next_rt_rd_t;
            rg_rt_mem_rd_b          <= next_rt_rd_b;
            rg_rt_mem_rep_idx       <= next_rt_rep_idx;
        end
    endrule

    // ------------------------------------------------------------------------
    // Interface Methods
    // ------------------------------------------------------------------------
    method Bool can_accept_token();
        PMUModeConfig c = rg_cfg;
        if (!c.active || rg_rt_use_mem_stage || c.shuffle_enabled || c.passthrough)
            return False;
        else if (rg_par_active)
            return !rg_pr_reading && !rg_par_wait_mat_retire && (rg_la_cnt == 0) && !isValid(rg_self_token);
        else
            return (rg_la_cnt < 64);
    endmethod

    method Action accept_token(PMUTokenDescBits tok_bits);
        w_accept_tok.wset(tok_bits);
    endmethod

    method Action accept_token_end();
        pw_accept_end.send();
    endmethod

    method Action notify_passthrough_head(PageHandle head_page, QSlotTicket head_qslot);
        w_notify_pt_head.wset(tuple2(head_page, head_qslot));
    endmethod

    method Action notify_stream_end_loc(Maybe#(PageSlotId) final_slot);
        w_notify_end_loc.wset(final_slot);
    endmethod

    method Action push_rt2d_batch(Bit#(SizeOf#(RT2DBatchDesc)) batch_bits);
        w_push_batch.wset(unpack(batch_bits));
    endmethod

    method Bool has_active_read();
        PMUModeConfig c = rg_cfg;
        return c.active && (rg_rt_use_mem_stage
            ? (rg_rtb_cnt != 0)
            : (c.shuffle_enabled
                ? (rg_shuf_draining && rg_shuf_reading)
                : (rg_par_active ? rg_pr_reading : rg_seq_active)));
    endmethod

    method Bit#(8) lookup_head_idx() = currentHeadIdx();

    method Maybe#(ReadIssuePlanBits) peek_issue(Bool payload_ready, NextKind nk,
                                                Maybe#(PageHandle) next_page,
                                                QSlotTicket next_qslot,
                                                PageSlotId head_slot,
                                                QSlotTicket head_qslot);
        case (computeIssue(payload_ready, nk, next_page, next_qslot, head_slot, head_qslot)) matches
            tagged Valid .p: return tagged Valid pack(p);
            tagged Invalid:  return tagged Invalid;
        endcase
    endmethod

    method Action commit_issue(NextKind nk, Maybe#(PageHandle) next_page,
                               QSlotTicket next_qslot, PageSlotId head_slot,
                               QSlotTicket head_qslot);
        w_commit.wset(tuple5(nk, next_page, next_qslot, head_slot, head_qslot));
    endmethod

    method Action on_retire(ModeRetireEntryBits retired_bits);
        w_retire.wset(unpack(retired_bits));
    endmethod

    method Maybe#(PMUTokenDescBits) pending_self_token();
        case (rg_self_token) matches
            tagged Valid .td: return tagged Valid pack(td);
            tagged Invalid:   return tagged Invalid;
        endcase
    endmethod

    method Action ack_self_token();
        pw_ack_self_tok.send();
    endmethod

    method Action reconfigure(PMUModeCfgBits cfg_bits);
        w_reconfig.wset(unpack(cfg_bits));
    endmethod

endmodule

endpackage
