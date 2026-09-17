import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;

// Accumulation closed by end of stream rather than by a stop-token threshold.
//
// A filled accumulation group is normally emitted when a later tile arrives
// carrying a level at or above the drain threshold (npDrain(accum_rank) = 2
// here). The FINAL group of a stream has no such following tile, so without a
// force-drain the fully reduced result would sit in memory forever and the
// stream would never complete. This is therefore the ordinary termination path
// for the last group, not a malformed-input rescue.
//
// The existing accum tests (PMUAccumTest, PMUAccumMultiGroupTest,
// PMUAccumSingletonTest) all drain on a threshold, so none of them reach this
// path. This one differs from PMUAccumTest in exactly one respect: the second
// group's terminator sits at st=1 (a sub-piece boundary, below the drain
// threshold), so the group stays filled and only the standalone end token can
// close it.
//
// The terminator level is checked too, not just the summed data: the force-drain
// synthesizes saved_st = npDrain(accum_rank) + 1 = 3 so the group closes exactly
// at the threshold, and the non-parallel accumulator collapses one level, giving
// an output terminator of st = 2. The token loopback below deliberately
// preserves the drain ref's own st (unlike PMUAccumTest, which rewrites it to 0)
// so that value is actually observable on the output.
module mkPMUAccumForceDrainTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu_unit <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr   <- mkReg(0);
    Reg#(UInt#(32)) drain_count <- mkReg(0);
    Reg#(UInt#(32)) match_count <- mkReg(0);
    Reg#(StopToken) last_out_st <- mkReg(0);
    Reg#(Bool)      saw_end     <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);

    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Identical to PMUAccumTest's config, so the only variable under test is
    // which mechanism closes the group.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 10,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    Tile tile_fill    = scalar_to_tile(1);
    Tile tile_accum   = scalar_to_tile(2);
    Tile expected_sum = scalar_to_tile(3);

    StopToken expected_term_st = 2;

    function ChannelMessage make_tile_msg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;

    rule loop_token_capture (out_fifos[0].notEmpty);
        let raw = out_fifos[0].first;
        out_fifos[0].deq;
        loop_buf.enq(raw);
    endrule

    rule loop_token_inject (loop_buf.notEmpty && in_fifos[1].notFull);
        let raw = loop_buf.first;
        loop_buf.deq;
        ChannelMessage m = unpack(raw);
        if (m.body matches tagged Tag_Data .inner_tuple) begin
            let {inner_data, st, t_st} = inner_tuple;
            if (inner_data matches tagged Tag_Ref .r) begin
                Ref_Inner ref_val = tpl_1(r);
                ChannelMessage out_m = m;
                // st preserved: it carries the reduced terminator this test checks.
                out_m.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(ref_val, True), st, t_st);
                in_fifos[1].enq(pack(out_m));
                $display("[cycle %0d] TOKEN LOOP: drain ref back, st=%0d", cycle_ctr, st);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            in_fifos[1].enq(raw);
            $display("[cycle %0d] TOKEN LOOP: end marker forwarded", cycle_ctr);
        end
    endrule

    rule drain_data_out (out_fifos[1].notEmpty);
        let raw = out_fifos[1].first;
        out_fifos[1].deq;
        ChannelMessage m = unpack(raw);
        if (m.body matches tagged Tag_Data {.inner_data, .st, .*}) begin
            if (inner_data matches tagged Tag_Tile .t) begin
                drain_count <= drain_count + 1;
                last_out_st <= st;
                $display("[cycle %0d] DATA OUT #%0d: st=%0d tile=%h",
                         cycle_ctr, drain_count, st, t);
                if (t == expected_sum)
                    match_count <= match_count + 1;
                else
                    $display("  MISMATCH: expected %h got %h", expected_sum, t);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            saw_end <= True;
            end_after_tile_count <= drain_count;
            $display("[cycle %0d] DATA OUT: standalone end token after %0d tiles",
                     cycle_ctr, drain_count);
        end
    endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum Force-Drain-On-End-Of-Stream Test =====");
        $display("Config: rank=1, accum_rank=3 (drain threshold 2, sub-piece boundary 1)");
        $display("Fill:  4 x 1.0 (st=0,0,0,1)");
        $display("Accum: 4 x 2.0 (st=0,0,0,1)  <- below the drain threshold, so no drain");
        $display("Then:  standalone end token  <- must force the drain");
        $display("Expected: 4 tiles of 3.0, terminator st=%0d, then the end marker",
                 expected_term_st);

        action
            my_id <= tagged Valid gid;
            pmu_unit.set_new_config(tagged Valid buf_cfg);
        endaction

        // Fill group: closes at the sub-piece boundary (st=1), which completes
        // the fill and arms the accumulator.
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 0))); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 0))); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 0))); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 1))); endaction
        $display("[cycle %0d] Fill group sent (group now filled).", cycle_ctr);

        // Accumulate group: terminator stays at the sub-piece boundary, so the
        // group is summed but deliberately NOT drained.
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 0))); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 0))); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 0))); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 1))); endaction
        $display("[cycle %0d] Accum group sent (still filled, no threshold drain).", cycle_ctr);

        // Nothing may have drained yet: no tile carried the drain threshold.
        action
            if (drain_count != 0) begin
                $display("FAILED: %0d tiles drained before the end token; a threshold drain fired unexpectedly",
                         drain_count);
                $finish(1);
            end
            $display("[cycle %0d] Confirmed nothing drained on a threshold.", cycle_ctr);
        endaction

        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cycle %0d] Sent standalone end token", cycle_ctr);
        endaction

        while (drain_count < 4 && cycle_ctr < 4000)
            noAction;
        while (!saw_end && cycle_ctr < 4000)
            noAction;

        $display("\n===== RESULTS =====");
        $display("Data out count: %0d (expected 4)", drain_count);
        $display("Matching (3.0) tiles: %0d (expected 4)", match_count);
        $display("Terminator st: %0d (expected %0d)", last_out_st, expected_term_st);
        $display("End marker seen: %0d after %0d tiles (expected 1 after 4)",
                 saw_end, end_after_tile_count);
        if (drain_count == 4 && match_count == 4 && last_out_st == expected_term_st
            && saw_end && end_after_tile_count == 4)
            $display("PASSED");
        else if (drain_count < 4)
            $display("FAILED: force-drain never emitted the group (only %0d tiles)", drain_count);
        else if (last_out_st != expected_term_st)
            $display("FAILED: terminator st %0d, expected %0d", last_out_st, expected_term_st);
        else
            $display("FAILED");
        $display("Final cycle: %0d", cycle_ctr);
        if (!(drain_count == 4 && match_count == 4 && last_out_st == expected_term_st
              && saw_end && end_after_tile_count == 4))
            $finish(1);
    endseq);
endmodule
