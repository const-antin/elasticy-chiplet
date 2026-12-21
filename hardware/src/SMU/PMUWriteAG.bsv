package PMUWriteAG;

// ============================================================================
// mkWriteAG -- Synthesized Ingest Pattern, Coordinate & Stop-Token Generator
// (Module 2 of the 9-Module Modular PMU; implements PMUModularIfcs::WriteAGIfc)
//
// Secret hidden by this module (Parnas): all ingest mode algebra over
// self-describing PageSlotId { PageHandle page; FrameOffset offset }:
//   - Linked Bufferize & Release-on-EndToken (rank == maxBound)
//   - Passthrough (natural stop tokens, continuous chain, 0 token emissions)
//   - SmallPool (rank=1, ar=2 frame-0 register fold via WRITE_SMALL_FOLD +
//     ALLOC_PIN_LOCAL)
//   - Resident / Off-Chip / Remote Accumulation (fill, singleton, RMW update,
//     drain, Tag_EndToken force-drain, and Parallel par_accum across m > 2)
//   - 256-Head Parallel L2B / B2L head capture & matrix backpressure
//   - 128-Bucket Shuffle (multi-hot fanout, mask==0 drop, pcIsChunkTerm fix)
//   - 2D RetileTranspose memory-staged ring addressing & Accum2D RMW_MERGE_ROWS
//
// Schedule: all value methods read ConfigReg / RegFile.sub; all Action methods
// signal one canonical sink rule canon_write_ag (1.00 write fan-in, 100% CF!).
// Pure ASCII comments only (macOS bsc -cpp cleanliness).
// ============================================================================

import Vector::*;
import RegFile::*;
import ConfigReg::*;
import Parameters::*;
import Types::*;
import PMUTypes::*;
import PMUTokenDescriptor::*;
import Configs::*;
import PMUModularIfcs::*;
import PMUPatternCore::*;

typedef Bit#(TMul#(TILE_SIZE, SizeOf#(Scalar))) WagRowVec;
typedef Vector#(TILE_SIZE, WagRowVec)           WagTileRows;

