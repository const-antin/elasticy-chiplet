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

// Passthrough (cut-through) throughput test.
//
// The unit-level counterpart of membench's `passthrough` sweep mode: the same
// stream shape the PMUMaxPerformance program drives into the fabric (32 chunks of
// TILES_PER_CHUNK tiles, rank 1, st=1 closing each chunk, one trailing end token),
// with the interconnect, credits and address stream removed so that whatever gaps
// appear on data_out belong to the PMU's self-draining read path and nothing else.
//
// A passthrough bufferize has no token stream at all: it must drain purely on its
// own, which is what makes its rate worth measuring separately from the self-loop
// modes. The figure of merit is ONE tile per cycle end to end -- a cut-through
// buffer has to overlap its store and its read, not alternate between them.
//
// The input FIFO is UNGUARDED and deep enough to hold the entire stream, and the
// producer is gated on a counter rather than on notFull. That is deliberate, and it
// took three wrong harnesses to get right.
//
// A conventional guarded FIFO plus an always-ready producer creates a scheduling
// CYCLE with the RMU's input dequeue rules: the producer's enq feeds notEmpty (so
// enq must precede deq) while the RMU's deq feeds notFull (so deq must precede
// enq). bsc breaks the cycle by urgency, and whichever side loses is starved --
// with the producer winning, the RMU fails to dequeue and the PMU re-stores the
// same tile twice (observed: 511 outputs for 256 inputs); with the RMU winning,
// dequeue_and_pass fires nearly every cycle and locks the producer out, so the PMU
// is input-starved (observed: a bogus 0.40 tiles/cycle). Both measure the harness.
//
// Preloading before configuration does not work either: an unconfigured RMU has no
// data-input port, so dequeue_and_pass treats port 0 as an ordinary forwarding port
// and drains the preload straight to the output before the unit is ever configured.
//
// Removing notFull from the producer removes the cycle: enq and deq can then be
// ordered consistently and neither rule blocks the other. Depth exceeds the whole
// stream, so the unguarded enq can never overflow even if the PMU never drains, and
// the producer therefore never starves the unit. The measured rate is the PMU's own.
// Every RMU rule that dequeues an input FIFO tests notEmpty explicitly, so dropping
// the implicit guard is safe on the consumer side.

typedef 32 PT_CHUNKS;
typedef 8  TILES_PER_CHUNK;
typedef 20 PT_STORAGE_LIMIT;
// One slot per tile, plus the trailing end token, plus slack.
typedef 300 PT_INPUT_DEPTH;

