import SynthBSV_PMU::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import StmtFSM::*;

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
    Reg#(UInt#(3)) test_phase <- mkReg(0);
    Reg#(Bool) phase_active <- mkReg(False);

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 25000) $fatal(1, "PMURetileTransposeTest timeout");
    endrule

    rule credits;
        dut.offchip_read_credit_grant(test_phase == 7);
        dut.offchip_write_credit_grant(test_phase == 7);
    endrule

    function Tile makeFullTile(UInt#(32) t);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < ts; r = r + 1) begin
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = truncate((pack(t) << 8) | fromInteger(r * ts + c));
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
                Bit#(SizeOf#(Scalar)) val = truncate((pack(src_tile) << 8) | (pack(row_in_blk) * 16 + fromInteger(c)));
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
                Bit#(SizeOf#(Scalar)) val = truncate(((pack(beat) * 4 + fromInteger(r)) << 4) | fromInteger(c));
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
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = truncate(((pack(base_beat) * 4 + fromInteger(r)) << 4) | fromInteger(c));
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
                Bit#(SizeOf#(Scalar)) val = truncate((pack(src_tile) << 8) | (pack(src_row) * 16 + fromInteger(c)));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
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

    // Drive inputs & check outputs per phase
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
                if (d != tagged Tag_Tile exp) begin
                    $display("Reblock mismatch idx=%0d got=%h exp=%h", out_idx, d.Tag_Tile, exp);
                    $fatal(1, "Reblock payload mismatch at %0d", out_idx);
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
                    Bit#(SizeOf#(Scalar)) val = truncate((pack(src_idx) << 8) | (pack(r) * 16 + fromInteger(c)));
                    tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
                end
            end
        end
        return tile;
    endfunction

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
                if (d != tagged Tag_Tile exp)
                    $fatal(1, "Long2048 mismatch at %0d", out_idx);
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

    // Phase 6: 2D-Mem-Stage multi-batch async backpressure (4 batches x 128 tiles = 512 tiles)
    // Read-side stays completely stalled until all 4 batches + EndToken are accepted.
    rule feed_bp2d (phase_active && test_phase == 6 && in_idx <= 512);
        if (in_idx < 512) begin
            UInt#(32) local_i = in_idx % 128;
            StopToken st = (local_i == 127) ? 2 : ((local_i % 16 == 15) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(local_i), st, 0)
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
                Tile exp = expectedReblockTile(local_o);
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

        // Phase 6: 2D-Mem-Stage multi-batch async backpressure (4 batches = 512 tiles buffered while read-side stalled)
        dut.configure(mkRtCfg(Retile_Unblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 6; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 7: Elastic off-chip spillover backpressure (1280 tiles = 128 on-chip + 32 off-chip oc_bram pages)
        dut.configure(mkRtCfg(Retile_Reblock, 16, 16, 1, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 7; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        action
            $display("PASS RETILE_TRANSPOSE reblock_32tiles_cycles=%0d gaps_gt1=%0d accum4_cycles=%0d split8_cycles=%0d long2048_512tiles_cycles=%0d long_gaps_gt1=%0d unblock2048_128tiles_cycles=%0d unblock_gaps_gt1=%0d bp1d_128tiles_ok=1 bp2d_4batches_ok=1 bp_oc_1280tiles_ok=1",
                reblock_cycles, reblock_gaps_gt1, accum4_cycles, split8_cycles, long_reblock_cycles, long_gaps_gt1, unblock_cycles, unblock_gaps_gt1);
            $finish(0);
        endaction
    endseq);
endmodule
