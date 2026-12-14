import SynthBSV_PMU::*;
import CommitIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import StmtFSM::*;

(* synthesize *)
module mkPMUMoEAblationTest(Empty);
    let dut <- mkSynthBSV_PMU(0, 0, 0, 4);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) in_idx <- mkReg(0);
    Reg#(UInt#(32)) out_idx <- mkReg(0);
    Reg#(Bool) end_seen <- mkReg(False);
    Reg#(UInt#(32)) phase_start <- mkReg(0);
    Reg#(UInt#(32)) old_split_cycles <- mkReg(0);
    Reg#(UInt#(32)) old_accum_cycles <- mkReg(0);
    Reg#(UInt#(32)) new_reblock_cycles <- mkReg(0);
    Reg#(UInt#(32)) new_unblock_cycles <- mkReg(0);
    Reg#(UInt#(2)) test_phase <- mkReg(0);
    Reg#(Bool) phase_active <- mkReg(False);

    GlobalPortID gid = GlobalPortID { sid: StreamID { id: 1, compute_type: ComputeType_PMU }, pid: 0 };

    rule tick;
        cycle <= cycle + 1;
    endrule

    rule timeout (cycle == 50000);
        $fatal(1, "PMUMoEAblationTest timeout at phase %0d in=%0d out=%0d", test_phase, in_idx, out_idx);
    endrule

    rule credits;
        Bool rd_want = dut.offchip_read_credit_wanted();
        Bool wr_want = dut.offchip_write_credit_wanted();
        if (phase_active && (rd_want || wr_want))
            $fatal(1, "PMUMoEAblationTest unexpected offchip credit want in phase %0d (wr=%0d rd=%0d)", test_phase, pack(wr_want), pack(rd_want));
        dut.offchip_read_credit_grant(False);
        dut.offchip_write_credit_grant(False);
    endrule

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
                repeat_count: 1
            },
            capacity: SynthPMUCapacityConfig {
                limit: maxBound, unit: 1, tiles: False, rank: 0, accum: False,
                exempt: True, refunds: False, pool: False
            }
        };
    endfunction

    // 4-bit-safe scalar encoding across columns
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

    function Tile makeTile(UInt#(32) t);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < ts; r = r + 1)
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(t, fromInteger(r), fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        return tile;
    endfunction

    function Tile expectedSplit1Tile(UInt#(32) idx);
        UInt#(32) src_tile = idx / 16;
        UInt#(32) src_row = idx % 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer c = 0; c < ts; c = c + 1) begin
            Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, src_row, fromInteger(c));
            tile = tile | (zeroExtend(val) << (c * sw));
        end
        return tile;
    endfunction

    function Tile expectedAccum1Tile(UInt#(32) idx);
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer r = 0; r < ts; r = r + 1) begin
            UInt#(32) src_beat = idx * 16 + fromInteger(r);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_beat, 0, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((r * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedReblock128Tile(UInt#(32) idx);
        UInt#(32) b = idx / 16;
        UInt#(32) r = idx % 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < ts; t = t + 1) begin
            UInt#(32) src_tile = fromInteger(t) * 8 + b;
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, r, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    function Tile expectedUnblock128Tile(UInt#(32) idx);
        UInt#(32) b = idx / 16;
        UInt#(32) r = idx % 16;
        Tile tile = 0;
        Integer sw = valueOf(SizeOf#(Scalar));
        Integer ts = valueOf(TILE_SIZE);
        for (Integer t = 0; t < ts; t = t + 1) begin
            UInt#(32) src_tile = b * 16 + fromInteger(t);
            for (Integer c = 0; c < ts; c = c + 1) begin
                Bit#(SizeOf#(Scalar)) val = encodeScalar(src_tile, r, fromInteger(c));
                tile = tile | (zeroExtend(val) << ((t * ts + c) * sw));
            end
        end
        return tile;
    endfunction

    // Phase 0 (Old): Retile_SplitRows 16->1 on 128 tiles (2048 row-beats out)
    rule feed_p0 (phase_active && test_phase == 0 && in_idx <= 128);
        if (in_idx < 128) begin
            StopToken st = (in_idx == 127) ? 2 : ((in_idx % 16 == 15) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(in_idx), st, 0) }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p0 (phase_active && test_phase == 0 && in_idx <= 128 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p0 (phase_active && test_phase == 0 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedSplit1Tile(out_idx);
                UInt#(32) src_tile = out_idx / 16;
                StopToken src_st = (src_tile == 127) ? 2 : ((src_tile % 16 == 15) ? 1 : 0);
                StopToken exp_st = ((out_idx % 16) == 15) ? src_st : 0;
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "Old split1 mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 2048) $fatal(1, "Old split1 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 1 (Old): Retile_AccumRows 1->16 on 2048 row-beats (128 tiles out)
    rule feed_p1 (phase_active && test_phase == 1 && in_idx <= 2048);
        if (in_idx < 2048) begin
            StopToken st = (in_idx % 16 == 15) ? 1 : 0;
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(in_idx), st, 0) }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p1 (phase_active && test_phase == 1 && in_idx <= 2048 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p1 (phase_active && test_phase == 1 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedAccum1Tile(out_idx);
                if (d != tagged Tag_Tile exp || st != 0)
                    $fatal(1, "Old accum1 mismatch at %0d st=%0d", out_idx, st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 128) $fatal(1, "Old accum1 early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 2 (New): Retile_Reblock on 128 packed 1x256 tiles (B=16, B_hidden=8 -> 128 [16,16] tiles out)
    rule feed_p2 (phase_active && test_phase == 2 && in_idx <= 128);
        if (in_idx < 128) begin
            StopToken st = (in_idx == 127) ? 2 : ((in_idx % 8 == 7) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(in_idx), st, 0) }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p2 (phase_active && test_phase == 2 && in_idx <= 128 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p2 (phase_active && test_phase == 2 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedReblock128Tile(out_idx);
                StopToken exp_st = (out_idx == 127) ? 2 : ((out_idx % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "New reblock mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 128) $fatal(1, "New reblock early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    // Phase 3 (New): Retile_Unblock on 128 [16,16] tiles (B=16, B_hidden=8 -> 128 packed 1x256 tiles out)
    rule feed_p3 (phase_active && test_phase == 3 && in_idx <= 128);
        if (in_idx < 128) begin
            StopToken st = (in_idx == 127) ? 2 : ((in_idx % 16 == 15) ? 1 : 0);
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile makeTile(in_idx), st, 0) }));
        end else begin
            dut.data_in.datain(pack(ChannelMessage { id: gid, body: tagged Tag_EndToken }));
        end
    endrule
    rule acc_p3 (phase_active && test_phase == 3 && in_idx <= 128 && dut.data_in.accept);
        in_idx <= in_idx + 1;
    endrule
    rule drain_p3 (phase_active && test_phase == 3 && !end_seen &&& dut.data_out.dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        dut.data_out.ack;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .lt}: begin
                Tile exp = expectedUnblock128Tile(out_idx);
                StopToken exp_st = (out_idx == 127) ? 2 : ((out_idx % 16 == 15) ? 1 : 0);
                if (d != tagged Tag_Tile exp || st != exp_st)
                    $fatal(1, "New unblock mismatch at %0d st=%0d exp_st=%0d", out_idx, st, exp_st);
                out_idx <= out_idx + 1;
            end
            tagged Tag_EndToken: begin
                if (out_idx != 128) $fatal(1, "New unblock early End at %0d", out_idx);
                end_seen <= True;
            end
        endcase
    endrule

    mkAutoFSM(seq
        dut.configure(mkRtCfg(Retile_SplitRows, 16, 1, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 0; phase_active <= True; endaction
        await(end_seen);
        action old_split_cycles <= cycle - phase_start; phase_active <= False; endaction

        dut.configure(mkRtCfg(Retile_AccumRows, 1, 16, 1, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 1; phase_active <= True; endaction
        await(end_seen);
        action old_accum_cycles <= cycle - phase_start; phase_active <= False; endaction

        dut.configure(mkRtCfg(Retile_Reblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 2; phase_active <= True; endaction
        await(end_seen);
        action new_reblock_cycles <= cycle - phase_start; phase_active <= False; endaction

        dut.configure(mkRtCfg(Retile_Unblock, 16, 16, 2, 16));
        dut.configuration_applied();
        action phase_start <= cycle; in_idx <= 0; out_idx <= 0; end_seen <= False; test_phase <= 3; phase_active <= True; endaction
        await(end_seen);
        action new_unblock_cycles <= cycle - phase_start; phase_active <= False; endaction

        action
            $display("PASS MOE_ABLATION old_split16to1=%0d old_accum1to16=%0d new_reblock=%0d new_unblock=%0d",
                old_split_cycles, old_accum_cycles, new_reblock_cycles, new_unblock_cycles);
            $finish(0);
        endaction
    endseq);
endmodule