// stall_period == 0: the sink always accepts, so the cut-through bypass stays
// armed for the whole stream and the number measured is the ideal rate.
// stall_period == k > 0: the sink refuses one cycle in every k. The first refusal
// disarms the bypass, so the REST of the stream goes through the spill path and
// the run checks the thing the ideal case cannot -- that handing a stream over
// from the bypass to the linked-list store mid-flight preserves order and
// boundaries, and still terminates.
module mkPassthroughThroughput#(UInt#(32) stall_period, UInt#(32) stall_after_tiles)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <-
        replicateM(mkUGSizedFIFOF(valueOf(PT_INPUT_DEPTH)));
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

    // rank/repeat are ignored under passthrough, but keep them at the benchmark's
    // values so the only difference from the baseline sweep point is the flag.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: True,
        rank: 1,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: fromInteger(valueOf(PT_STORAGE_LIMIT)),
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    UInt#(32) total_tiles = fromInteger(valueOf(PT_CHUNKS) * valueOf(TILES_PER_CHUNK));

    // Mirror AR_Linear's output for the [1,1,1,32,N] benchmark tensor: st closes
    // each chunk, t_st is the constant physical-tile level.
    function ChannelMessage make_tile_msg(UInt#(32) idx);
        Tile data = extend(pack(idx));
        StopToken st = ((idx + 1) % fromInteger(valueOf(TILES_PER_CHUNK)) == 0) ? 1 : 0;
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 3),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(Bool) gen_active <- mkReg(False);
    Reg#(UInt#(32)) start_cycle <- mkReg(0);

    // One beat per cycle, unconditionally: total_tiles tiles then the end token.
    // No notFull test -- see the header comment.
    rule generate_tiles (gen_active && gen_idx <= total_tiles);
        if (gen_idx < total_tiles)
            in_fifos[0].enq(pack(make_tile_msg(gen_idx)));
        else
            in_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        gen_idx <= gen_idx + 1;
    endrule

    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) first_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) prev_tile_cycle <- mkConfigReg(0);
    Reg#(UInt#(32)) gap_count <- mkReg(0);
    Reg#(UInt#(32)) total_gap_cycles <- mkReg(0);
    Reg#(UInt#(32)) max_gap <- mkReg(0);
    Reg#(UInt#(32)) boundary_errors <- mkReg(0);
    Reg#(UInt#(32)) order_errors <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);

    // Single-stall instrumentation (stall_after_tiles != 0). Splits the stream
    // into a pre-stall and a post-stall window so the two rates can be compared
    // within ONE run, on one stream through one PMU under one configuration.
    Reg#(Bool)      stall_taken    <- mkReg(False);
    Reg#(UInt#(32)) stall_cycle    <- mkReg(0);
    Reg#(UInt#(32)) tiles_at_stall <- mkReg(0);

    // Sink. Checks order and boundary transparency alongside the timing, so a fast
    // run that corrupts the stream cannot read as a good result.
    // Exactly ONE refusal, taken the first time `stall_after_tiles` tiles have
    // drained *and* a tile is actually waiting. Refusing an idle cycle would cost
    // nothing and would not hand a beat to the store path, so it would not
    // exercise the disarm at all.
    Bool want_single_stall = (stall_after_tiles != 0) && !stall_taken
                             && (tile_count == stall_after_tiles)
                             && out_fifos[1].notEmpty;
    Bool sink_ready = ((stall_period == 0) || ((cycle_ctr % stall_period) != 0))
                      && !want_single_stall;

    (* fire_when_enabled *)
    rule take_single_stall (want_single_stall);
        stall_taken    <= True;
        stall_cycle    <= cycle_ctr;
        tiles_at_stall <= tile_count;
        $display("[cc %0d] SINGLE STALL: sink refuses for exactly one cycle, after %0d tiles",
                 cycle_ctr, tile_count);
    endrule

    rule drain_data (sink_ready && out_fifos[1].notEmpty);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_EndToken) begin
            saw_end <= True;
            $display("[cc %0d] END TOKEN out after %0d tiles", cycle_ctr, tile_count);
        end else if (cm.body matches tagged Tag_Data {.d, .st, .tst}) begin
            if (d.Tag_Tile != extend(pack(tile_count))) begin
                order_errors <= order_errors + 1;
                if (order_errors < 40)
                    $display("[cc %0d] OUT_OF_ORDER at position %0d: got %0d", cycle_ctr, tile_count, d.Tag_Tile);
            end
            StopToken want_st = ((tile_count + 1) % fromInteger(valueOf(TILES_PER_CHUNK)) == 0) ? 1 : 0;
            if (st != want_st || tst != 3) boundary_errors <= boundary_errors + 1;

            tile_count <= tile_count + 1;
            last_tile_cycle <= cycle_ctr;
            prev_tile_cycle <= cycle_ctr;
            if (tile_count == 0) first_tile_cycle <= cycle_ctr;
            if (tile_count > 0 && cycle_ctr - prev_tile_cycle > 1) begin
                UInt#(32) gap_len = cycle_ctr - prev_tile_cycle - 1;
                gap_count <= gap_count + 1;
                total_gap_cycles <= total_gap_cycles + gap_len;
                if (gap_len > max_gap) max_gap <= gap_len;
                $display("[cc %0d] GAP of %0d cycles after tile %0d", cycle_ctr, gap_len, tile_count - 1);
            end
        end
    endrule

    // Drain the unused ports. A passthrough bufferize emits no token stream, so
    // out_fifos[0] should stay empty; say so if it does not.
    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        $display("[cc %0d] UNEXPECTED token_out under passthrough", cycle_ctr);
    endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    UInt#(32) deadline = 200000;

    mkAutoFSM(seq
        $display("\n===== PMU Passthrough Throughput Test =====");
        $display("%0d chunks x %0d tiles = %0d tiles, rank 1, storage_limit %0d, passthrough",
                 valueOf(PT_CHUNKS), valueOf(TILES_PER_CHUNK), total_tiles,
                 valueOf(PT_STORAGE_LIMIT));
        if (stall_period == 0)
            $display("Producer never stalls; sink always accepts. Ideal: 1.000 tiles/cycle\n");
        else
            $display("Producer never stalls; sink refuses 1 cycle in %0d (spill path under test)\n",
                     stall_period);

        // Configure first: an unconfigured RMU would forward port 0 straight to
        // its output instead of storing it.
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
            start_cycle <= cycle_ctr;
        endaction
        action gen_active <= True; endaction

        while ((tile_count < total_tiles || !saw_end) && cycle_ctr < deadline)
            noAction;

        action
            UInt#(32) elapsed = last_tile_cycle - first_tile_cycle + 1;
            $display("\n===== RESULTS =====");
            $display("Tiles out:         %0d / %0d", tile_count, total_tiles);
            $display("Beats offered in:  %0d (of %0d)", gen_idx, total_tiles + 1);
            $display("Configured at:     cycle %0d", start_cycle);
            $display("First tile at:     cycle %0d", first_tile_cycle);
            $display("Last tile at:      cycle %0d", last_tile_cycle);
            $display("Elapsed cycles:    %0d", elapsed);
            $display("Gap events:        %0d", gap_count);
            $display("Total gap cycles:  %0d", total_gap_cycles);
            $display("Max gap:           %0d", max_gap);
            // The producer can never starve the unit, so this IS the end-to-end
            // rate: one tile in and one tile out per cycle is 1.000, and a unit
            // that serialises its store and its read is 0.500.
            if (elapsed > 0)
                $display("Drain rate:        %0d / 1000 tiles per cycle",
                         (tile_count * 1000) / elapsed);
            if (stall_after_tiles != 0) begin
                // The refusal cycle itself is excluded from BOTH windows: the
                // pre window ends at stall_cycle and the post window starts
                // after it. So the one lost cycle cannot account for any
                // difference between the two rates.
                UInt#(32) pre_cycles  = stall_cycle - first_tile_cycle;
                UInt#(32) post_cycles = last_tile_cycle - stall_cycle;
                UInt#(32) post_tiles  = tile_count - tiles_at_stall;
                $display("Single stall at:   cycle %0d (after %0d tiles)",
                         stall_cycle, tiles_at_stall);
                if (pre_cycles > 0)
                    $display("Pre-stall rate:    %0d / 1000 tiles per cycle (%0d tiles / %0d cycles)",
                             (tiles_at_stall * 1000) / pre_cycles, tiles_at_stall, pre_cycles);
                if (post_cycles > 0)
                    $display("Post-stall rate:   %0d / 1000 tiles per cycle (%0d tiles / %0d cycles)",
                             (post_tiles * 1000) / post_cycles, post_tiles, post_cycles);
            end
            $display("Order errors:      %0d", order_errors);
            $display("Boundary errors:   %0d", boundary_errors);
            $display("");
            if (tile_count != total_tiles || !saw_end)
                $display("FAILED: stalled with %0d of %0d tiles out (end token seen: %0d)",
                         tile_count, total_tiles, pack(saw_end));
            else if (order_errors != 0 || boundary_errors != 0)
                $display("FAILED: passthrough did not preserve the stream");
            else if (stall_after_tiles != 0
                     && (stall_cycle - first_tile_cycle) > 0
                     && ((tiles_at_stall * 1000) / (stall_cycle - first_tile_cycle)) < 950)
                $display("FAILED (INCONCLUSIVE): pre-stall rate below 950/1000, so the bypass was never armed; the harness, not the PMU, is being measured");
            else if (stall_after_tiles != 0
                     && (last_tile_cycle - stall_cycle) > 0
                     && (((tile_count - tiles_at_stall) * 1000) / (last_tile_cycle - stall_cycle)) < 950)
                $display("FAILED: one refusal cycle permanently disarmed the cut-through bypass -- the post-stall window never recovers, though the spill list has long since drained. Expected the bypass to re-arm once the PMU is empty (rg_pt_bypass_armed, ReconfigurableMemoryUnit.bsv).");
            else
                $display("PASSED");
            $finish(0);
        endaction
    endseq);
