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

// Test: demonstrates the token lookahead by storing multiple streams and using
// repeat_count=2 (internal_repeat=2). The PMU reads each stream twice.
// While reading, the next stream's token arrives via the self-loop mechanism.
// The lookahead should buffer it, eliminating the gap between streams.
// Without lookahead: expect 3+ cycle gap between stream batches.
// With lookahead: expect 0-1 cycle gap.
typedef 4 TILES_PER_STREAM;
typedef 2 INTERNAL_REPEAT;    // PMU reads each stream 2x
typedef 4 NUM_STREAMS;

module mkPMUMultiStreamGapTest(Empty);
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

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // repeat_count=2: RMU sets rg_repeat_count=1, passes internal_repeat=2 to PMU.
    // Each self-loop injection reads the stream twice via internal repeat.
    // Token/data on separate ports to avoid port conflict (testing lookahead only).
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
        repeat_cfg: RepeatConfig { count: fromInteger(valueOf(INTERNAL_REPEAT)), rank: 1, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) first_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) prev_tile_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(UInt#(32)) stream_idx <- mkReg(0);
    Reg#(Bool) done <- mkReg(False);

    // Each stream is read INTERNAL_REPEAT times
    UInt#(32) expected_tiles = fromInteger(valueOf(TILES_PER_STREAM))
                             * fromInteger(valueOf(INTERNAL_REPEAT))
                             * fromInteger(valueOf(NUM_STREAMS));

    rule drain_data (out_fifos[1].notEmpty && !done);
        out_fifos[1].deq;
        tile_count <= tile_count + 1;
        last_tile_cycle <= cycle_ctr;
        prev_tile_cycle <= cycle_ctr;

        if (tile_count == 0)
            first_tile_cycle <= cycle_ctr;

        if (tile_count > 0 && cycle_ctr - prev_tile_cycle > 1) begin
            gap_count <= gap_count + 1;
            total_gap_cycles <= total_gap_cycles + (cycle_ctr - prev_tile_cycle - 1);
            $display("[cycle %0d] GAP of %0d cycles after tile %0d",
                     cycle_ctr, cycle_ctr - prev_tile_cycle - 1, tile_count - 1);
        end

        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .et, .*})
            $display("[cycle %0d] DATA_OUT tile %0d st=%0d", cycle_ctr, tile_count, st);
    endrule

    // Drain token output (tokens flow out after self-loop count is exhausted)
    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cycle %0d] TOKEN_OUT (final, self-loop exhausted)", cycle_ctr);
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
        $display("\n===== PMU Multi-Stream Gap Test (Token Lookahead) =====");
        $display("TILES_PER_STREAM = %0d, INTERNAL_REPEAT = %0d, NUM_STREAMS = %0d",
                 valueOf(TILES_PER_STREAM), valueOf(INTERNAL_REPEAT), valueOf(NUM_STREAMS));
        $display("Expected tiles: %0d (%0d streams x %0d tiles x %0d repeats)",
                 expected_tiles, valueOf(NUM_STREAMS), valueOf(TILES_PER_STREAM),
                 valueOf(INTERNAL_REPEAT));
        $display("Ideal: 0 gaps (lookahead pre-buffers next token during current read)");

        // Step 1: Configure
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured (repeat_count=%0d)", cycle_ctr,
                 valueOf(INTERNAL_REPEAT));

        // Step 2: Store all streams back-to-back. Each stream generates a token.
        // The self-loop captures each token and re-injects as soon as the previous
        // stream finishes reading. The lookahead buffers the next token early.
        for (stream_idx <= 0; stream_idx < fromInteger(valueOf(NUM_STREAMS));
             stream_idx <= stream_idx + 1) seq
            for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TILES_PER_STREAM));
                 gen_idx <= gen_idx + 1)
                action
                    UInt#(32) tile_val = stream_idx * fromInteger(valueOf(TILES_PER_STREAM)) + gen_idx;
                    StopToken st = (gen_idx + 1 == fromInteger(valueOf(TILES_PER_STREAM))) ? 1 : 0;
                    in_fifos[0].enq(pack(make_tile_msg(tile_val, st)));
                endaction
        endseq
        $display("[cycle %0d] All %0d streams stored", cycle_ctr, valueOf(NUM_STREAMS));

        // Step 3: Wait for all output tiles
        while (tile_count < expected_tiles && cycle_ctr < 10000)
            noAction;

        // Step 4: Report
        action
            done <= True;
            UInt#(32) elapsed = last_tile_cycle - first_tile_cycle + 1;
            UInt#(32) num_transitions = fromInteger(valueOf(NUM_STREAMS) - 1);
            $display("\n===== RESULTS =====");
            $display("Tiles emitted:     %0d (expected %0d)", tile_count, expected_tiles);
            $display("First tile at:     cycle %0d", first_tile_cycle);
            $display("Last tile at:      cycle %0d", last_tile_cycle);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gaps detected:     %0d", gap_count);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            $display("Throughput:        %0d tiles / %0d cycles", tile_count, elapsed);
            if (elapsed > 0)
                $display("Tiles/cycle:       0.%03d", (tile_count * 1000) / elapsed);
            $display("");
            if (total_gap_cycles == 0)
                $display("PERFECT: No gaps! Token lookahead eliminates between-stream penalty.");
            else if (gap_count > 0)
                $display("GAPS: %0d transitions had gaps. Avg gap = %0d cycles.",
                         gap_count, total_gap_cycles / gap_count);
            if (tile_count >= expected_tiles)
                $display("PASSED");
            else
                $display("FAILED: timeout");
        endaction
    endseq);
endmodule
