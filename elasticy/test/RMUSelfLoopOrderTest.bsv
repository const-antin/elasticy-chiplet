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

// Reproduces config_23-style usage: a rank=1 Bufferize with repeat_cfg.count
// == 1 (the RMU-only self-loop path -- BSV_PMU's own internal repeat never
// engages since that requires count > 1). Each fed tile is its own rank-1
// chunk, so every chunk drives its own separate wrapper-level self-loop
// capture/replay round trip. Unlike RMUSelfLoopStressTest (which only checks
// total counts), this records the actual VALUE order data_out emits and
// flags any tile that comes out ahead of or behind its input position.
// NUM_SETS is chosen > on-chip capacity (SETS*FRAMES_PER_SET = 1024) so some
// of these single-tile chunks are forced off-chip -- matching config_23's
// evict_priority: tagged Valid 3 (the pure on-chip case already passed with
// 0 mismatches; on-chip/off-chip differential latency is the remaining
// candidate for reordering).
typedef 1200 NUM_SETS;
typedef 1    TILES_PER_SET;

module mkRMUSelfLoopOrderTest(Empty);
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

    // A lone PMU always gets its off-chip credits (see PMUOffchipReplayTest).
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        rmu.offchip_read_credit_grant(True);
        rmu.offchip_write_credit_grant(True);
    endrule


    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // repeat_cfg.count == 1: RMU-level self-loop only, matching config_23.
    // storage_limit small-ish (like config_23's 5) so the store side isn't
    // trivially throttled to one-in-flight-at-a-time by input backpressure.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 5,
        evict_priority: tagged Valid 3,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 1, rank: 1, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) tile_count      <- mkReg(0);
    Reg#(UInt#(32)) gen_idx         <- mkReg(0);
    Reg#(Bool)      done            <- mkReg(False);
    Reg#(Bool)      saw_et          <- mkReg(False);
    Reg#(UInt#(32)) wait_ctr        <- mkReg(0);
    Reg#(UInt#(32)) mismatch_count  <- mkReg(0);
    Reg#(UInt#(32)) token_out_count <- mkReg(0);

    UInt#(32) num_sets = fromInteger(valueOf(NUM_SETS));
    UInt#(32) expected_tiles = num_sets * fromInteger(valueOf(TILES_PER_SET));

    // Simulate downstream backpressure: only accept a tile every 4th cycle
    // (reuses cycle_ctr's low bits instead of adding a new always-firing
    // rule/register -- an incidental extra rule elsewhere in this testbench
    // was enough to flip BSC's tie-break for an already-fragile pair of
    // rules in BSV_PMU.bsv, unrelated to the self-loop bug under test).
    rule drain_data (out_fifos[1].notEmpty && !done && (cycle_ctr % 4) == 0);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .*}) begin
            UInt#(32) got = 0;
            if (d matches tagged Tag_Tile .t) got = unpack(truncate(pack(t)));
            if (got != tile_count) begin
                mismatch_count <= mismatch_count + 1;
                $display("[cycle %0d] ORDER MISMATCH: output position %0d expected value %0d but got %0d",
                         cycle_ctr, tile_count, tile_count, got);
            end
            tile_count <= tile_count + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cycle %0d] DATA_OUT standalone end token, after %0d tiles", cycle_ctr, tile_count);
            saw_et <= True;
        end
    endrule

    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        token_out_count <= token_out_count + 1;
        $display("[cycle %0d] LEAKED TOKEN_OUT #%0d (should NOT happen with self-loop!)",
                 cycle_ctr, token_out_count);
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
        $display("\n===== RMU Self-Loop ORDER Test (repeat_cfg.count=1) =====");
        $display("NUM_SETS = %0d, storage_limit = 5\n", valueOf(NUM_SETS));

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction

        // Feed distinct single-tile chunks back to back, as fast as possible.
        for (gen_idx <= 0; gen_idx < num_sets; gen_idx <= gen_idx + 1)
            action
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, 1)));
            endaction
        action
            in_fifos[0].enq(pack(end_msg));
        endaction

        while ((tile_count < expected_tiles || !saw_et) && cycle_ctr < 2000000)
            noAction;

        for (wait_ctr <= 0; wait_ctr < 200; wait_ctr <= wait_ctr + 1)
            noAction;

        action
            done <= True;
            $display("\n===== RESULTS =====");
            $display("Total tiles output: %0d (expected %0d)", tile_count, expected_tiles);
            $display("Order mismatches:    %0d (expected 0)", mismatch_count);
            $display("Leaked token_outs:   %0d (expected 0)", token_out_count);
            $display("End token seen:      %0d", saw_et);
            if (mismatch_count == 0 && tile_count >= expected_tiles && saw_et && token_out_count == 0)
                $display("PASSED");
            else
                $display("FAILED");
        endaction
    endseq);
endmodule
