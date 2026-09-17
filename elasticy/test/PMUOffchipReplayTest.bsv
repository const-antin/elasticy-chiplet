import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;
import ConfigReg::*;

// ============================================================================
// Minimal off-chip spill + replay repro.
//
// Single PMU, no neighbors (replicate(False)), configured as a self-looping
// repeat feeder (exactly like the [0,2] feeder in the 1152 GEMM run).
//
// TILES_PER_STREAM is chosen > on-chip capacity (SETS*FRAMES_PER_SET = 1024)
// so the tail of the stream spills off-chip. With no neighbors wired, the
// overflow goes straight to off-chip. We grant off-chip read+write credits
// unconditionally (the credit arbiter only exists to share DRAM bandwidth
// across PMUs; a lone PMU should always be granted).
//
// The repeat feeder must store the WHOLE chain once (on-chip + off-chip) and
// replay the WHOLE chain on each of SELF_LOOP_REPEATS iterations. If the
// on-chip->off-chip link is not followed on readback, the feeder loops only
// its on-chip prefix and the test stalls / emits the wrong values.
// ============================================================================

typedef 1100 TILES_PER_STREAM;   // > 1024 on-chip => ~76 tiles spill off-chip
typedef 2    SELF_LOOP_REPEATS;  // replay twice (enough to test post-spill replay)
typedef 60000 TIMEOUT_CYCLES;

module mkPMUOffchipReplayTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    // A lone PMU always gets its off-chip credits.
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        rmu.offchip_read_credit_grant(True);
        rmu.offchip_write_credit_grant(True);
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 100,
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: fromInteger(valueOf(SELF_LOOP_REPEATS)), rank: 1, promotes: True },
        parallel: tagged Invalid
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) tile_count   <- mkReg(0);   // total tiles emitted
    Reg#(UInt#(32)) gen_idx      <- mkReg(0);
    Reg#(UInt#(32)) mismatches   <- mkReg(0);
    Reg#(UInt#(32)) max_in_pass  <- mkReg(0);   // highest within-pass index seen
    Reg#(UInt#(32)) last_out_cyc <- mkConfigReg(0);
    Reg#(Bool) done <- mkReg(False);

    UInt#(32) tps           = fromInteger(valueOf(TILES_PER_STREAM));
    UInt#(32) expected_tiles = tps * fromInteger(valueOf(SELF_LOOP_REPEATS));

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        UInt#(32) in_pass = tile_count % tps;       // expected value this position
        if (in_pass > max_in_pass) max_in_pass <= in_pass;
        if (cm.body matches tagged Tag_Data {.d, .st, .et}) begin
            if (d matches tagged Tag_Tile .t) begin
                Tile expected = extend(pack(in_pass));
                if (t != expected) begin
                    mismatches <= mismatches + 1;
                    if (mismatches < 12)
                        $display("[cycle %0d] MISMATCH out#%0d (pass-idx %0d): got %h expected %h st=%0d et=%0d",
                                 cycle_ctr, tile_count, in_pass, t, expected, st, et);
                end
            end
            // Light progress trace: only near the on-chip/off-chip boundary and pass edges.
            if (in_pass >= 1020 || in_pass <= 2 || et != 0)
                $display("[cycle %0d] DATA_OUT out#%0d pass-idx=%0d st=%0d et=%0d",
                         cycle_ctr, tile_count, in_pass, st, et);
        end
        tile_count   <= tile_count + 1;
        last_out_cyc <= cycle_ctr;
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cycle %0d] TOKEN_OUT captured", cycle_ctr);
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    mkAutoFSM(seq
        $display("\n===== PMU Off-chip Spill + Replay Test =====");
        $display("TILES_PER_STREAM   = %0d  (on-chip cap = %0d tiles)",
                 valueOf(TILES_PER_STREAM), valueOf(SETS) * valueOf(FRAMES_PER_SET));
        $display("SELF_LOOP_REPEATS  = %0d", valueOf(SELF_LOOP_REPEATS));
        $display("Expected out tiles = %0d\n", expected_tiles);

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured (repeat=%0d)", cycle_ctr, valueOf(SELF_LOOP_REPEATS));

        for (gen_idx <= 0; gen_idx < tps; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx + 1 == tps) ? 1 : 0;
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, st)));
            endaction
        $display("[cycle %0d] Stored %0d tiles", cycle_ctr, valueOf(TILES_PER_STREAM));

        while (tile_count < expected_tiles && cycle_ctr < fromInteger(valueOf(TIMEOUT_CYCLES)))
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Tiles emitted:        %0d (expected %0d)", tile_count, expected_tiles);
            $display("Highest pass-idx seen: %0d (on-chip boundary is %0d)",
                     max_in_pass, valueOf(SETS) * valueOf(FRAMES_PER_SET) - 1);
            $display("Value mismatches:     %0d", mismatches);
            $display("Last output at cycle: %0d (now %0d)", last_out_cyc, cycle_ctr);

            Bool pass = True;
            if (tile_count < expected_tiles) begin
                $display("FAIL: timeout/stall -- only %0d of %0d tiles emitted", tile_count, expected_tiles);
                if (max_in_pass < tps - 1)
                    $display("      stalled at pass-idx %0d; off-chip portion (>= %0d) was never read back",
                             max_in_pass, valueOf(SETS) * valueOf(FRAMES_PER_SET));
                pass = False;
            end
            if (mismatches > 0) begin
                $display("FAIL: %0d value mismatches", mismatches);
                pass = False;
            end
            if (pass)
                $display("PASSED: all %0d tiles replayed correctly across %0d passes (off-chip readback OK)",
                         expected_tiles, valueOf(SELF_LOOP_REPEATS));
        endaction
    endseq);
endmodule