function PageSlotId wagRtVaddrToSlot(UInt#(14) vaddr);
    UInt#(11) vpg = unpack(pack(vaddr)[13:3]);
    FrameOffset off = pack(vaddr)[2:0];
    return PageSlotId { page: VPReference { x: 0, y: 0, vp: vpg }, offset: off };
endfunction

function PageHandle wagRtBaseToHandle(UInt#(14) base_vaddr, UInt#(12) n_tok12);
    UInt#(11) vpg = unpack(pack(base_vaddr)[13:3]);
    Bit#(PMU_COORD_SZ) sub_x = zeroExtend(pack(base_vaddr)[2:0]);
    Bit#(PMU_COORD_SZ) hi_y  = resize(pack(n_tok12)[11:5]);
    return VPReference { x: unpack(sub_x), y: unpack(hi_y), vp: vpg };
endfunction

// Packs rows 0..min(g_in, g_out)-1 for Accum2D strip 0, or replicates rows
// 0..valid_merge-1 into dst_row..dst_row+valid_merge-1 for RMW_MERGE_ROWS.
(* noinline *)
function Tile wagPrepareAccum2DTile(Tile in_tile, UInt#(5) g_in, UInt#(5) g_out,
                                    Bool is_rmw, UInt#(5) row_off);
    WagTileRows in_rows = unpack(in_tile);
    WagTileRows out_rows = replicate(0);
    Integer ts = valueOf(TILE_SIZE);
    if (!is_rmw) begin
        for (Integer k = 0; k < ts; k = k + 1) begin
            UInt#(5) ku = fromInteger(k);
            if (ku < g_in && ku < g_out)
                out_rows[k] = in_rows[k];
        end
    end else begin
        for (Integer k = 0; k < ts; k = k + 1) begin
            UInt#(5) ku = fromInteger(k);
            if (ku < g_in && ku < g_out)
                out_rows[k] = in_rows[k];
        end
        for (Integer d = 0; d < ts; d = d + 1) begin
            UInt#(5) du = fromInteger(d);
            if (du >= row_off && du < g_out && (du - row_off) < g_in)
                out_rows[d] = in_rows[du - row_off];
        end
    end
    return pack(out_rows);
endfunction

function UInt#(5) wagSplit2DSlices(UInt#(5) g_in, UInt#(5) g_out);
    UInt#(5) cnt = 0;
    for (Integer i = 0; i < valueOf(TILE_SIZE); i = i + 1) begin
        UInt#(10) prod = fromInteger(i) * zeroExtend(g_out);
        if (prod < zeroExtend(g_in)) cnt = cnt + 1;
    end
    return (cnt == 0) ? 1 : cnt;
endfunction

(* synthesize *)
module mkWriteAG(WriteAGIfc);

    // ------------------------------------------------------------------------
    // Mode Configuration & Pre-Decoded Predicates
    // ------------------------------------------------------------------------
    Reg#(PMUModeConfig) rg_cfg <- mkConfigReg(unpack(0));
    Reg#(Bool)          rg_par_active        <- mkConfigReg(False);
    Reg#(Bool)          rg_par_l2b           <- mkConfigReg(True);
    Reg#(UInt#(16))     rg_par_m             <- mkConfigReg(1);
    Reg#(UInt#(16))     rg_par_heads_per_mg  <- mkConfigReg(1);
    Reg#(Bool)          rg_small_collapses   <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_use_mem_stage  <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_is_accum2d     <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_is_split2d     <- mkConfigReg(False);
    Reg#(Bool)          rg_rt_is_unblock     <- mkConfigReg(False);
    Reg#(UInt#(5))      rg_rt_split2d_slices <- mkConfigReg(1);

    // ------------------------------------------------------------------------
    // Stream, Chunk, Release-on-ET & SmallPool State
    // ------------------------------------------------------------------------
    Reg#(Bool)               rg_data_stream_closed <- mkConfigReg(False);
    Reg#(Bool)               rg_release_closed     <- mkConfigReg(False);
    Reg#(Maybe#(PageHandle)) rg_chunk_head         <- mkConfigReg(tagged Invalid);
    Reg#(StopToken)          rg_last_store_st      <- mkConfigReg(0);
    Reg#(TileSt)             rg_last_store_tst     <- mkConfigReg(0);

    Reg#(UInt#(16))          rg_small_store_idx    <- mkConfigReg(0);
    Reg#(Tile)               rg_small_sum          <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // Accumulator & 256-Head Parallel Ingest State
    // ------------------------------------------------------------------------
    RegFile#(Bit#(8), PageSlotId) wag_row_head_rf  <- mkRegFileFull;
    Reg#(Bool)       rg_accum_filled         <- mkConfigReg(False);
    Reg#(Bool)       rg_accum_dirty          <- mkConfigReg(False);
    Reg#(Bool)       rg_accum_reducing       <- mkConfigReg(False);
    Reg#(PageHandle) rg_accum_head           <- mkConfigReg(unpack(0));
    Reg#(PageSlotId) rg_accum_cursor         <- mkConfigReg(unpack(0));
    Reg#(PageSlotId) rg_accum_tail           <- mkConfigReg(unpack(0));
    Reg#(Bit#(8))    rg_accum_head_idx       <- mkConfigReg(0);
    Reg#(Bit#(8))    rg_accum_first_head_idx <- mkConfigReg(0);

    Reg#(UInt#(16))  rg_all_row_head_count   <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_par_head_in_mgroup   <- mkConfigReg(0);
    Reg#(UInt#(16))  rg_parallel_mgroup_idx  <- mkConfigReg(0);
    Reg#(Bool)       rg_par_matrix_buffered  <- mkConfigReg(False);

    // ------------------------------------------------------------------------
    // 128-Bucket Shuffle Ingest State
    // ------------------------------------------------------------------------
    RegFile#(Bit#(7), PageSlotId) shuf_tail_rf <- mkRegFileFull;
    Reg#(Bool)      rg_shuffle_mask_present  <- mkConfigReg(False);
    Reg#(Bool)      rg_shuffle_group_open    <- mkConfigReg(False);
    Reg#(StopToken) rg_shuffle_index_st      <- mkConfigReg(0);
    Reg#(Bit#(128)) rg_shuffle_mask          <- mkConfigReg(0);
    Reg#(Bit#(128)) rg_shuffle_remaining     <- mkConfigReg(0);
    Reg#(Bit#(128)) rg_shuffle_valid         <- mkConfigReg(0);
    Reg#(Bit#(128)) rg_shuffle_new_seg_mask  <- mkConfigReg(0);
    Reg#(Bool)      rg_shuffle_logical_start <- mkConfigReg(True);

    // ------------------------------------------------------------------------
    // 2D RetileTranspose Virtual Ring State
    // ------------------------------------------------------------------------
    Reg#(UInt#(14)) rg_rt_wr_base    <- mkConfigReg(0);
    Reg#(UInt#(12)) rg_rt_cur_tokens <- mkConfigReg(0);
    Reg#(UInt#(12)) rg_rt_cur_hidden <- mkConfigReg(1);
    Reg#(UInt#(12)) rg_rt_wr_t       <- mkConfigReg(0);
    Reg#(UInt#(12)) rg_rt_wr_b       <- mkConfigReg(0);
    Reg#(UInt#(15)) rg_rt_wr_idx     <- mkConfigReg(0);

    // ------------------------------------------------------------------------
    // Canonical Action Wires (Single Writer Rule -> Fan-In = 1.00)
    // ------------------------------------------------------------------------
    RWire#(PMUModeConfig) w_reconfig <- mkRWire;
    RWire#(Tuple2#(Bit#(128), StopToken)) w_accept_mask <- mkRWire;
    RWire#(Tuple3#(ChannelMessageBits, PageSlotId, Maybe#(PageSlotId))) w_commit <- mkRWire;

    GlobalPortID gid0 = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    function PMUTokenDescriptor mkRefToken(PageHandle h, StopToken st, TileSt tst);
        Ref_Inner ref_bits = zeroExtend(pack(h));
        return PMUTokenDescriptor {
            payload: tagged Reference tuple2(ref_bits, True),
            stop: st,
            tile_stop: tst,
            id: gid0
        };
    endfunction

    function PMUTokenDescriptor mkParRefToken(PageHandle h, StopToken st, TileSt tst,
                                              Bool has_mat_st, StopToken mat_head_st);
        Ref_Inner ref_bits = zeroExtend(pack(h));
        if (has_mat_st) begin
            Bit#(1) b_one = 1;
            Bit#(5) tag5 = { b_one, pack(mat_head_st) };
            ref_bits[60:56] = tag5;
        end
        return PMUTokenDescriptor {
            payload: tagged Reference tuple2(ref_bits, True),
            stop: st,
            tile_stop: tst,
            id: gid0
        };
    endfunction

    // ------------------------------------------------------------------------
    // Pure Combinational Plan Builder (shared by peek_step & commit_step)
    // ------------------------------------------------------------------------
    function WritePlan computePlan(ChannelMessage cm, Bool has_open_head);
        PMUModeConfig c = rg_cfg;
        WritePlan plan = WritePlan {
            kind: WRITE_CLOSE_END,
            stamped_tile: unpack(0),
            alloc_policy: c.small_enabled ? ALLOC_PIN_LOCAL
                                          : (isValid(c.rt_cfg) ? ALLOC_LOCAL_PLUS_OC : ALLOC_ELASTIC_3TIER),
            rmw_op: rmwOverwrite(),
            explicit_slot: tagged Invalid,
            close_chunk: False,
            seal_partial_page: False,
            emit_token: False,
            token_desc: mkRefToken(unpack(0), 0, 0),
            record_row_head: False,
            row_or_bucket_idx: 0,
            switch_bucket: False,
            next_bucket_idx: 0,
            push_rt2d_batch: False,
            rt2d_batch: unpack(0)
        };

        // 1. 2D Memory-Staged RetileTranspose
        if (rg_rt_use_mem_stage) begin
            RetileTransposeConfig rt = fromMaybe(unpack(0), c.rt_cfg);
            UInt#(5) blk = (rt.block_tiles == 0 || rt.block_tiles > fromInteger(valueOf(TILE_SIZE)))
                             ? fromInteger(valueOf(TILE_SIZE)) : rt.block_tiles;
            if (cm.body matches tagged Tag_Data {.d, .st, .lt} &&& d matches tagged Tag_Tile .in_tile) begin
                if (rg_rt_is_accum2d) begin
                    UInt#(5) g_in  = (rt.in_granularity == 0) ? 1 : rt.in_granularity;
                    UInt#(5) g_out = (rt.out_granularity == 0) ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
                    UInt#(14) vaddr = rg_rt_wr_base + zeroExtend(rg_rt_wr_t);
                    Bool inner_last = (st >= 2);
                    StopToken out_2d_st = (rt.rank == 3)
                        ? ((st >= 3) ? (st - 1) : 0)
                        : ((st >= rt.rank) ? (st - 1) : ((st >= rt.rank - 1) ? st : 0));
                    plan.alloc_policy  = ALLOC_LOCAL_PLUS_OC;
                    plan.explicit_slot = tagged Valid wagRtVaddrToSlot(vaddr);
                    if (rg_rt_wr_b == 0) begin
                        Bool batch_last = inner_last && ((g_in >= g_out) || (st >= rt.rank));
                        Tile packed_t = wagPrepareAccum2DTile(in_tile, g_in, g_out, False, 0);
                        plan.kind         = WRITE_APPEND_TILE;
                        plan.rmw_op       = rmwOverwrite();
                        plan.stamped_tile = PMUTaggedTile {
                            t: packed_t, st: batch_last ? out_2d_st : 0, t_st: batch_last ? lt : 0, et: 0
                        };
                        if (batch_last) begin
                            UInt#(16) entries = zeroExtend(rg_rt_wr_t) + 1;
                            plan.push_rt2d_batch = True;
                            plan.rt2d_batch = RT2DBatchDesc {
                                base_page: wagRtBaseToHandle(rg_rt_wr_base, rg_rt_wr_t + 1),
                                n_tok: truncate(rg_rt_wr_t + 1),
                                b_cnt: 1,
                                entries: entries,
                                batch_st: out_2d_st,
                                batch_tst: lt
                            };
                        end
                    end else begin
                        UInt#(5) row_off = truncate(rg_rt_wr_b) * g_in;
                        UInt#(6) next_rows = zeroExtend(row_off) + zeroExtend(g_in);
                        Bool batch_last = inner_last && ((next_rows >= zeroExtend(g_out)) || (st >= rt.rank));
                        UInt#(5) valid_merge = (row_off >= g_out) ? 1 : min(g_in, g_out - row_off);
                        Tile splice_t = wagPrepareAccum2DTile(in_tile, g_in, g_out, True, row_off);
                        plan.kind   = WRITE_ACCUM_RMW;
                        plan.rmw_op = VTMRmwOp {
                            kind: RMW_MERGE_ROWS,
                            dtype: PMU_DTYPE_BF16,
                            dst_row: truncate(row_off),
                            num_rows_m1: truncate(valid_merge - 1)
                        };
                        plan.stamped_tile = PMUTaggedTile {
                            t: splice_t, st: batch_last ? out_2d_st : 0, t_st: batch_last ? lt : 0, et: 0
                        };
                        if (batch_last) begin
                            UInt#(16) entries = zeroExtend(rg_rt_cur_tokens);
                            plan.push_rt2d_batch = True;
                            plan.rt2d_batch = RT2DBatchDesc {
                                base_page: wagRtBaseToHandle(rg_rt_wr_base, rg_rt_cur_tokens),
                                n_tok: truncate(rg_rt_cur_tokens),
                                b_cnt: 1,
                                entries: entries,
                                batch_st: out_2d_st,
                                batch_tst: lt
                            };
                        end
                    end
                end else begin
                    UInt#(5) g_in = (rt.in_granularity == 0) ? fromInteger(valueOf(TILE_SIZE)) : rt.in_granularity;
                    UInt#(14) vaddr = rg_rt_wr_base + truncate(rg_rt_wr_idx);
                    Bool inner_last = (st >= 1);
                    Bool batch_last = (rg_rt_is_unblock || rg_rt_is_split2d)
                        ? (inner_last && (rg_rt_is_split2d || (st >= rt.rank)))
                        : (inner_last && ((rg_rt_wr_t + 1 == zeroExtend(blk)) || (st >= rt.rank)));
                    plan.kind          = WRITE_APPEND_TILE;
                    plan.alloc_policy  = ALLOC_LOCAL_PLUS_OC;
                    plan.rmw_op        = rmwOverwrite();
                    plan.explicit_slot = tagged Valid wagRtVaddrToSlot(vaddr);
                    plan.stamped_tile  = PMUTaggedTile { t: in_tile, st: st, t_st: lt, et: 0 };
                    if (batch_last) begin
                        UInt#(16) entries = zeroExtend(rg_rt_wr_idx) + 1;
                        UInt#(12) n_tok12 = rg_rt_is_unblock
                            ? ((rg_rt_wr_b == 0) ? (rg_rt_wr_t + 1) : rg_rt_cur_tokens)
                            : (rg_rt_wr_t + 1);
                        UInt#(5) n_tok_b = truncate(n_tok12);
                        UInt#(12) b_cnt_b = rg_rt_is_unblock
                            ? (rg_rt_wr_b + 1)
                            : (rg_rt_is_split2d
                                ? zeroExtend(rg_rt_split2d_slices)
                                : ((rg_rt_wr_t == 0) ? (rg_rt_wr_b + 1) : rg_rt_cur_hidden));
                        plan.push_rt2d_batch = True;
                        plan.rt2d_batch = RT2DBatchDesc {
                            base_page: wagRtBaseToHandle(rg_rt_wr_base, n_tok12),
                            n_tok: n_tok_b,
                            b_cnt: b_cnt_b,
                            entries: entries,
                            batch_st: st,
                            batch_tst: lt
                        };
                    end
                end
            end else begin
                // Tag_EndToken in 2D RetileTranspose (incl. Phase 15 ragged partial batch flush)
                plan.kind = WRITE_CLOSE_END;
                if (rg_rt_wr_t > 0 || rg_rt_wr_b > 0) begin
                    UInt#(5) g_in_end = (rt.in_granularity == 0) ? fromInteger(valueOf(TILE_SIZE)) : rt.in_granularity;
                    UInt#(12) n_tok12_end = 0;
                    UInt#(12) b_cnt_end = 1;
                    UInt#(16) entries   = 0;
                    if (rg_rt_is_accum2d) begin
                        UInt#(12) tok12 = (rg_rt_wr_b > 0) ? rg_rt_cur_tokens : rg_rt_wr_t;
                        n_tok12_end = tok12;
                        b_cnt_end   = 1;
                        entries     = zeroExtend(tok12);
                    end else if (rg_rt_is_unblock) begin
                        entries     = zeroExtend(rg_rt_wr_idx);
                        n_tok12_end = (rg_rt_wr_b == 0) ? rg_rt_wr_t : rg_rt_cur_tokens;
                        b_cnt_end   = rg_rt_wr_b + (rg_rt_wr_t > 0 ? 1 : 0);
                    end else begin
                        entries     = zeroExtend(rg_rt_wr_idx);
                        b_cnt_end   = rg_rt_is_split2d
                            ? zeroExtend(rg_rt_split2d_slices)
                            : ((rg_rt_wr_t == 0 && rg_rt_wr_b > 0) ? rg_rt_wr_b : rg_rt_cur_hidden);
                        n_tok12_end = rg_rt_wr_t + (rg_rt_wr_b > 0 ? 1 : 0);
                    end
                    plan.push_rt2d_batch = True;
                    plan.rt2d_batch = RT2DBatchDesc {
                        base_page: wagRtBaseToHandle(rg_rt_wr_base, n_tok12_end),
                        n_tok: truncate(n_tok12_end),
                        b_cnt: b_cnt_end,
                        entries: entries,
                        batch_st: 0,
                        batch_tst: 0
                    };
                end
            end
        end

        // 2. 128-Bucket Shuffle Mode
        else if (c.shuffle_enabled) begin
            if (cm.body matches tagged Tag_Data {.d, .st_val, .t_st_val} &&& d matches tagged Tag_Tile .tile) begin
                if (rg_shuffle_mask == 0) begin
                    plan.kind = WRITE_DROP_TILE;
                    if (st_val >= c.rank) begin
                        plan.push_rt2d_batch = True;
                        plan.rt2d_batch = RT2DBatchDesc {
                            base_page: unpack(0),
                            n_tok: 4, // bit2 = region_close, bit0 = has_tile(0)
                            b_cnt: 0,
                            entries: 0,
                            batch_st: st_val,
                            batch_tst: t_st_val
                        };
                    end
                end else begin
                    UInt#(7) b = fromMaybe(0, pcFirstBit128(rg_shuffle_remaining));
                    Bit#(7)  b7 = pack(b);
                    Bit#(128) one128 = 1;
                    Bit#(128) rem_after = rg_shuffle_remaining & ~(one128 << b7);
                    Bool is_new_bucket = (rg_shuffle_valid[b7] == 0);
                    PageSlotId prev_tail = shuf_tail_rf.sub(b7);
                    Bool need_fresh = is_new_bucket || (rg_shuffle_new_seg_mask[b7] == 1) || (prev_tail.offset == 7);
                    Bool seg_term = (st_val >= c.rank - 1);
                    Bool region_close = (rem_after == 0) && (st_val >= c.rank);

                    plan.kind              = WRITE_APPEND_TILE;
                    plan.alloc_policy      = ALLOC_ELASTIC_3TIER;
                    plan.explicit_slot     = need_fresh ? tagged Invalid
                                                        : tagged Valid PageSlotId { page: prev_tail.page, offset: prev_tail.offset + 1 };
                    plan.stamped_tile      = PMUTaggedTile {
                        t: tile,
                        st: min(st_val, c.rank - 1),
                        t_st: min(t_st_val, c.shuffle_logical_rank - 1),
                        et: 0
                    };
                    plan.close_chunk       = seg_term;
                    plan.seal_partial_page = seg_term;
                    plan.record_row_head   = is_new_bucket;
                    plan.row_or_bucket_idx = zeroExtend(b7);
                    plan.switch_bucket     = (rem_after != 0);
                    plan.next_bucket_idx   = pack(fromMaybe(0, pcFirstBit128(rem_after)));
                    plan.push_rt2d_batch   = True;
                    Bit#(2) z2 = 0;
                    Bit#(1) o1 = 1;
                    plan.rt2d_batch        = RT2DBatchDesc {
                        base_page: unpack(0),
                        n_tok: unpack({ z2, pack(region_close), pack(rg_shuffle_logical_start), o1 }),
                        b_cnt: zeroExtend(b),
                        entries: 0,
                        batch_st: st_val,
                        batch_tst: t_st_val
                    };
                end
            end else begin
                plan.kind = WRITE_CLOSE_END;
            end
        end

        // 3. Core Modes: Bufferize / Release-on-ET / Passthrough / SmallPool / Accum / Parallel
        else begin
            Bool accum_active = isValid(c.accum_rank);
            StopToken ar      = fromMaybe(0, c.accum_rank);
            Bool par_accum    = accum_active && rg_par_active;
            StopToken par_eff = rg_par_l2b ? 1 : 2;

            if (cm.body matches tagged Tag_Data {.d, .st_val, .t_st_val} &&& d matches tagged Tag_Tile .tile) begin
                // 3a. In-place Accumulator RMW or Drain pass (rg_accum_filled == True)
                if (accum_active && rg_accum_filled) begin
                    StopToken thresh = rg_par_active ? ar : pcNpDrain(ar);
                    if (st_val < thresh) begin
                        plan.kind          = WRITE_ACCUM_RMW;
                        plan.explicit_slot = tagged Valid rg_accum_cursor;
                        plan.rmw_op        = VTMRmwOp {
                            kind: RMW_ADD_UPDATE, dtype: c.accum_dtype, dst_row: 0, num_rows_m1: 0
                        };
                        plan.stamped_tile  = PMUTaggedTile { t: tile, st: st_val, t_st: t_st_val, et: 0 };
                    end else begin
                        StopToken saved_st  = (!rg_par_active && st_val < pcNpDrain(ar)) ? (pcNpDrain(ar) + 1) : st_val;
                        StopToken np_emit   = (saved_st >= 1) ? (saved_st - 1) : 0;
                        TileSt drain_tst    = c.accum_reduces_t_st ? pcSatSubTileSt(t_st_val, 1) : t_st_val;
                        plan.kind           = WRITE_ACCUM_DRAIN;
                        plan.explicit_slot  = tagged Valid rg_accum_cursor;
                        plan.rmw_op         = VTMRmwOp {
                            kind: rg_par_active ? RMW_ADD_RETILE_DRAIN : RMW_ADD_DRAIN,
                            dtype: c.accum_dtype,
                            dst_row: 0,
                            num_rows_m1: 0
                        };
                        plan.stamped_tile   = PMUTaggedTile {
                            t: tile, st: np_emit, t_st: drain_tst, et: 0
                        };
                        if (rg_par_active) begin
                            if (rg_par_matrix_buffered) begin
                                StopToken mat_hst = (np_emit >= par_eff) ? (np_emit - par_eff) : 0;
                                plan.emit_token = True;
                                plan.token_desc = mkParRefToken(wag_row_head_rf.sub(0).page, 0, 0, True, mat_hst);
                            end
                        end else begin
                            plan.emit_token = True;
                            plan.token_desc = mkRefToken(rg_accum_head, np_emit, drain_tst);
                        end
                    end
                end

                // 3b. SmallPool Ingest (when small_enabled and not in RMW pass)
                else if (c.small_enabled) begin
                    Bool last = (rg_small_store_idx + 1 >= c.small_length);
                    StopEval se = processStopToken(st_val, c.rank);
                    Bool collapse = rg_small_collapses;
                    Bool fill     = accum_active && !collapse;
                    Tile val_t = (collapse && rg_small_store_idx != 0) ? add_tile(rg_small_sum, tile) : tile;
                    StopToken stored_st = collapse ? (last ? ((st_val >= 1) ? (st_val - 1) : 0) : se.new_st)
                                                   : (fill ? st_val : se.new_st);
                    TileSt stored_tst = (collapse && c.accum_reduces_t_st) ? pcSatSubTileSt(t_st_val, 1) : t_st_val;
                    plan.alloc_policy = ALLOC_PIN_LOCAL;
                    plan.stamped_tile = PMUTaggedTile { t: val_t, st: stored_st, t_st: stored_tst, et: 0 };
                    if (collapse && !last) begin
                        plan.kind = WRITE_SMALL_FOLD;
                    end else begin
                        plan.kind        = WRITE_APPEND_TILE;
                        plan.close_chunk = last;
                        if (last && !fill) begin
                            plan.emit_token = True;
                            plan.token_desc = mkRefToken(fromMaybe(unpack(0), rg_chunk_head), stored_st, stored_tst);
                        end
                    end
                end

                // 3c. General Linked Store / Passthrough / Parallel / Accum Fill / Singleton
                else begin
                    Bool eff_rel_closed = False;
                    PcStoreControl ctl = pcStoreControl(
                        st_val, c.accum_rank, rg_accum_filled,
                        rg_par_active, rg_par_l2b,
                        c.rank, c.release_on_et, eff_rel_closed,
                        c.passthrough, False
                    );
                    Bool singleton = ctl.singleton_accum_term;
                    TileSt store_tst = (singleton && c.accum_reduces_t_st)
                                         ? pcSatSubTileSt(t_st_val, 1) : t_st_val;
                    StopToken tile_st = c.passthrough ? ctl.store_st : ctl.stop.new_st;
                    if (singleton && !rg_par_active)
                        tile_st = (st_val >= 1) ? (st_val - 1) : 0;

                    plan.kind              = WRITE_APPEND_TILE;
                    plan.alloc_policy      = isValid(c.rt_cfg) ? ALLOC_LOCAL_PLUS_OC : ALLOC_ELASTIC_3TIER;
                    plan.stamped_tile      = PMUTaggedTile { t: tile, st: tile_st, t_st: store_tst, et: 0 };
                    plan.close_chunk       = ctl.emit_now;
                    plan.seal_partial_page = ctl.emit_now && !c.passthrough;

                    if (ctl.emit_now && !ctl.is_accum_fill) begin
                        PageHandle h_cand = fromMaybe(unpack(0), rg_chunk_head);
                        if (rg_par_active) begin
                            plan.record_row_head   = True;
                            plan.row_or_bucket_idx = truncate(pack(rg_all_row_head_count));
                            plan.token_desc        = mkRefToken(h_cand, 0, 0);
                            Bool mg_done  = (rg_par_head_in_mgroup + 1 >= rg_par_heads_per_mg);
                            Bool mat_done = mg_done && (rg_parallel_mgroup_idx + 1 >= rg_par_m);
                            if (mg_done && !par_accum) begin
                                plan.emit_token = True;
                                plan.token_desc = mkParRefToken(
                                    h_cand, ctl.stop.new_st, store_tst,
                                    mat_done, ctl.stop.new_st
                                );
                            end else if (mat_done && par_accum && singleton) begin
                                StopToken red_st = (st_val >= 1) ? (st_val - 1) : 0;
                                StopToken mat_hst = (red_st >= par_eff) ? (red_st - par_eff) : 0;
                                PageHandle row0_pg = (rg_all_row_head_count == 0) ? h_cand : wag_row_head_rf.sub(0).page;
                                plan.emit_token = True;
                                plan.token_desc = mkParRefToken(row0_pg, 0, 0, True, mat_hst);
                            end
                        end else begin
                            StopToken emit_st = singleton ? tile_st : ctl.stop.new_st;
                            plan.emit_token = True;
                            plan.token_desc = mkRefToken(h_cand, emit_st, store_tst);
                        end
                    end
                end
            end else begin
                // 3d. Tag_EndToken on data_in
                Bool et_force_drain   = !c.passthrough && accum_active && rg_accum_filled && rg_accum_dirty;
                Bool et_release_close = c.release_on_et && !rg_release_closed && (has_open_head || isValid(rg_chunk_head));
                if (et_force_drain) begin
                    StopToken saved_st = rg_par_active ? ar : (pcNpDrain(ar) + 1);
                    StopToken np_emit  = (saved_st >= 1) ? (saved_st - 1) : 0;
                    TileSt drain_tst   = c.accum_reduces_t_st ? pcSatSubTileSt(rg_last_store_tst, 1) : rg_last_store_tst;
                    plan.kind          = WRITE_ACCUM_DRAIN;
                    plan.explicit_slot = tagged Valid rg_accum_tail;
                    plan.rmw_op        = VTMRmwOp {
                        kind: rg_par_active ? RMW_ADD_RETILE_FORCE : RMW_ADD_FORCE,
                        dtype: c.accum_dtype,
                        dst_row: 0,
                        num_rows_m1: 0
                    };
                    plan.stamped_tile  = PMUTaggedTile {
                        t: 0, st: np_emit, t_st: drain_tst, et: 1
                    };
                    if (rg_par_active) begin
                        if (rg_par_matrix_buffered) begin
                            StopToken mat_hst = (np_emit >= par_eff) ? (np_emit - par_eff) : 0;
                            plan.emit_token = True;
                            plan.token_desc = mkParRefToken(wag_row_head_rf.sub(0).page, 0, 0, True, mat_hst);
                        end
                    end else begin
                        plan.emit_token = True;
                        plan.token_desc = mkRefToken(rg_accum_head, np_emit, drain_tst);
                    end
                end else begin
                    plan.kind = WRITE_CLOSE_END;
                    if (et_release_close) begin
                        plan.close_chunk       = True;
                        plan.seal_partial_page = True;
                        plan.emit_token        = True;
                        plan.token_desc        = mkRefToken(
                            fromMaybe(unpack(0), rg_chunk_head), rg_last_store_st, rg_last_store_tst
                        );
                    end else if (c.passthrough && (has_open_head || isValid(rg_chunk_head))) begin
                        plan.close_chunk       = True;
                        plan.seal_partial_page = True;
                    end
                end
            end
        end

        return plan;
    endfunction

    // ------------------------------------------------------------------------
    // Single Canonical State-Update Rule (Write Fan-In = 1.00 across mkWriteAG)
    // ------------------------------------------------------------------------
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_write_ag (isValid(w_reconfig.wget) || isValid(w_accept_mask.wget) || isValid(w_commit.wget));
        if (w_reconfig.wget matches tagged Valid .nc) begin
            rg_cfg <= nc;
            Bool p_act = isValid(nc.parallel_cfg);
            ParallelConfig pcfg = fromMaybe(unpack(0), nc.parallel_cfg);
            Bool p_l2b = (pcfg.mode == Linear_To_Blocked);
            rg_par_active       <= p_act;
            rg_par_l2b          <= p_l2b;
            rg_par_m            <= p_act ? pcfg.m : 1;
            rg_par_heads_per_mg <= p_act ? (p_l2b ? pcfg.rows_per_mgroup : pcfg.n) : 1;
            rg_small_collapses  <= isValid(nc.accum_rank) && (pcNpDrain(fromMaybe(0, nc.accum_rank)) <= 1);

            Bool rt_mem = False;
            Bool rt_a2d = False;
            Bool rt_s2d = False;
            Bool rt_unb = False;
            UInt#(5) rt_s2d_slices = 1;
            if (nc.rt_cfg matches tagged Valid .rt) begin
                Bool is_blk = (rt.mode == Retile_Reblock || rt.mode == Retile_Unblock);
                rt_a2d = (rt.mode == Retile_AccumRows && rt.rank >= 3);
                rt_s2d = (rt.mode == Retile_SplitRows && rt.rank == 0);
                rt_unb = (rt.mode == Retile_Unblock);
                rt_mem = (is_blk && rt.rank >= 2) || rt_a2d || rt_s2d;
                UInt#(5) s_gin  = (rt.in_granularity == 0) ? fromInteger(valueOf(TILE_SIZE)) : rt.in_granularity;
                UInt#(5) s_gout = (rt.out_granularity == 0) ? 1 : rt.out_granularity;
                rt_s2d_slices = wagSplit2DSlices(s_gin, s_gout);
            end
            rg_rt_use_mem_stage  <= rt_mem;
            rg_rt_is_accum2d     <= rt_a2d;
            rg_rt_is_split2d     <= rt_s2d;
            rg_rt_is_unblock     <= rt_unb;
            rg_rt_split2d_slices <= rt_s2d_slices;

            rg_data_stream_closed    <= False;
            rg_release_closed        <= False;
            rg_chunk_head            <= tagged Invalid;
            rg_last_store_st         <= 0;
            rg_last_store_tst        <= 0;
            rg_small_store_idx       <= 0;
            rg_small_sum             <= 0;
            rg_accum_filled          <= False;
            rg_accum_dirty           <= False;
            rg_accum_reducing        <= False;
            rg_accum_head_idx        <= 0;
            rg_accum_first_head_idx  <= 0;
            rg_all_row_head_count    <= 0;
            rg_par_head_in_mgroup    <= 0;
            rg_parallel_mgroup_idx   <= 0;
            rg_par_matrix_buffered   <= False;
            rg_shuffle_mask_present  <= False;
            rg_shuffle_group_open    <= False;
            rg_shuffle_index_st      <= 0;
            rg_shuffle_mask          <= 0;
            rg_shuffle_remaining     <= 0;
            rg_shuffle_valid         <= 0;
            rg_shuffle_new_seg_mask  <= 0;
            rg_shuffle_logical_start <= True;
            rg_rt_wr_base            <= 0;
            rg_rt_cur_tokens         <= 0;
            rg_rt_cur_hidden         <= 1;
            rg_rt_wr_t               <= 0;
            rg_rt_wr_b               <= 0;
            rg_rt_wr_idx             <= 0;
        end else begin
            PMUModeConfig c = rg_cfg;

            // Shuffle mask acceptance OR non-shuffle Parallel matrix-retired release pulse
            if (w_accept_mask.wget matches tagged Valid {.lmask, .ist}) begin
                if (c.shuffle_enabled) begin
                    rg_shuffle_mask_present <= True;
                    rg_shuffle_group_open   <= True;
                    rg_shuffle_index_st     <= ist;
                    rg_shuffle_mask         <= lmask;
                    rg_shuffle_remaining    <= lmask;
                    rg_shuffle_new_seg_mask <= lmask;
                end else if (rg_par_active) begin
                    rg_par_matrix_buffered <= False;
                    rg_all_row_head_count  <= 0;
                    rg_par_head_in_mgroup  <= 0;
                    rg_parallel_mgroup_idx <= 0;
                end
                if (w_commit.wget matches tagged Valid {.cm_bits_m, .*, .*}) begin
                    ChannelMessage cm_m = unpack(cm_bits_m);
                    if (cm_m.body matches tagged Tag_EndToken) begin
                        rg_data_stream_closed <= True;
                        rg_chunk_head         <= tagged Invalid;
                        if (c.release_on_et && !rg_release_closed)
                            rg_release_closed <= True;
                    end
                end
            end else if (w_commit.wget matches tagged Valid {.cm_bits, .committed_slot, .next_accum_slot}) begin
                ChannelMessage cm = unpack(cm_bits);
                WritePlan plan = computePlan(cm, isValid(rg_chunk_head));

                // 1. 2D Memory-Staged RetileTranspose Commit
                if (rg_rt_use_mem_stage) begin
                    RetileTransposeConfig rt = fromMaybe(unpack(0), c.rt_cfg);
                    UInt#(5) blk = (rt.block_tiles == 0 || rt.block_tiles > fromInteger(valueOf(TILE_SIZE)))
                                     ? fromInteger(valueOf(TILE_SIZE)) : rt.block_tiles;
                    if (cm.body matches tagged Tag_Data {.d, .st, .*} &&& d matches tagged Tag_Tile .*) begin
                        if (rg_data_stream_closed) rg_data_stream_closed <= False;
                        if (rg_rt_is_accum2d) begin
                            UInt#(5) g_in  = (rt.in_granularity == 0) ? 1 : rt.in_granularity;
                            UInt#(5) g_out = (rt.out_granularity == 0) ? fromInteger(valueOf(TILE_SIZE)) : rt.out_granularity;
                            Bool inner_last = (st >= 2);
                            if (rg_rt_wr_b == 0) begin
                                Bool batch_last = inner_last && ((g_in >= g_out) || (st >= rt.rank));
                                if (inner_last) rg_rt_cur_tokens <= rg_rt_wr_t + 1;
                                if (batch_last) begin
                                    rg_rt_wr_base <= rg_rt_wr_base + zeroExtend(rg_rt_wr_t + 1);
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= 0; rg_rt_wr_idx <= 0;
                                end else if (inner_last) begin
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= 1;
                                end else begin
                                    rg_rt_wr_t <= rg_rt_wr_t + 1;
                                end
                            end else begin
                                UInt#(5) row_off = truncate(rg_rt_wr_b) * g_in;
                                UInt#(6) next_rows = zeroExtend(row_off) + zeroExtend(g_in);
                                Bool batch_last = inner_last && ((next_rows >= zeroExtend(g_out)) || (st >= rt.rank));
                                if (batch_last) begin
                                    rg_rt_wr_base <= rg_rt_wr_base + zeroExtend(rg_rt_cur_tokens);
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= 0; rg_rt_wr_idx <= 0;
                                end else if (inner_last) begin
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= rg_rt_wr_b + 1;
                                end else begin
                                    rg_rt_wr_t <= rg_rt_wr_t + 1;
                                end
                            end
                        end else begin
                            Bool inner_last = (st >= 1);
                            Bool batch_last = (rg_rt_is_unblock || rg_rt_is_split2d)
                                ? (inner_last && (rg_rt_is_split2d || (st >= rt.rank)))
                                : (inner_last && ((rg_rt_wr_t + 1 == zeroExtend(blk)) || (st >= rt.rank)));
                            if (rg_rt_is_unblock) begin
                                if (rg_rt_wr_b == 0 && inner_last) rg_rt_cur_tokens <= rg_rt_wr_t + 1;
                                if (batch_last) begin
                                    rg_rt_wr_base <= rg_rt_wr_base + truncate(rg_rt_wr_idx + 1);
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= 0; rg_rt_wr_idx <= 0;
                                end else if (inner_last) begin
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= rg_rt_wr_b + 1; rg_rt_wr_idx <= rg_rt_wr_idx + 1;
                                end else begin
                                    rg_rt_wr_t <= rg_rt_wr_t + 1; rg_rt_wr_idx <= rg_rt_wr_idx + 1;
                                end
                            end else begin
                                if (!rg_rt_is_split2d && rg_rt_wr_t == 0 && inner_last)
                                    rg_rt_cur_hidden <= rg_rt_wr_b + 1;
                                if (batch_last) begin
                                    rg_rt_wr_base <= rg_rt_wr_base + truncate(rg_rt_wr_idx + 1);
                                    rg_rt_wr_t <= 0; rg_rt_wr_b <= 0; rg_rt_wr_idx <= 0;
                                end else if (inner_last) begin
                                    rg_rt_wr_b <= 0; rg_rt_wr_t <= rg_rt_wr_t + 1; rg_rt_wr_idx <= rg_rt_wr_idx + 1;
                                end else begin
                                    if (rg_rt_is_split2d) rg_rt_wr_t <= rg_rt_wr_t + 1;
                                    else rg_rt_wr_b <= rg_rt_wr_b + 1;
                                    rg_rt_wr_idx <= rg_rt_wr_idx + 1;
                                end
                            end
                        end
                    end else begin
                        rg_data_stream_closed <= True;
                        if (plan.push_rt2d_batch) begin
                            rg_rt_wr_base <= rg_rt_wr_base + truncate(plan.rt2d_batch.entries);
                            rg_rt_wr_t <= 0; rg_rt_wr_b <= 0; rg_rt_wr_idx <= 0;
                        end
                    end
                end

                // 2. 128-Bucket Shuffle Commit
                else if (c.shuffle_enabled) begin
                    if (cm.body matches tagged Tag_Data {.d, .st_val, .*} &&& d matches tagged Tag_Tile .*) begin
                        if (rg_data_stream_closed) rg_data_stream_closed <= False;
                        if (rg_shuffle_mask == 0) begin
                            rg_shuffle_logical_start <= (st_val >= c.rank) || (st_val >= c.rank - c.shuffle_logical_rank);
                            if (st_val >= c.rank - 1)
                                rg_shuffle_mask_present <= False;
                            if (st_val >= c.rank) begin
                                rg_shuffle_valid      <= 0;
                                rg_shuffle_group_open <= False;
                            end
                        end else begin
                            UInt#(7) b = fromMaybe(0, pcFirstBit128(rg_shuffle_remaining));
                            Bit#(7)  b7 = pack(b);
                            Bit#(128) one128 = 1;
                            Bit#(128) bmask = one128 << b7;
                            Bit#(128) rem_after = rg_shuffle_remaining & ~bmask;
                            shuf_tail_rf.upd(b7, committed_slot);
                            rg_shuffle_new_seg_mask <= rg_shuffle_new_seg_mask & ~bmask;
                            if (rem_after == 0) begin
                                rg_shuffle_logical_start <= (st_val >= c.rank) || (st_val >= c.rank - c.shuffle_logical_rank);
                                if (st_val >= c.rank - 1) begin
                                    rg_shuffle_mask_present <= False;
                                    rg_shuffle_mask         <= 0;
                                    rg_shuffle_remaining    <= 0;
                                end else begin
                                    rg_shuffle_remaining    <= rg_shuffle_mask;
                                end
                                if (st_val >= c.rank) begin
                                    rg_shuffle_valid      <= 0;
                                    rg_shuffle_group_open <= False;
                                end else begin
                                    rg_shuffle_valid <= rg_shuffle_valid | bmask;
                                end
                            end else begin
                                rg_shuffle_valid     <= rg_shuffle_valid | bmask;
                                rg_shuffle_remaining <= rem_after;
                            end
                        end
                    end else begin
                        rg_data_stream_closed <= True;
                    end
                end

                // 3. Core Modes Commit
                else begin
                    Bool accum_active = isValid(c.accum_rank);
                    StopToken ar      = fromMaybe(0, c.accum_rank);
                    Bool par_accum    = accum_active && rg_par_active;

                    if (cm.body matches tagged Tag_Data {.d, .st_val, .t_st_val} &&& d matches tagged Tag_Tile .*) begin
                        Bool eff_rel_closed = False;
                        if (rg_data_stream_closed)
                            rg_data_stream_closed <= False;

                        if (plan.kind == WRITE_ACCUM_RMW) begin
                            rg_release_closed <= eff_rel_closed;
                            StopToken eff_rank = rg_par_active ? (rg_par_l2b ? 1 : 2) : pcNpSub(ar);
                            StopEval se = processStopToken(st_val, eff_rank);
                            Bool rewind_piece = rg_par_active ? (st_val >= ar - 1) : se.emit;
                            if (rewind_piece) begin
                                rg_accum_cursor <= PageSlotId { page: rg_accum_head, offset: 0 };
                                if (rg_par_active)
                                    rg_accum_head_idx <= rg_accum_first_head_idx;
                            end else if (rg_par_active && se.emit) begin
                                Bit#(8) nh = rg_accum_head_idx + 1;
                                rg_accum_cursor   <= wag_row_head_rf.sub(nh);
                                rg_accum_head_idx <= nh;
                            end else begin
                                rg_accum_cursor <= fromMaybe(rg_accum_cursor, next_accum_slot);
                            end
                            rg_accum_dirty    <= True;
                            rg_last_store_tst <= t_st_val;
                        end else if (plan.kind == WRITE_ACCUM_DRAIN) begin
                            rg_release_closed       <= eff_rel_closed;
                            rg_accum_filled         <= False;
                            rg_accum_dirty          <= False;
                            rg_accum_reducing       <= False;
                            rg_accum_head_idx       <= 0;
                            rg_accum_first_head_idx <= 0;
                            rg_last_store_tst       <= t_st_val;
                        end else if (c.small_enabled) begin
                            rg_release_closed <= eff_rel_closed;
                            Bool last = (rg_small_store_idx + 1 >= c.small_length);
                            Bool collapse = rg_small_collapses;
                            Bool fill = accum_active && !collapse;
                            rg_small_sum       <= plan.stamped_tile.t;
                            rg_small_store_idx <= last ? 0 : (rg_small_store_idx + 1);
                            PageHandle h_eff   = fromMaybe(committed_slot.page, rg_chunk_head);
                            if (plan.kind == WRITE_APPEND_TILE) begin
                                rg_last_store_st  <= plan.stamped_tile.st;
                                rg_last_store_tst <= plan.stamped_tile.t_st;
                                if (last) begin
                                    rg_chunk_head <= tagged Invalid;
                                    if (fill) begin
                                        rg_accum_head   <= h_eff;
                                        rg_accum_cursor <= PageSlotId { page: h_eff, offset: 0 };
                                        rg_accum_tail   <= committed_slot;
                                        rg_accum_dirty  <= True;
                                        rg_accum_filled <= True;
                                    end
                                end else if (!isValid(rg_chunk_head)) begin
                                    rg_chunk_head <= tagged Valid committed_slot.page;
                                end
                            end
                        end else begin
                            // General WRITE_APPEND_TILE
                            PcStoreControl ctl = pcStoreControl(
                                st_val, c.accum_rank, rg_accum_filled,
                                rg_par_active, rg_par_l2b,
                                c.rank, c.release_on_et, eff_rel_closed,
                                c.passthrough, False
                            );
                            rg_release_closed <= eff_rel_closed || (ctl.emit_now && !ctl.is_accum_fill && c.release_on_et);
                            PageHandle h_eff = fromMaybe(committed_slot.page, rg_chunk_head);
                            rg_last_store_st  <= ctl.stop.new_st;
                            rg_last_store_tst <= plan.stamped_tile.t_st;

                            if (par_accum && !rg_accum_filled) begin
                                Bool par_mat_term = (st_val + 1 >= ar);
                                Bool singleton    = ctl.singleton_accum_term;
                                if (!rg_accum_dirty) begin
                                    rg_accum_head           <= committed_slot.page;
                                    rg_accum_cursor         <= committed_slot;
                                    rg_accum_first_head_idx <= truncate(pack(rg_all_row_head_count));
                                    rg_accum_head_idx       <= truncate(pack(rg_all_row_head_count));
                                end
                                rg_accum_tail <= committed_slot;
                                if (par_mat_term && singleton) begin
                                    rg_accum_dirty    <= False;
                                    rg_accum_filled   <= False;
                                    rg_accum_reducing <= False;
                                end else begin
                                    rg_accum_dirty    <= True;
                                    rg_accum_reducing <= True;
                                    if (par_mat_term)
                                        rg_accum_filled <= True;
                                end
                            end

                            if (ctl.emit_now && ctl.is_accum_fill) begin
                                rg_accum_head   <= h_eff;
                                rg_accum_cursor <= PageSlotId { page: h_eff, offset: 0 };
                                rg_accum_tail   <= committed_slot;
                                rg_accum_dirty  <= True;
                                rg_accum_filled <= True;
                                rg_chunk_head   <= tagged Invalid;
                            end else if (ctl.emit_now && !ctl.is_accum_fill) begin
                                rg_chunk_head <= tagged Invalid;
                                if (rg_par_active) begin
                                    wag_row_head_rf.upd(
                                        truncate(pack(rg_all_row_head_count)),
                                        PageSlotId { page: h_eff, offset: 0 }
                                    );
                                    rg_all_row_head_count <= rg_all_row_head_count + 1;
                                    UInt#(16) next_in_mg = rg_par_head_in_mgroup + 1;
                                    if (next_in_mg >= rg_par_heads_per_mg) begin
                                        rg_par_head_in_mgroup <= 0;
                                        rg_parallel_mgroup_idx <= rg_parallel_mgroup_idx + 1;
                                        if (rg_parallel_mgroup_idx + 1 >= rg_par_m)
                                            rg_par_matrix_buffered <= True;
                                    end else begin
                                        rg_par_head_in_mgroup <= next_in_mg;
                                    end
                                end
                            end else begin
                                if (!isValid(rg_chunk_head))
                                    rg_chunk_head <= tagged Valid committed_slot.page;
                            end
                        end
                    end else begin
                        // Tag_EndToken on data_in
                        if (plan.kind == WRITE_ACCUM_DRAIN) begin
                            // Force-drain step 1: flush dirty partials; Tag_EndToken closes next cycle
                            rg_accum_filled         <= False;
                            rg_accum_dirty          <= False;
                            rg_accum_reducing       <= False;
                            rg_accum_head_idx       <= 0;
                            rg_accum_first_head_idx <= 0;
                        end else begin
                            rg_data_stream_closed <= True;
                            rg_chunk_head         <= tagged Invalid;
                            if (c.release_on_et && !rg_release_closed)
                                rg_release_closed <= True;
                        end
                    end
                end
            end
        end
    endrule

    // ------------------------------------------------------------------------
    // Interface Methods
    // ------------------------------------------------------------------------
    method WritePlanBits peek_step(ChannelMessageBits cm_bits, Bool has_open_head);
        return pack(computePlan(unpack(cm_bits), has_open_head));
    endmethod

    method Action commit_step(ChannelMessageBits cm_bits, PageSlotId committed_slot,
                              Maybe#(PageSlotId) next_accum_slot);
        w_commit.wset(tuple3(cm_bits, committed_slot, next_accum_slot));
    endmethod

    method Bool wants_shuffle_mask() = rg_cfg.active && rg_cfg.shuffle_enabled && !rg_shuffle_mask_present;

    method Action accept_shuffle_mask(Bit#(128) local_mask, StopToken idx_st);
        w_accept_mask.wset(tuple2(local_mask, idx_st));
    endmethod

    method Action reconfigure(PMUModeCfgBits cfg_bits);
        w_reconfig.wset(unpack(cfg_bits));
    endmethod

    method Bool accum_reducing() = rg_accum_reducing;
    method Bool par_matrix_buffered() = rg_par_matrix_buffered;
    method Bool data_stream_closed() = rg_data_stream_closed;

endmodule

endpackage
