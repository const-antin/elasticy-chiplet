import SynthBSV_PMU::*;
import CommitIfc::*;
import MemoryBackendIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import StmtFSM::*;

// Regression test for PR #15 RetileTranspose stop-token and 2D SplitRows bugs:
//   Phase 0: Retile_AccumCols (g_in=1, g_out=6, rank=4) -- exact config_5830 repro
//            st==3 (rank-1) -> out_st=3; st==4 (rank) -> out_st=3 (was 0!).
//   Phase 1: Retile_AccumCols (g_in=1, g_out=4, rank=3) -- BigAccumRetile rank==3
//            st==3 -> out_st=2; st==4 -> out_st=3 (was 0 / 1!).
//   Phase 2: Retile_SplitRows (g_in=16, g_out=8, rank=0) -- exact config_4077 repro
//            2D row-major split across 4 tiles: upper 8 rows (st=2 on col 3) then
//            lower 8 rows (st=3, t_st=3 on col 3).
(* synthesize *)
module mkPMURetileStopTokenRegressionTest(Empty);
    let dut <- mkSynthBSV_PMU(0, 0, 0, 4);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) in_idx <- mkReg(0);
    Reg#(UInt#(32)) out_idx <- mkReg(0);
    Reg#(Bool) end_seen <- mkReg(False);
    Reg#(UInt#(2)) test_phase <- mkReg(0);
    Reg#(Bool) phase_active <- mkReg(False);

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 10000) $fatal(1, "PMURetileStopTokenRegressionTest TIMEOUT");
    endrule

    rule credits;
        dut.offchip_read_credit_grant(False);
        dut.offchip_write_credit_grant(False);
    endrule

    function Tile makeSingleRowTile(UInt#(32) beat);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer c = 0; c < ts; c = c + 1) begin
            Bit#(SizeOf#(Scalar)) val = truncate((pack(beat) << 4) | fromInteger(c));
            tile = tile | (zeroExtend(val) << (c * sw));
        end
        return tile;
    endfunction

    function Tile expectedAccumColsTile(UInt#(32) base_beat, Integer cols);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < ts; r = r + 1) begin
            for (Integer c = 0; c < cols; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = truncate(((pack(base_beat) + fromInteger(c)) << 4) | fromInteger(r));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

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

    function Tile expectedSplit2D8Tile(UInt#(32) idx);
        // 4 columns, 2 slices (slice 0 = rows 0..7, slice 1 = rows 8..15)
        UInt#(32) slice = idx / 4;
        UInt#(32) col   = idx % 4;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < 8; r = r + 1) begin
            UInt#(32) src_row = slice * 8 + fromInteger(r);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = truncate((pack(col) << 8) | (pack(src_row) * 16 + fromInteger(c)));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function SynthPMUConfig mkRtCfg(RetileOpMode mode, UInt#(5) g_in, UInt#(5) g_out, StopToken rank, UInt#(5) blk);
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
                repeat_count: 0
            },
            capacity: SynthPMUCapacityConfig {
                limit: maxBound, unit: 1, tiles: False, rank: 0, accum: False,
                exempt: True, refunds: False, pool: False
            }
        };
    endfunction

    // Phase 0: Retile_AccumCols g_in=1, g_out=6, rank=4 (12 input beats -> 2 output tiles)
    rule feed_p0 (phase_active && test_phase == 0 && in_idx <= 12);
        if (in_idx < 12) begin
            StopToken st = (in_idx == 5) ? 3 : ((in_idx == 11) ? 4 : 2);
            TileSt    lt = (in_idx == 5 || in_idx == 11) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeSingleRowTile(in_idx), st, lt)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p0 (phase_active && test_phase == 0 && in_idx <= 12 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p0 (phase_active && test_phase == 0 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        dut.data_out.ack;
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedAccumColsTile(out_idx * 6, 6);
                StopToken exp_st = 3;
                TileSt exp_lt = 1;
                if (d != tagged Tag_Tile exp || st != exp_st || lt != exp_lt)
                    $fatal(1, "FAILED Phase0 AccumCols rank=4 mismatch at out=%0d got st=%0d lt=%0d expected st=%0d lt=%0d",
                           out_idx, st, lt, exp_st, exp_lt);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 2) $fatal(1, "FAILED Phase0 early End at out=%0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 1: Retile_AccumCols g_in=1, g_out=4, rank=3 (8 input beats -> 2 output tiles)
    rule feed_p1 (phase_active && test_phase == 1 && in_idx <= 8);
        if (in_idx < 8) begin
            StopToken st = (in_idx == 3) ? 3 : ((in_idx == 7) ? 4 : 0);
            TileSt    lt = (in_idx == 7) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeSingleRowTile(in_idx), st, lt)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p1 (phase_active && test_phase == 1 && in_idx <= 8 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p1 (phase_active && test_phase == 1 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        dut.data_out.ack;
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedAccumColsTile(out_idx * 4, 4);
                StopToken exp_st = (out_idx == 0) ? 2 : 3;
                TileSt exp_lt = (out_idx == 0) ? 0 : 1;
                if (d != tagged Tag_Tile exp || st != exp_st || lt != exp_lt)
                    $fatal(1, "FAILED Phase1 AccumCols rank=3 mismatch at out=%0d got st=%0d lt=%0d expected st=%0d lt=%0d",
                           out_idx, st, lt, exp_st, exp_lt);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 2) $fatal(1, "FAILED Phase1 early End at out=%0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 2: Retile_SplitRows g_in=16, g_out=8, rank=0 (4 input tiles -> 8 row-major output tiles)
    rule feed_p2 (phase_active && test_phase == 2 && in_idx <= 4);
        if (in_idx < 4) begin
            StopToken st = (in_idx == 3) ? 3 : 0;
            TileSt    lt = (in_idx == 3) ? 3 : 1;
            dut.data_in.datain(pack(ChannelMessage {
                id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeFullTile(in_idx), st, lt)
            }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p2 (phase_active && test_phase == 2 && in_idx <= 4 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p2 (phase_active && test_phase == 2 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        dut.data_out.ack;
        ChannelMessage cm = unpack(raw);
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedSplit2D8Tile(out_idx);
                StopToken exp_st = (out_idx == 3) ? 2 : ((out_idx == 7) ? 3 : 0);
                TileSt    exp_lt = (out_idx == 7) ? 3 : 0;
                if (d != tagged Tag_Tile exp || st != exp_st || lt != exp_lt)
                    $fatal(1, "FAILED Phase2 SplitRows2D g_out=8 mismatch at out=%0d got st=%0d lt=%0d expected st=%0d lt=%0d",
                           out_idx, st, lt, exp_st, exp_lt);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 8) $fatal(1, "FAILED Phase2 early End at out=%0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    mkAutoFSM(seq
        // Phase 0: Retile_AccumCols rank=4
        dut.configure(mkRtCfg(Retile_AccumCols, 1, 6, 4, 16));
        dut.configuration_applied();
        action in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 0; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 1: Retile_AccumCols rank=3
        dut.configure(mkRtCfg(Retile_AccumCols, 1, 4, 3, 16));
        dut.configuration_applied();
        action in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 1; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        // Phase 2: Retile_SplitRows 2D g_out=8
        dut.configure(mkRtCfg(Retile_SplitRows, 16, 8, 0, 16));
        dut.configuration_applied();
        action in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 2; phase_active <= True; endaction
        await(end_seen);
        action phase_active <= False; endaction

        action
            $display("PASS: PMURetileStopTokenRegressionTest (AccumCols rank=4/3 + SplitRows2D g_out=8)");
            $finish(0);
        endaction
    endseq);
endmodule