endmodule

// Ideal case: measures the cut-through rate.
(* synthesize *)
module mkPMUPassthroughThroughputTest(Empty);
    Empty inner <- mkPassthroughThroughput(0, 0);
endmodule

// Backpressured case: forces the bypass -> spill handover mid-stream. This one is
// a correctness test; its rate is bounded by the sink, not by the PMU.
(* synthesize *)
module mkPMUPassthroughBackpressureTest(Empty);
    Empty inner <- mkPassthroughThroughput(4, 0);
endmodule

// Single-stall case: proves that ONE refusal cycle costs the fast path for the
// whole remainder of the stream.
//
// The sink accepts every cycle except one: the first cycle after 64 tiles have
// drained on which a tile is actually waiting. That single refusal hands one
// beat to the linked-list store path, which sets `rg_pt_bypass_armed <= False`
// (ReconfigurableMemoryUnit.bsv:450). Nothing ever re-arms it -- the only other
// write is in `set_config` (:695) -- so the remaining 192 tiles run on the spill
// path even though the PMU drains empty again almost immediately.
//
// The refusal cycle is excluded from both measurement windows, so it can account
// for at most 0 cycles of the difference. A single stall cannot cost more than
// one cycle of throughput on its own; if the post-stall window is materially
// slower than the pre-stall window, the only available explanation is the
// permanent disarm.
//
// EXPECTED TO FAIL on current RTL: pre-stall ~1000/1000, post-stall ~660/1000.
// This is the regression test for making the bypass re-arm once the PMU is
// empty, which preserves the ordering invariant the disarm exists to protect
// (nothing can be overtaken when there is nothing left to overtake).
(* synthesize *)
module mkPMUPassthroughSingleStallTest(Empty);
    Empty inner <- mkPassthroughThroughput(0, 64);
endmodule
