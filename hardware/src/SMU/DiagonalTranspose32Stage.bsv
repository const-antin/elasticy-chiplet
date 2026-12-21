package DiagonalTranspose32Stage;

// ============================================================================
// mkDiagonalTranspose32Stage -- composable streaming retile / transpose filter
// (Module 8 of the modular PMU; implements PMUModularIfcs::DiagonalTranspose32StageIfc)
//
// Pipe-and-Filter egress stage. It owns ONLY the 2*TS-slot x TS-bank diagonal
// register file of PR #3 RetileTranspose mode plus its slot metadata, and
// reproduces PR #3 slot write/read semantics bit-for-bit:
//   * 1D slot mode  (SplitRows/SplitCols/AccumRows/AccumCols, !mem_stage)
//   * 1D block mode (Reblock/Unblock, rank < 2), incl. repeat_count replay
//   * 2D mem-stage  (Reblock/Unblock rank >= 2, Accum2D, Split2D): beats arrive
//     already in PR #3 strided batch order from the upstream batch AG;
//     t_last / batch_last / rep_last / blk_len / split2d_row ride on each beat
//     exactly like PR #3 rt_mem_resp_meta tuple (OOB holes arrive zeroed).
//
// Hidden secret (Parnas): diagonal skew, cyclic row permutation, sub-tile
// slicing/packing, intra-tile transpose, partial-slot EOS flush, and the output
// stop-token algebra. No SRAM ports, page tables, NoC, credits or OoO state.
//
// Diagonal map (TS = TILE_SIZE, bank b):
//   write: bank b <- source row (b - s_w - r_w) mod TS          (one rotator)
//   read : bank b -> slot s_r + ((b - s_r - r_r) mod TS)  [block]
//                    slot s_r                              [slot mode]
//          then rotated back by (s_r + r_r)                    (one rotator)
// b -> (b - k) mod TS is a bijection on Z_TS: each bank is read once and
// written once per cycle, so one beat in + one tile out per cycle (II = 1).
//
// Schedule at the (* synthesize *) boundary (from bsc -show-schedule):
//   {can_accept_beat, put_beat} CF {has_output, peek_output, ack_output}
//   {has_output, peek_output} CF ack_output
// No method value depends combinationally on any method Action; all
// occupancy tests read beginning-of-cycle ConfigRegs.
// Comments are pure ASCII on purpose (macOS bsc regex locale issue).
// ============================================================================

import Vector::*;
import RegFile::*;
import FIFOF::*;
import ConfigReg::*;

import Parameters::*;
import Types::*;
import PMUTypes::*;
import Configs::*;
import PMUModularIfcs::*;

typedef TILE_SIZE                               RT_BANKS;   // 16
typedef TMul#(2, TILE_SIZE)                     RT_SLOTS;   // 32
typedef UInt#(TLog#(RT_BANKS))                  RtBankIdx;  // UInt#(4)
typedef UInt#(TLog#(RT_SLOTS))                  RtSlotIdx;  // UInt#(5)
typedef UInt#(TLog#(TAdd#(RT_SLOTS, 1)))        RtSlotCnt;  // UInt#(6)
typedef UInt#(5)                                RtRowCnt;   // matches RetileTransposeConfig
typedef Bit#(TMul#(TILE_SIZE, SizeOf#(Scalar))) RetileVec;  // one tile row
typedef Vector#(RT_BANKS, RetileVec)            RetileRows;

