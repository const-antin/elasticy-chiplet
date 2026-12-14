import SynthBSV_PMU::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import StmtFSM::*;
import ConfigReg::*;

(* synthesize *)
module mkPMURetileTransposeTest(Empty);
    let dut <- mkSynthBSV_PMU(0, 0, 0, 4);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) in_idx <- mkReg(0);
    Reg#(UInt#(32)) out_idx <- mkReg(0);
    Reg#(UInt#(32)) prev_out_cycle <- mkReg(0);
    Reg#(UInt#(32)) reblock_gaps_gt1 <- mkReg(0);
    Reg#(Bool) end_seen <- mkReg(False);
    Reg#(UInt#(32)) phase_start <- mkReg(0);
    Reg#(UInt#(32)) reblock_cycles <- mkReg(0);
    Reg#(UInt#(32)) accum4_cycles <- mkReg(0);
    Reg#(UInt#(32)) split8_cycles <- mkReg(0);
    Reg#(UInt#(32)) long_reblock_cycles <- mkReg(0);
    Reg#(UInt#(32)) long_gaps_gt1 <- mkReg(0);
    Reg#(UInt#(32)) unblock_cycles <- mkReg(0);
    Reg#(UInt#(32)) unblock_gaps_gt1 <- mkReg(0);
    Reg#(UInt#(5)) test_phase <- mkReg(0);
    Reg#(Bool) phase_active <- mkReg(False);
    Reg#(Bool) oc_wr_want_seen <- mkConfigReg(False);
    Reg#(Bool) oc_rd_want_seen <- mkConfigReg(False);
    Reg#(Bool) oc_wr_grant_reg <- mkReg(False);
    Reg#(Bool) oc_rd_grant_reg <- mkReg(False);

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };

    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout (cycle == 60000);
        $fatal(1, "PMURetileTransposeTest timeout at phase %0d in=%0d out=%0d", test_phase, in_idx, out_idx);
    endrule

    // Verify off-chip credit-want signals stay False in on-chip phases (0..6, 8..15),
    // and reactively grant throttled credits in Phase 7 (off-chip spillover).
    rule credits;
        Bool rd_want = dut.offchip_read_credit_wanted();
        Bool wr_want = dut.offchip_write_credit_wanted();
        if (phase_active && test_phase != 7) begin
            if (rd_want || wr_want)
                $fatal(1, "Unexpected offchip credit want in phase %0d (wr=%0d rd=%0d)", test_phase, pack(wr_want), pack(rd_want));
        end
        if (phase_active && test_phase == 7) begin
            if (wr_want) oc_wr_want_seen <= True;
            if (rd_want) oc_rd_want_seen <= True;
            oc_wr_grant_reg <= wr_want && ((cycle % 2) == 0);
            oc_rd_grant_reg <= rd_want && ((cycle % 2) == 0);
        end else begin
            oc_wr_grant_reg <= False;
            oc_rd_grant_reg <= False;
        end
        dut.offchip_read_credit_grant(oc_rd_grant_reg);
        dut.offchip_write_credit_grant(oc_wr_grant_reg);
    endrule

    // 4-bit-safe scalar encoding: uniquely identifies (tile, row, col) across columns
    // even at SIM_SCALAR_BITS=4, and guarantees no valid row is ever all-zero.
    function Bit#(SizeOf#(Scalar)) encodeScalar(UInt#(32) t, UInt#(32) r, UInt#(32) c);
        Bit#(32) tb = pack(t);
        Bit#(32) rb = pack(r);
        Bit#(32) cb = pack(c);
        Bit#(4) low4 = (c == 0) ? tb[3:0]
                     : (c == 1) ? tb[7:4]
                     : (c == 2) ? tb[11:8]
                     : (c == 3) ? rb[3:0]
                     : (tb[3:0] ^ tb[7:4] ^ rb[3:0] ^ cb[3:0]);
        Bit#(32) low32 = zeroExtend(low4);
        Bit#(32) full = (tb << 12) | ((rb & 32'hF) << 8) | ((cb & 32'hF) << 4) | low32;
        return truncate(full);
    endfunction

    function Tile makeFullTile(UInt#(32) t);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < ts; r = r + 1) begin
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(t, fromInteger(r), fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedReblockTile(UInt#(32) idx);
        UInt#(32) blk = idx / 16;
        UInt#(32) row_in_blk = idx % 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < ts; t = t + 1) begin
            UInt#(32) src_tile = blk * 16 + fromInteger(t);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, row_in_blk, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile makeQuarterTile(UInt#(32) beat);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < 4; r = r + 1) begin
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(beat, fromInteger(r), fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedAccum4Tile(UInt#(32) idx);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        Integer rows = (idx == 1) ? 4 : 16;
        UInt#(32) base_beat = (idx == 0) ? 0 : 4;
        for (Integer r = 0; r < rows; r = r + 1) begin
            UInt#(32) src_beat = base_beat + fromInteger(r / 4);
            UInt#(32) src_row = fromInteger(r % 4);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_beat, src_row, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedSplit8Tile(UInt#(32) idx);
        UInt#(32) src_tile = idx / 2;
        UInt#(32) half = idx % 2;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < 8; r = r + 1) begin
            UInt#(32) src_row = half * 8 + fromInteger(r);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, src_row, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedSplitCols8Tile(UInt#(32) idx);
        UInt#(32) src_tile = idx / 2;
        UInt#(32) half = idx % 2;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < 8; r = r + 1) begin
            UInt#(32) orig_c = half * 8 + fromInteger(r);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, fromInteger(c), orig_c);
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedAccumCols4Tile(UInt#(32) idx);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        Integer rows = (idx == 1) ? 4 : 16;
        UInt#(32) base_beat = (idx == 0) ? 0 : 4;
        for (Integer out_r = 0; out_r < ts; out_r = out_r + 1) begin
            for (Integer out_c = 0; out_c < rows; out_c = out_c + 1) begin
                UInt#(32) src_beat = base_beat + fromInteger(out_c / 4);
                UInt#(32) src_row = fromInteger(out_c % 4);
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_beat, src_row, fromInteger(out_r));
                tile = tile | (zeroExtend(val) << ((out_r * ts + out_c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedAccum2dTile(UInt#(32) idx);
        UInt#(32) batch = idx / 4;
        UInt#(32) col = idx % 4;
        UInt#(32) base_beat = (batch == 0) ? 0 : 16;
        Integer valid_rows = (batch == 0) ? 16 : 8;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < valid_rows; r = r + 1) begin
            UInt#(32) strip = fromInteger(r / 4);
            UInt#(32) src_beat = base_beat + strip * 4 + col;
            UInt#(32) src_row = fromInteger(r % 4);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_beat, src_row, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedSplit2dTile(UInt#(32) idx);
        UInt#(32) batch = idx / 32;
        UInt#(32) in_batch = idx % 32;
        UInt#(32) row = in_batch / 2;
        UInt#(32) col = in_batch % 2;
        UInt#(32) src_tile = batch * 2 + col;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer c = 0; c < ts; c = c + 1) begin
            Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, row, fromInteger(c));
            tile = tile | (zeroExtend(val) << (c * sw));
        end
        return tile;
    endfunction

    function Tile expectedPartialEndTile();
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < 8; r = r + 1) begin
            UInt#(32) src_beat = fromInteger(r / 4);
            UInt#(32) src_row = fromInteger(r % 4);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_beat, src_row, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedUnblockGt16Tile(UInt#(32) idx);
        UInt#(32) chunk = idx / 16;
        UInt#(32) r = idx % 16;
        UInt#(32) b = chunk / 2;
        UInt#(32) sub = chunk % 2;
        UInt#(32) chunk_len = (sub == 0) ? 16 : 4;
        UInt#(32) src_base = b * 20 + sub * 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < ts; t = t + 1) begin
            if (fromInteger(t) < chunk_len) begin
                UInt#(32) src_tile = src_base + fromInteger(t);
                for (Integer c = 0; c < ts; c = c + 1) begin
                    Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, r, fromInteger(c));
                    tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
                end
            end
        end
        return tile;
    endfunction

    function Tile expectedBcnt128Tile(UInt#(32) idx);
        UInt#(32) b = idx / 16;
        UInt#(32) r = idx % 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < 2; t = t + 1) begin
            UInt#(32) src_tile = fromInteger(t) * 128 + b;
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, r, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedRaggedEndTile(UInt#(32) idx);
        UInt#(32) chunk = idx / 16;
        UInt#(32) r = idx % 16;
        UInt#(32) b = chunk / 2;
        UInt#(32) sub = chunk % 2;
        UInt#(32) chunk_len = (sub == 0) ? 16 : 4;
        UInt#(32) src_base = b * 20 + sub * 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < ts; t = t + 1) begin
            UInt#(32) src_tile = src_base + fromInteger(t);
            if (fromInteger(t) < chunk_len && src_tile < 21) begin
                for (Integer c = 0; c < ts; c = c + 1) begin
                    Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, r, fromInteger(c));
                    tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
                end
            end
        end
        return tile;
    endfunction

    function SynthPMUConfig mkRtCfgRep(RetileOpMode mode, UInt#(5) g_in, UInt#(5) g_out, StopToken rank, UInt#(5) blk, UInt#(16) rep);
        return SynthPMUConfig {
            new_rank: tagged Valid rank,
            new_evict_priority: tagged Invalid,
            new_accum_rank: tagged Invalid,
            internal_repeat: 0,
            repeat_rank_in: 0,
            repeat_promotes_in: False,
            parallel_cfg: tagged Invalid,
            accum_reduces_t_st_level: False,
            token_promotes_t_st_level: False,
            passthrough_in: False,
            small_enabled: False,
            small_slots: 0,
            small_repeats: 0,
            small_length: 0,
            shuffle_setup: tagged Invalid,
            retile_transpose_cfg: tagged Valid RetileTransposeConfig {
                data_input_idx: 0,
                data_output_idx: 0,
                mode: mode,
                in_granularity: g_in,
                out_granularity: g_out,
                rank: rank,
                block_tiles: blk,
                repeat_count: rep
            },
            capacity: SynthPMUCapacityConfig {
                limit: maxBound, unit: 1, tiles: False, rank: 0, accum: False,
                exempt: True, refunds: False, pool: False
            }
        };
    endfunction

    function SynthPMUConfig mkRtCfg(RetileOpMode mode, UInt#(5) g_in, UInt#(5) g_out, StopToken rank, UInt#(5) blk);
        return mkRtCfgRep(mode, g_in, g_out, rank, blk, 1);
    endfunction

    // Phase 0: Retile_Reblock (32 tiles, 1D block mode)
    rule feed_reblock (phase_active && test_phase == 0 && in_idx <= 32);
        if (in_idx < 32) begin
            StopToken st = (in_idx % 16 == 15) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_reblock (phase_active && test_phase == 0 && in_idx <= 32 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_reblock (phase_active && test_phase == 0 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedReblockTile(out_idx);
                StopToken exp_st = ((out_idx % 16) == 15) ? 1 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st) begin
                    $display("Reblock mismatch idx=%0d st=%0d exp_st=%0d got=%h exp=%h", out_idx, st, exp_st, d.Tag_Tile, exp);
                    $fatal(1, "Reblock payload/st mismatch at %0d", out_idx);
                end
                if (out_idx > 0 && out_idx != 16 && cycle != prev_out_cycle + 1)
                    reblock_gaps_gt1 <= reblock_gaps_gt1 + 1;
                prev_out_cycle <= cycle;
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 32) $fatal(1, "Reblock early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 1: Retile_AccumRows (G_in=4 -> G_out=16 + partial StopToken flush)
    rule feed_accum4 (phase_active && test_phase == 1 && in_idx <= 5);
        if (in_idx < 5) begin
            StopToken st = (in_idx == 3) ? 2 : ((in_idx == 4) ? 3 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeQuarterTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_accum4 (phase_active && test_phase == 1 && in_idx <= 5 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_accum4 (phase_active && test_phase == 1 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedAccum4Tile(out_idx);
                StopToken exp_st = (out_idx == 1) ? 1 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Accum4 mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 2) $fatal(1, "Accum4 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 2: Retile_SplitRows (G_in=16 -> G_out=8 half-full tiles)
    rule feed_split8 (phase_active && test_phase == 2 && in_idx <= 2);
        if (in_idx < 2) begin
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), 2, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_split8 (phase_active && test_phase == 2 && in_idx <= 2 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_split8 (phase_active && test_phase == 2 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedSplit8Tile(out_idx);
                StopToken exp_st = (out_idx % 2 == 1) ? 2 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Split8 mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 4) $fatal(1, "Split8 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    function Tile expectedLongTile(UInt#(32) idx);
        UInt#(32) batch = idx / 256;
        UInt#(32) in_batch = idx % 256;
        UInt#(32) b = (in_batch % 128) / 16;
        UInt#(32) r = in_batch % 16;
        UInt#(32) n_tok = (batch == 0) ? 16 : 4;
        UInt#(32) tok_base = (batch == 0) ? 0 : 128;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < ts; t = t + 1) begin
            if (fromInteger(t) < n_tok) begin
                UInt#(32) src_idx = tok_base + fromInteger(t) * 8 + b;
                for (Integer c = 0; c < ts; c = c + 1) begin
                    Bit#(SizeOf#(Scalar)) val = encodeScalar(src_idx, r, fromInteger(c));
                    tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
                end
            end
        end
        return tile;
    endfunction

    // Phase 3: Long-token Retile_Reblock + repeat_count=2
    rule feed_long (phase_active && test_phase == 3 && in_idx <= 160);
        if (in_idx < 160) begin
            StopToken st = (in_idx == 159) ? 2 : ((in_idx % 8 == 7) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_long (phase_active && test_phase == 3 && in_idx <= 160 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_long (phase_active && test_phase == 3 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedLongTile(out_idx);
                StopToken exp_st = (out_idx == 383 || out_idx == 511) ? 2 : ((out_idx % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Long2048 mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                if ((out_idx % 128) != 0 && (cycle - prev_out_cycle > 1))
                    long_gaps_gt1 <= long_gaps_gt1 + 1;
                prev_out_cycle <= cycle;
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 512) $fatal(1, "Long2048 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 4: Retile_Unblock (2D mem-stage)
    rule feed_unblock (phase_active && test_phase == 4 && in_idx <= 128);
        if (in_idx < 128) begin
            StopToken st = (in_idx == 127) ? 2 : ((in_idx % 16 == 15) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_unblock (phase_active && test_phase == 4 && in_idx <= 128 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_unblock (phase_active && test_phase == 4 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedReblockTile(out_idx);
                StopToken exp_st = (out_idx == 127) ? 2 : ((out_idx % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Unblock2048 mismatch at %0d st=%0d", out_idx, st);
                if (out_idx > 0 && (cycle - prev_out_cycle > 1))
                    unblock_gaps_gt1 <= unblock_gaps_gt1 + 1;
                prev_out_cycle <= cycle;
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 128) $fatal(1, "Unblock2048 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 5: 1D-Block-Mode async backpressure (128 tiles = 4x rt_banks capacity)
    // Read-side stays completely stalled until all 128 tiles + EndToken are accepted.
    rule feed_bp1d (phase_active && test_phase == 5 && in_idx <= 128);
        if (in_idx < 128) begin
            StopToken st = ((in_idx % 16) == 15) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_bp1d (phase_active && test_phase == 5 && in_idx <= 128 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_bp1d (phase_active && test_phase == 5 && in_idx > 128 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedReblockTile(out_idx);
                StopToken exp_st = ((out_idx % 16) == 15) ? 1 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "BP1D mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 128) $fatal(1, "BP1D early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 6: 2D-Mem-Stage multi-batch async backpressure (4 batches x 128 unique tiles = 512 tiles)
    // Read-side stays completely stalled until all 4 batches + EndToken are accepted.
    rule feed_bp2d (phase_active && test_phase == 6 && in_idx <= 512);
        if (in_idx < 512) begin
            UInt#(32) local_i = in_idx % 128;
            StopToken st = (local_i == 127) ? 2 : ((local_i % 16 == 15) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_bp2d (phase_active && test_phase == 6 && in_idx <= 512 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_bp2d (phase_active && test_phase == 6 && in_idx > 512 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                UInt#(32) local_o = out_idx % 128;
                Tile exp = expectedReblockTile(out_idx);
                StopToken exp_st = (local_o == 127) ? 2 : ((local_o % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "BP2D mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 512) $fatal(1, "BP2D early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 7: Elastic off-chip spillover backpressure (1280 tiles = 160 pages = 128 on-chip + 32 off-chip oc_bram pages)
    // Read-side stays completely stalled until all 1280 tiles + EndToken are accepted.
    rule feed_bp_oc (phase_active && test_phase == 7 && in_idx <= 1280);
        if (in_idx < 1280) begin
            StopToken st = ((in_idx % 16) == 15) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_bp_oc (phase_active && test_phase == 7 && in_idx <= 1280 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_bp_oc (phase_active && test_phase == 7 && in_idx > 1280 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedReblockTile(out_idx);
                StopToken exp_st = ((out_idx % 16) == 15) ? 1 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "BP_OC mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 1280) $fatal(1, "BP_OC early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 8: Retile_SplitCols (per-tile transpose + st >= 2 per split)
    rule feed_splitcols (phase_active && test_phase == 8 && in_idx <= 2);
        if (in_idx < 2) begin
            StopToken st = (in_idx == 1) ? 3 : 1;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_splitcols (phase_active && test_phase == 8 && in_idx <= 2 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_splitcols (phase_active && test_phase == 8 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedSplitCols8Tile(out_idx);
                StopToken exp_st = (out_idx == 3) ? 3 : 2;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "SplitCols mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 4) $fatal(1, "SplitCols early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 9: Retile_AccumCols (4->16 row stacking + per-tile transpose on read)
    rule feed_accumcols (phase_active && test_phase == 9 && in_idx <= 5);
        if (in_idx < 5) begin
            StopToken st = (in_idx == 3) ? 2 : ((in_idx == 4) ? 3 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeQuarterTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_accumcols (phase_active && test_phase == 9 && in_idx <= 5 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_accumcols (phase_active && test_phase == 9 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedAccumCols4Tile(out_idx);
                StopToken exp_st = (out_idx == 1) ? 1 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "AccumCols mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 2) $fatal(1, "AccumCols early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 10: 2D Retile_AccumRows (rank=3, g_in=4, g_out=16, RMW path + out_2d_st check)
    // Batch 0: 4 cols x 4 strips (16 rows, st=3 on tile 15 -> out_2d_st=2)
    // Batch 1: 4 cols x 2 strips (8 rows early flush, st=4 on tile 23 -> out_2d_st=3)
    rule feed_accum2d (phase_active && test_phase == 10 && in_idx <= 24);
        if (in_idx < 24) begin
            StopToken st = (in_idx == 15) ? 3 : ((in_idx == 23) ? 4 : ((in_idx % 4 == 3) ? 2 : 0));
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeQuarterTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_accum2d (phase_active && test_phase == 10 && in_idx <= 24 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_accum2d (phase_active && test_phase == 10 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedAccum2dTile(out_idx);
                StopToken exp_st = (out_idx == 3) ? 2 : ((out_idx == 7) ? 3 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Accum2D mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 8) $fatal(1, "Accum2D early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 11: 2D Retile_SplitRows (rank=0, g_in=16, g_out=1)
    // 2 batches x 2 cols -> 2 x 16 x 2 = 64 single-row tiles in row-major order across cols
    rule feed_split2d (phase_active && test_phase == 11 && in_idx <= 4);
        if (in_idx < 4) begin
            StopToken st = (in_idx == 1) ? 2 : ((in_idx == 3) ? 3 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_split2d (phase_active && test_phase == 11 && in_idx <= 4 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_split2d (phase_active && test_phase == 11 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedSplit2dTile(out_idx);
                StopToken exp_st = ((out_idx % 2) == 0) ? 0 : ((out_idx == 63) ? 3 : 2);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Split2D mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 64) $fatal(1, "Split2D early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 12: Partial flush on Tag_EndToken without boundary st (rt_fifo_flush_partial)
    rule feed_partial_end (phase_active && test_phase == 12 && in_idx <= 2);
        if (in_idx < 2) begin
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeQuarterTile(in_idx), 0, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_partial_end (phase_active && test_phase == 12 && in_idx <= 2 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_partial_end (phase_active && test_phase == 12 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedPartialEndTile();
                if (d != tagged Tag_Tile exp || st != 0)
                    $fatal(1, "PartialEnd mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 1) $fatal(1, "PartialEnd early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 13: Retile_Unblock with n_tok=20 (> 16, 2 chunks [16, 4]), b_cnt=2
    // 40 tiles in -> 4 chunks x 16 = 64 tiles out (chunk boundaries st=1, batch end st=2)
    rule feed_unblock_gt16 (phase_active && test_phase == 13 && in_idx <= 40);
        if (in_idx < 40) begin
            StopToken st = (in_idx == 39) ? 2 : ((in_idx == 19) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_unblock_gt16 (phase_active && test_phase == 13 && in_idx <= 40 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_unblock_gt16 (phase_active && test_phase == 13 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedUnblockGt16Tile(out_idx);
                StopToken exp_st = (out_idx == 63) ? 2 : ((out_idx % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "UnblockGt16 mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 64) $fatal(1, "UnblockGt16 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 14: Retile_Reblock with b_cnt=128 hidden tiles, n_tok=2 (UInt#(12) widening test)
    // 256 tiles in -> 128 hidden blocks x 16 = 2048 tiles out (all on-chip)
    rule feed_bcnt128 (phase_active && test_phase == 14 && in_idx <= 256);
        if (in_idx < 256) begin
            StopToken st = (in_idx == 255) ? 2 : ((in_idx == 127) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_bcnt128 (phase_active && test_phase == 14 && in_idx <= 256 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_bcnt128 (phase_active && test_phase == 14 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedBcnt128Tile(out_idx);
                StopToken exp_st = (out_idx == 2047) ? 2 : ((out_idx % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Bcnt128 mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 2048) $fatal(1, "Bcnt128 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 15: Ragged partial batch Tag_EndToken in Retile_Unblock (rank=2)
    // b=0 has n_tok=20 tiles (st=1 at tile 19), b=1 has 1 tile (st=0) then Tag_EndToken.
    // 21 tiles in -> 4 chunks x 16 = 64 tiles out with zero-padded missing tiles (no OOB read/credit).
    rule feed_ragged_end (phase_active && test_phase == 15 && in_idx <= 21);
        if (in_idx < 21) begin
            StopToken st = (in_idx == 19) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, 0)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_ragged_end (phase_active && test_phase == 15 && in_idx <= 21 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_ragged_end (phase_active && test_phase == 15 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedRaggedEndTile(out_idx);
                StopToken exp_st = (out_idx == 15 || out_idx == 31 || out_idx == 47) ? 1 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "RaggedEnd mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 64) $fatal(1, "RaggedEnd early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    mkAutoFSM(seq
        // Phase 0: Retile_Reblock (32 tiles, II=1 Tile/cycle)
        dut.configure(mkRtCfg(Retile_Reblock, 16, 16, 1, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 0; phase_active <= True; endaction
        await(end_seen);
        action reblock_cycles <= cycle - phase_start; phase_active <= False; endaction

        // Phase 1: Retile_AccumRows (G_in=4 -> G_out=16 + partial StopToken flush)
        dut.configure(mkRtCfg(Retile_AccumRows, 4, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 1; phase_active <= True; endaction
        await(end_seen);
        action accum4_cycles <= cycle - phase_start; phase_active <= False; endaction

        // Phase 2: Retile_SplitRows (G_in=16 -> G_out=8 half-full tiles)
        dut.configure(mkRtCfg(Retile_SplitRows, 16, 8, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 2; phase_active <= True; endaction
        await(end_seen);
        action split8_cycles <= cycle - phase_start; phase_active <= False; endaction

        // Phase 3: Long-token Retile_Reblock + repeat_count=2 (N_tokens=20 != T=16 => 2 Batches [16, 4], t_hidden=2048 => dynamic B=8 via st>=1, 160 tiles in -> 512 tiles out)
        dut.configure(mkRtCfgRep(Retile_Reblock, 16, 16, 2, 16, 2));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 3; phase_active <= True; endaction
        await(end_seen);
        action long_reblock_cycles <= cycle - phase_start; phase_active <= False; endaction

        // Phase 4: Retile_Unblock (Batch -> Vector, t_hidden=2048 => B=8, 128 tiles in -> 128 packed 1x256 tiles out)
        dut.configure(mkRtCfg(Retile_Unblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 4; phase_active <= True; endaction
        await(end_seen);
        action unblock_cycles <= cycle - phase_start; phase_active <= False; endaction

        // Phase 5: 1D-Block-Mode async backpressure (128 tiles buffered while read-side stalled)
        dut.configure(mkRtCfg(Retile_Reblock, 16, 16, 1, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 5; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 6: 2D-Mem-Stage multi-batch async backpressure (4 batches = 512 unique tiles buffered while read-side stalled)
        dut.configure(mkRtCfg(Retile_Unblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 6; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 7: Elastic off-chip spillover backpressure (1280 tiles = 128 on-chip + 32 off-chip oc_bram pages)
        dut.configure(mkRtCfg(Retile_Reblock, 16, 16, 1, 16));
        dut.configuration_applied();
        action oc_wr_want_seen <= False; oc_rd_want_seen <= False; endaction
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 7; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction
        action
            if (!oc_wr_want_seen || !oc_rd_want_seen)
                $fatal(1, "Phase 7 missing offchip credit wants (wr_seen=%0d rd_seen=%0d)", pack(oc_wr_want_seen), pack(oc_rd_want_seen));
        endaction

        // Phase 8: Retile_SplitCols (per-tile transpose + st >= 2 per split)
        dut.configure(mkRtCfg(Retile_SplitCols, 16, 8, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 8; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 9: Retile_AccumCols (4->16 + per-tile transpose)
        dut.configure(mkRtCfg(Retile_AccumCols, 4, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 9; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 10: 2D Retile_AccumRows (rank=3, g_in=4, g_out=16, RMW path + out_2d_st)
        dut.configure(mkRtCfg(Retile_AccumRows, 4, 16, 3, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 10; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 11: 2D Retile_SplitRows (rank=0, g_in=16, g_out=1)
        dut.configure(mkRtCfg(Retile_SplitRows, 16, 1, 0, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 11; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 12: Partial flush on Tag_EndToken without boundary st (rt_fifo_flush_partial)
        dut.configure(mkRtCfg(Retile_AccumRows, 4, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 12; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 13: Retile_Unblock with n_tok=20 (> 16, 2 chunks [16, 4]), b_cnt=2
        dut.configure(mkRtCfg(Retile_Unblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 13; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 14: Retile_Reblock with b_cnt=128 hidden tiles, n_tok=2 (UInt#(12) widening)
        dut.configure(mkRtCfg(Retile_Reblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 14; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 15: Ragged partial batch Tag_EndToken in Retile_Unblock (b=0: 20 tiles, b=1: 1 tile + EndToken)
        dut.configure(mkRtCfg(Retile_Unblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 15; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        action
            $display("PASS RETILE_TRANSPOSE reblock_32tiles_cycles=%0d gaps_gt1=%0d accum4_cycles=%0d split8_cycles=%0d long2048_512tiles_cycles=%0d long_gaps_gt1=%0d unblock2048_128tiles_cycles=%0d unblock_gaps_gt1=%0d bp1d_128tiles_ok=1 bp2d_4batches_ok=1 bp_oc_1280tiles_ok=1 splitcols_ok=1 accumcols_ok=1 accum2d_ok=1 split2d_ok=1 partial_end_ok=1 unblock_gt16_ok=1 bcnt128_ok=1 ragged_end_ok=1",
                reblock_cycles, reblock_gaps_gt1, accum4_cycles, split8_cycles, long_reblock_cycles, long_gaps_gt1, unblock_cycles, unblock_gaps_gt1);
            $finish(0);
        endaction
    endseq);
endmodule