// ----------------------------------------------------------------------------
// Pure combinational helpers
// ----------------------------------------------------------------------------
// out[b] = in[(b - s) mod TS]   (log2(TS)-stage barrel rotator)
(* noinline *)
function RetileRows rtRotateRight(RetileRows v, RtBankIdx s);
    RetileRows cur = v;
    for (Integer stage = 0; stage < valueOf(TLog#(RT_BANKS)); stage = stage + 1) begin
        Integer k = 2 ** stage;
        RetileRows nxt = newVector;
        for (Integer b = 0; b < valueOf(RT_BANKS); b = b + 1)
            nxt[b] = cur[(b - k + valueOf(RT_BANKS)) % valueOf(RT_BANKS)];
        if (pack(s)[stage] == 1) cur = nxt;
    end
    return cur;
endfunction

// out[j] = in[(j + s) mod TS]
(* noinline *)
function RetileRows rtRotateLeft(RetileRows v, RtBankIdx s);
    RetileRows cur = v;
    for (Integer stage = 0; stage < valueOf(TLog#(RT_BANKS)); stage = stage + 1) begin
        Integer k = 2 ** stage;
        RetileRows nxt = newVector;
        for (Integer j = 0; j < valueOf(RT_BANKS); j = j + 1)
            nxt[j] = cur[(j + k) % valueOf(RT_BANKS)];
        if (pack(s)[stage] == 1) cur = nxt;
    end
    return cur;
endfunction

// Scalar (r, c) -> (c, r). Pure wiring.
(* noinline *)
function Tile rtTransposeTile(Tile t);
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) in = unpack(t);
    Vector#(TILE_SIZE_SQUARE, Bit#(SizeOf#(Scalar))) out = newVector;
    Integer ts = valueOf(TILE_SIZE);
    for (Integer r = 0; r < ts; r = r + 1)
        for (Integer c = 0; c < ts; c = c + 1)
            out[c * ts + r] = in[r * ts + c];
    return pack(out);
endfunction

function RtRowCnt rtTs() = fromInteger(valueOf(TILE_SIZE));

// ----------------------------------------------------------------------------
(* synthesize *)
module mkDiagonalTranspose32Stage(DiagonalTranspose32StageIfc);

    Vector#(RT_BANKS, RegFile#(RtSlotIdx, RetileVec)) rt_banks <- replicateM(mkRegFileFull);
    RegFile#(RtSlotIdx, StopToken) rt_slot_st   <- mkRegFileFull;
    RegFile#(RtSlotIdx, TileSt)    rt_slot_lt   <- mkRegFileFull;
    RegFile#(RtSlotIdx, RtRowCnt)  rt_slot_rows <- mkRegFileFull;

    Reg#(Maybe#(RetileTransposeConfig)) rg_cfg <- mkConfigReg(tagged Invalid);
    // Requested (re)configuration; apply_cfg lands it once the stage is drained.
    Reg#(Maybe#(Maybe#(RetileTransposeConfig))) rg_pending_cfg <- mkConfigReg(tagged Invalid);

    // Pre-decoded configuration predicates (latched on apply_cfg so CAN_FIRE guards stay tiny)
    Reg#(Bool)     rg_cfg_valid     <- mkConfigReg(False);
    Reg#(Bool)     rg_is_split      <- mkConfigReg(False);
    Reg#(Bool)     rg_is_block      <- mkConfigReg(False);
    Reg#(Bool)     rg_is_accum2d    <- mkConfigReg(False);
    Reg#(Bool)     rg_is_split2d    <- mkConfigReg(False);
    Reg#(Bool)     rg_use_mem_stage <- mkConfigReg(False);
    Reg#(RtRowCnt) rg_default_blk   <- mkConfigReg(fromInteger(valueOf(TILE_SIZE)));

    // Write side: owned by put_beat (apply_cfg is mutually exclusive with it).
    Reg#(RtSlotIdx)    rg_write_slot <- mkReg(0);
    Reg#(RtRowCnt)     rg_write_row  <- mkConfigReg(0);
    Reg#(Bool)         rg_end_seen   <- mkConfigReg(False);
    Reg#(GlobalPortID) rg_last_id    <- mkConfigReg(unpack(0));

    // Read side: owned by the read rules.
    Reg#(RtSlotIdx) rg_read_slot   <- mkReg(0);
    Reg#(RtRowCnt)  rg_read_row    <- mkReg(0);
    Reg#(UInt#(16)) rg_blk_rep_idx <- mkReg(0);
    Reg#(Bool)      rg_end_sent    <- mkConfigReg(False);

    // Slot occupancy: one canonical writer; events arrive on wires.
    Reg#(RtSlotCnt)  rg_slots_used <- mkConfigReg(0);
    PulseWire        pw_slot_inc   <- mkPulseWire;
    Wire#(RtSlotCnt) w_slot_dec    <- mkDWire(0);
    PulseWire        pw_slot_reset <- mkPulseWire;

    // 2D block chunk lengths (PR #3 rt_blk_len_q). Unguarded: every access is
    // gated explicitly, so 1D modes never inherit its implicit conditions.
    FIFOF#(RtRowCnt) blk_len_q <- mkUGSizedFIFOF(4);

    // Two-entry LUTRAM output queue reconciled by a sink canonical rule:
    //   peek_output (out_rf.sub) < canon_out (out_rf.upd)
    //   rt_read_*   (w_out_enq)  < canon_out (out_rf.upd)
    //   rt_read_*   (rt_banks.sub) < put_beat (rt_banks.upd)
    // Because canon_out is a sink with 0 outgoing < edges, {can_accept_beat, put_beat}
    // is 100% CF with {has_output, peek_output, ack_output} at II=1 and 0 payload FFs!
    RegFile#(Bit#(1), ChannelMessageBits) out_rf <- mkRegFileFull;
    Reg#(Bit#(1))  rg_out_rptr <- mkConfigReg(0);
    Reg#(Bit#(1))  rg_out_wptr <- mkConfigReg(0);
    Reg#(UInt#(2)) rg_out_cnt  <- mkConfigReg(0);
    RWire#(ChannelMessageBits) w_out_enq <- mkRWire;
    PulseWire                  pw_out_deq <- mkPulseWire;

    // ------------------------------------------------------------------
    // Derived configuration (PR #3 predicates, verbatim)
    // ------------------------------------------------------------------
    RetileTransposeConfig cfg = fromMaybe(unpack(0), rg_cfg);
    Bool cfg_valid     = rg_cfg_valid;
    Bool is_split      = rg_is_split;
    Bool is_block      = rg_is_block;
    Bool is_accum2d    = rg_is_accum2d;
    Bool is_split2d    = rg_is_split2d;
    Bool use_mem_stage = rg_use_mem_stage;

    RtRowCnt g_in_slot   = cfg.in_granularity == 0 ? 1 : cfg.in_granularity;
    RtRowCnt g_out_slot  = cfg.out_granularity == 0 ? rtTs() : cfg.out_granularity;
    RtRowCnt g_out_split = cfg.out_granularity == 0 ? 1 : cfg.out_granularity;
    RtRowCnt g_in_blk    = cfg.in_granularity == 0 ? rtTs() : cfg.in_granularity;
    RtRowCnt g_out_blk   = cfg.out_granularity == 0 ? rtTs() : cfg.out_granularity;
    RtRowCnt slot_cap    = is_split ? g_in_slot : g_out_slot;
    RtRowCnt default_blk = rg_default_blk;

    Bool cfg_idle = !isValid(rg_pending_cfg);
    Bool drained  = rg_slots_used == 0 && rg_write_row == 0
                 && rg_out_cnt == 0 && !blk_len_q.notEmpty
                 && (!rg_end_seen || rg_end_sent);

    // ------------------------------------------------------------------
    // Occupancy bookkeeping and configuration
    // ------------------------------------------------------------------
    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_slots_used (pw_slot_reset || pw_slot_inc || w_slot_dec != 0);
        if (pw_slot_reset)
            rg_slots_used <= 0;
        else
            rg_slots_used <= rg_slots_used + (pw_slot_inc ? 1 : 0) - w_slot_dec;
    endrule

    (* fire_when_enabled, no_implicit_conditions *)
    rule canon_out (pw_slot_reset || isValid(w_out_enq.wget) || pw_out_deq);
        if (pw_slot_reset) begin
            rg_out_cnt <= 0;
            rg_out_rptr <= 0;
            rg_out_wptr <= 0;
        end else begin
            if (w_out_enq.wget matches tagged Valid .msg) begin
                out_rf.upd(rg_out_wptr, msg);
                rg_out_wptr <= ~rg_out_wptr;
            end
            if (pw_out_deq)
                rg_out_rptr <= ~rg_out_rptr;
            rg_out_cnt <= rg_out_cnt + (isValid(w_out_enq.wget) ? 1 : 0) - (pw_out_deq ? 1 : 0);
        end
    endrule

    // Lands only when nothing is buffered: mutually exclusive with every read
    // rule (they need slots or an unsent end) and with put_beat (needs cfg_idle).
    rule apply_cfg (rg_pending_cfg matches tagged Valid .nc &&& drained);
        rg_cfg <= nc;
        rg_pending_cfg <= tagged Invalid;
        if (nc matches tagged Valid .c) begin
            Bool sp   = (c.mode == Retile_SplitRows || c.mode == Retile_SplitCols);
            Bool blk  = (c.mode == Retile_Reblock || c.mode == Retile_Unblock);
            Bool a2d  = (c.mode == Retile_AccumRows && c.rank >= 3);
            Bool s2d  = (c.mode == Retile_SplitRows && c.rank == 0);
            rg_cfg_valid     <= True;
            rg_is_split      <= sp;
            rg_is_block      <= blk;
            rg_is_accum2d    <= a2d;
            rg_is_split2d    <= s2d;
            rg_use_mem_stage <= (blk && c.rank >= 2) || a2d || s2d;
            rg_default_blk   <= (c.block_tiles == 0) ? rtTs() : c.block_tiles;
        end else begin
            rg_cfg_valid     <= False;
            rg_is_split      <= False;
            rg_is_block      <= False;
            rg_is_accum2d    <= False;
            rg_is_split2d    <= False;
            rg_use_mem_stage <= False;
            rg_default_blk   <= rtTs();
        end
        rg_write_slot <= 0;
        rg_write_row <= 0;
        rg_read_slot <= 0;
        rg_read_row <= 0;
        rg_blk_rep_idx <= 0;
        rg_end_seen <= False;
        rg_end_sent <= False;
        pw_slot_reset.send();
    endrule

    // ------------------------------------------------------------------
    // Read side
    // ------------------------------------------------------------------
    function RetileRows gatherRows(Bool cross_tile, RtBankIdx s);
        RetileRows vals = newVector;
        for (Integer b = 0; b < valueOf(RT_BANKS); b = b + 1) begin
            RtBankIdx t = fromInteger(b) - s;
            RtSlotIdx addr = cross_tile ? rg_read_slot + zeroExtend(t) : rg_read_slot;
            vals[b] = rt_banks[b].sub(addr);
        end
        return rtRotateLeft(vals, s);
    endfunction

    function Tile maskRows(RetileRows rows, Vector#(RT_BANKS, Bool) keep);
        RetileRows out = newVector;
        for (Integer j = 0; j < valueOf(RT_BANKS); j = j + 1)
            out[j] = keep[j] ? rows[j] : 0;
        return pack(out);
    endfunction

    function Action emit(Tile t, StopToken st, TileSt lt);
        action
            w_out_enq.wset(pack(ChannelMessage { id: rg_last_id,
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, lt) }));
        endaction
    endfunction

    Bool out_free = rg_out_cnt < 2;

    rule rt_read_slot_mode (cfg_valid && !is_block && rg_slots_used > 0 && out_free);
        RtBankIdx s = truncate(rg_read_slot) + truncate(rg_read_row);
        RetileRows rows = gatherRows(False, s);
        RtRowCnt  total_rows = rt_slot_rows.sub(rg_read_slot);
        StopToken raw_st = rt_slot_st.sub(rg_read_slot);
        TileSt    raw_lt = rt_slot_lt.sub(rg_read_slot);
        if (is_split) begin
            Vector#(RT_BANKS, Bool) keep = newVector;
            for (Integer j = 0; j < valueOf(RT_BANKS); j = j + 1) begin
                RtRowCnt jj = fromInteger(j);
                keep[j] = jj < g_out_split && rg_read_row + jj < total_rows;
            end
            RtRowCnt next_row = rg_read_row + g_out_split;
            Bool last_slice = next_row >= total_rows;
            StopToken out_st = (cfg.mode == Retile_SplitCols)
                ? (last_slice ? ((raw_st < 2) ? 2 : raw_st) : 2)
                : (last_slice ? raw_st : 0);
            emit(maskRows(rows, keep), out_st, last_slice ? raw_lt : 0);
            if (last_slice) begin
                rg_read_slot <= rg_read_slot + 1;
                rg_read_row <= 0;
                w_slot_dec <= 1;
            end else
                rg_read_row <= next_row;
        end else begin
            Vector#(RT_BANKS, Bool) keep = newVector;
            for (Integer j = 0; j < valueOf(RT_BANKS); j = j + 1)
                keep[j] = fromInteger(j) < total_rows;
            Tile out_tile = maskRows(rows, keep);
            if (cfg.mode == Retile_AccumCols) out_tile = rtTransposeTile(out_tile);
            emit(out_tile, raw_st, raw_lt);
            rg_read_slot <= rg_read_slot + 1;
            w_slot_dec <= 1;
        end
    endrule

    RtRowCnt blk_target = use_mem_stage ? blk_len_q.first : default_blk;
    Bool blk_ready = use_mem_stage
        ? (blk_len_q.notEmpty && rg_slots_used >= zeroExtend(blk_len_q.first))
        : (rg_slots_used >= zeroExtend(default_blk) || (rg_end_seen && rg_slots_used > 0));

    rule rt_read_block_mode (cfg_valid && is_block && rg_slots_used > 0 && blk_ready && out_free);
        RtSlotCnt cur_blk = min(zeroExtend(blk_target), rg_slots_used);
        RtBankIdx s = truncate(rg_read_slot) + truncate(rg_read_row);
        RetileRows rows = gatherRows(True, s);
        Vector#(RT_BANKS, Bool) keep = newVector;
        for (Integer j = 0; j < valueOf(RT_BANKS); j = j + 1) begin
            RtSlotCnt jj = fromInteger(j);
            keep[j] = jj < cur_blk && jj < zeroExtend(g_out_blk);
        end
        RtRowCnt next_row = rg_read_row + 1;
        Bool block_done = next_row >= g_in_blk;
        UInt#(16) r_cnt = (use_mem_stage || cfg.repeat_count == 0) ? 1 : cfg.repeat_count;
        Bool rep_last = rg_blk_rep_idx + 1 == r_cnt;
        RtSlotIdx last_slot = rg_read_slot + truncate(cur_blk - 1);
        StopToken raw_st = rt_slot_st.sub(last_slot);
        StopToken out_st = block_done ? (rep_last ? raw_st : ((raw_st > 0) ? raw_st : 1)) : 0;
        emit(maskRows(rows, keep), out_st, block_done ? rt_slot_lt.sub(last_slot) : 0);
        if (block_done) begin
            rg_read_row <= 0;
            if (rep_last) begin
                rg_read_slot <= rg_read_slot + truncate(cur_blk);
                w_slot_dec <= cur_blk;
                rg_blk_rep_idx <= 0;
                if (use_mem_stage) blk_len_q.deq;
            end else
                rg_blk_rep_idx <= rg_blk_rep_idx + 1;
        end else
            rg_read_row <= next_row;
    endrule

    rule rt_emit_end (cfg_valid && cfg_idle && rg_end_seen && !rg_end_sent && out_free
                      && rg_slots_used == 0 && rg_write_row == 0 && !blk_len_q.notEmpty);
        w_out_enq.wset(pack(ChannelMessage { id: rg_last_id, body: tagged Tag_EndToken }));
        rg_end_sent <= True;
    endrule

    // ------------------------------------------------------------------
    // Write side
    // ------------------------------------------------------------------
    Bool accept_now = cfg_valid && cfg_idle && !rg_end_seen
                   && rg_slots_used < fromInteger(valueOf(RT_SLOTS))
                   && blk_len_q.notFull;

    function Action writeBanks(RetileRows src, RtBankIdx s, Vector#(RT_BANKS, Bool) en);
        action
            RetileRows rot = rtRotateRight(src, s);
            for (Integer b = 0; b < valueOf(RT_BANKS); b = b + 1)
                if (en[b]) rt_banks[b].upd(rg_write_slot, rot[b]);
        endaction
    endfunction

    function Action closeSlot(StopToken st, TileSt lt, RtRowCnt rows);
        action
            rt_slot_st.upd(rg_write_slot, st);
            rt_slot_lt.upd(rg_write_slot, lt);
            rt_slot_rows.upd(rg_write_slot, rows);
            rg_write_slot <= rg_write_slot + 1;
            pw_slot_inc.send();
        endaction
    endfunction

    // ------------------------------------------------------------------
    // Methods
    // ------------------------------------------------------------------
    method Action configure(Bool enable, RetileTransposeCfgBits cfg_bits) if (cfg_idle);
        rg_pending_cfg <= tagged Valid (enable ? tagged Valid unpack(cfg_bits) : tagged Invalid);
    endmethod

    method Bool stage_empty() = cfg_idle && drained;

    method Bool stage_active() = rg_slots_used != 0 || rg_write_row != 0
        || rg_out_cnt != 0 || (rg_end_seen && !rg_end_sent);

    method Bool can_accept_beat() = accept_now;

    method Action put_beat(VTMStreamBeatBits beat_bits) if (accept_now);
        VTMStreamBeat bt = unpack(beat_bits);
        PMUTaggedTile ptt = bt.ptt;
        rg_last_id <= bt.stream_id;
        if (bt.is_eos) begin
            // PR #3 Phase 12: an open accumulating slot is published (st = 0)
            // in the same action that latches the end, so it precedes End.
            if (!use_mem_stage && !is_block && rg_write_row != 0) begin
                closeSlot(0, 0, rg_write_row);
                rg_write_row <= 0;
            end
            rg_end_seen <= True;
        end else begin
            RetileRows src = unpack(ptt.t);
            Vector#(RT_BANKS, Bool) all_en = replicate(True);
            if (!use_mem_stage && !is_block) begin
                // 1D slot mode (PR #3 rt_write_slot_mode).
                if (cfg.mode == Retile_SplitCols) src = unpack(rtTransposeTile(ptt.t));
                RtBankIdx s = truncate(rg_write_slot) + truncate(rg_write_row);
                Vector#(RT_BANKS, Bool) en = newVector;
                for (Integer b = 0; b < valueOf(RT_BANKS); b = b + 1) begin
                    RtBankIdx k = fromInteger(b) - s;
                    en[b] = zeroExtend(k) < g_in_slot && rg_write_row + zeroExtend(k) < slot_cap;
                end
                writeBanks(src, s, en);
                RtRowCnt next_row = rg_write_row + g_in_slot;
                Bool flush = next_row >= slot_cap || ptt.st >= cfg.rank;
                if (flush) begin
                    StopToken out_st = is_split ? ptt.st
                        : ((cfg.rank == 3)
                            ? ((ptt.st >= 3) ? (ptt.st - 1) : 0)
                            : ((cfg.rank >= 4)
                                ? ((ptt.st >= cfg.rank) ? (ptt.st - 1) : ((ptt.st >= cfg.rank - 1) ? ptt.st : 0))
                                : ((ptt.st >= cfg.rank) ? (ptt.st - cfg.rank) : 0)));
                    closeSlot(out_st, ptt.t_st, min(next_row, slot_cap));
                    rg_write_row <= 0;
                end else
                    rg_write_row <= next_row;
            end else if (!use_mem_stage) begin
                // 1D block mode (PR #3 rt_write_block_mode).
                writeBanks(src, truncate(rg_write_slot), all_en);
                closeSlot(ptt.st, ptt.t_st, rtTs());
            end else if (is_accum2d) begin
                writeBanks(src, truncate(rg_write_slot), all_en);
                closeSlot(bt.t_last ? ptt.st : 0, bt.t_last ? ptt.t_st : 0, g_out_slot);
            end else if (is_split2d) begin
                // Slice bt.split2d_row of height g_out_split starting at base_row.
                RtBankIdx ws = truncate(rg_write_slot);
                UInt#(10) base_row10 = zeroExtend(bt.split2d_row) * zeroExtend(g_out_split);
                RtRowCnt base_row = truncate(base_row10);
                RtRowCnt slice_rows = (base_row < g_in_blk) ? min(g_out_split, g_in_blk - base_row) : 0;
                Vector#(RT_BANKS, Bool) en = newVector;
                for (Integer b = 0; b < valueOf(RT_BANKS); b = b + 1) begin
                    RtBankIdx k = fromInteger(b) - ws;
                    en[b] = zeroExtend(k) < slice_rows;
                end
                writeBanks(src, ws - truncate(base_row), en);
                StopToken row_st = (ptt.st >= 2) ? 2 : ptt.st;
                closeSlot(bt.t_last ? (bt.batch_last ? ptt.st : row_st) : 0,
                          (bt.t_last && bt.batch_last) ? ptt.t_st : 0, slice_rows);
            end else begin
                // 2D block (Reblock/Unblock rank >= 2).
                writeBanks(src, truncate(rg_write_slot), all_en);
                StopToken blk_st = bt.batch_last
                    ? (bt.rep_last ? ptt.st : ((ptt.st > 0) ? ptt.st : 1))
                    : (bt.t_last ? 1 : 0);
                closeSlot(blk_st, ptt.t_st, rtTs());
                if (bt.t_last) blk_len_q.enq(bt.blk_len);
            end
        end
    endmethod

    method Bool has_output() = rg_out_cnt != 0;
    method ChannelMessageBits peek_output() = out_rf.sub(rg_out_rptr);
    method Action ack_output() if (rg_out_cnt != 0);
        pw_out_deq.send();
    endmethod
endmodule

endpackage
