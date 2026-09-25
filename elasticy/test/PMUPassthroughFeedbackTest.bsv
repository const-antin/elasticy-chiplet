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
import TestBase::*;

// Passthrough Bufferize on a feedback path (GH #80).
//
// A passthrough Bufferize is a cut-through FIFO: every stored tile must reach
// data_out without waiting for anything that happens after it. In a Scan the
// passthrough can sit on the feedback path. The Scan's Select emits its End
// only after it has consumed every feedback tile, so the passthrough's data_in
// End cannot arrive before its final tile has left through data_out.
//
// The harness models that loop directly. The producer sends NUM_TILES tiles
// and, in the feedback variants, sends the trailing Tag_EndToken only after the
// sink has observed all NUM_TILES tiles on data_out. The sink refuses for
// STALL_CYCLES cycles while a tile waits, early in the stream. That fills the
// output port while input keeps arriving, so beats are handed to the PMU and the
// cut-through bypass disarms for the rest of the stream
// (rg_pt_bypass_armed, ReconfigurableMemoryUnit.bsv). From then on the PMU
// store/read path carries the stream.
//
// window == 0: the producer is unthrottled, like the Mamba Select with 96
//              interleaved contexts, where only the final tile is at risk.
// window == k: at most k tiles are in flight between producer and sink, so the
//              PMU sees a new tile only after an older one has come out. Every
//              stored tile is then the tail at some point.
//
// end_after_output == False is the control: the End follows the tiles at once,
// as in an ordinary stream. It must pass with or without the feedback fix; if it
// fails, the harness, not the feedback dependency, is broken.
//
// offchip_credits == False with more tiles than on-chip frames (128 sets x 8)
// checks storage recycling: the stream can only finish if every frame is
// still deallocated behind the reader, since nothing may spill off chip.
//
// Harness notes (see PMUPassthroughThroughputTest.bsv): the input FIFO is
// unguarded and deeper than the whole stream, and the producer is gated on
// counters rather than notFull, so the harness cannot starve or double-feed
// the unit. The verdict is the process exit code (test_success/test_failure)
// as well as the printed PASSED/FAILED line.

typedef 2   PT_FB_STALL_AFTER;
typedef 6   PT_FB_STALL_CYCLES;
typedef 3000 PT_FB_NO_PROGRESS_LIMIT;

module mkPassthroughFeedback#(Bool end_after_output, UInt#(32) window,
                              Integer n_tiles, Bool offchip_credits)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <-
        replicateM(mkUGSizedFIFOF(n_tiles + 16));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    // The configured ports and shape of the Mamba feedback Bufferize (rank 1,
    // data port 1 in and out, internal token loop on port 0, size_hint 96).
    Integer data_port = 1;
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
        rank: 1,
        data_input_idx: fromInteger(data_port),
        token_output_idx: 0,
        token_input_idx: 0,
        data_output_idx: fromInteger(data_port),
        storage_limit: 65535,
        size_hint: 96,
        evict_priority: tagged Valid 1,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False,
        passthrough: True
    };

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };
    UInt#(32) num_tiles = fromInteger(n_tiles);

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    rule credits;
        rmu.offchip_read_credit_grant(offchip_credits);
        rmu.offchip_write_credit_grant(offchip_credits);
    endrule

    // Nested boundaries must pass through unchanged; the last tile closes the
    // stream at a high level, as the Mamba feedback stream's last tile does.
    function StopToken tile_st(UInt#(32) idx) =
        (idx + 1 == num_tiles) ? 5 : (((idx + 1) % 8 == 0) ? 2 : (((idx + 1) % 4 == 0) ? 1 : 0));
    function TileSt tile_tst(UInt#(32) idx) =
        (idx + 1 == num_tiles) ? 3 : (((idx + 1) % 8 == 0) ? 1 : 0);

    Reg#(Bool)      active        <- mkReg(False);
    Reg#(UInt#(32)) gen_idx       <- mkReg(0);
    Reg#(Bool)      end_sent      <- mkReg(False);
    Reg#(UInt#(32)) end_sent_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_offer_cycle <- mkReg(0);

    Reg#(UInt#(32)) tile_count    <- mkReg(0);
    Reg#(Bool)      saw_end       <- mkReg(False);
    Reg#(UInt#(32)) last_progress <- mkReg(0);
    Reg#(UInt#(32)) last_tile_cycle <- mkReg(0);
    Reg#(UInt#(32)) order_errors  <- mkReg(0);
    Reg#(UInt#(32)) boundary_errors <- mkReg(0);
    Reg#(UInt#(32)) end_errors    <- mkReg(0);

    // Producer. Tiles at one per cycle, limited by the loop window; the End
    // either at once (control) or only after the sink has seen every tile.
    rule produce_tile (active && gen_idx < num_tiles
                       && (window == 0 || gen_idx < tile_count + window));
        in_fifos[data_port].enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile extend(pack(gen_idx)),
                                         tile_st(gen_idx), tile_tst(gen_idx)),
            id: gid }));
        gen_idx <= gen_idx + 1;
        last_offer_cycle <= cycle_ctr;
    endrule

    rule produce_end (active && gen_idx == num_tiles && !end_sent
                      && (!end_after_output || tile_count == num_tiles));
        in_fifos[data_port].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        end_sent <= True;
        end_sent_cycle <= cycle_ctr;
        $display("[cc %0d] producer: End sent after %0d tiles offered, %0d observed",
                 cycle_ctr, gen_idx, tile_count);
    endrule

    // Sink with one early refusal window while a tile is waiting.
    Reg#(Bool)      stall_taken <- mkReg(False);
    Reg#(UInt#(32)) stall_cycle <- mkReg(0);
    Reg#(UInt#(32)) refused_with_tile <- mkReg(0);
    Reg#(UInt#(32)) offered_at_stall <- mkReg(0);
    Bool want_stall_start = !stall_taken && tile_count == fromInteger(valueOf(PT_FB_STALL_AFTER))
                            && out_fifos[data_port].notEmpty;
    Bool stalling = want_stall_start
                    || (stall_taken && cycle_ctr - stall_cycle < fromInteger(valueOf(PT_FB_STALL_CYCLES)));

    (* fire_when_enabled *)
    rule take_stall (want_stall_start);
        stall_taken <= True;
        stall_cycle <= cycle_ctr;
        offered_at_stall <= gen_idx;
        $display("[cc %0d] sink: refusing for %0d cycles after %0d tiles (%0d offered)",
                 cycle_ctr, valueOf(PT_FB_STALL_CYCLES), tile_count, gen_idx);
    endrule

    (* fire_when_enabled *)
    rule count_refusals (stalling && out_fifos[data_port].notEmpty);
        refused_with_tile <= refused_with_tile + 1;
    endrule

    rule drain_data (!stalling && out_fifos[data_port].notEmpty);
        out_fifos[data_port].deq;
        ChannelMessage cm = unpack(out_fifos[data_port].first);
        last_progress <= cycle_ctr;
        if (cm.body matches tagged Tag_EndToken) begin
            if (saw_end || tile_count != num_tiles || !end_sent) begin
                end_errors <= end_errors + 1;
                $display("[cc %0d] BAD END: after %0d of %0d tiles (end_sent=%0d, dup=%0d)",
                         cycle_ctr, tile_count, num_tiles, pack(end_sent), pack(saw_end));
            end
            saw_end <= True;
            $display("[cc %0d] sink: End after %0d tiles", cycle_ctr, tile_count);
        end else if (cm.body matches tagged Tag_Data {.d, .st, .tst}) begin
            if (saw_end || d.Tag_Tile != extend(pack(tile_count))) begin
                order_errors <= order_errors + 1;
                $display("[cc %0d] OUT_OF_ORDER at %0d: got %0d", cycle_ctr, tile_count, d.Tag_Tile);
            end
            if (st != tile_st(tile_count) || tst != tile_tst(tile_count)) begin
                boundary_errors <= boundary_errors + 1;
                $display("[cc %0d] BOUNDARY at %0d: st=%0d t_st=%0d, want %0d/%0d",
                         cycle_ctr, tile_count, st, tst, tile_st(tile_count), tile_tst(tile_count));
            end
            tile_count <= tile_count + 1;
            last_tile_cycle <= cycle_ctr;
        end
    endrule

    // A passthrough emits no token stream on the data port pair used here.
    for (Integer p = 0; p < valueOf(NUM_OUTPUTS); p = p + 1)
        if (p != data_port)
            rule drain_other (out_fifos[p].notEmpty);
                out_fifos[p].deq;
                $display("[cc %0d] UNEXPECTED output on port %0d", cycle_ctr, p);
            endrule
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    Bool stuck = active && !saw_end
                 && cycle_ctr - last_progress > fromInteger(valueOf(PT_FB_NO_PROGRESS_LIMIT));

    mkAutoFSM(seq
        $display("\n===== PMU Passthrough Feedback Test =====");
        $display("%0d tiles, window %0d, off-chip credits %0d, End %s, sink refuses %0d cycles after %0d tiles",
                 num_tiles, window, pack(offchip_credits),
                 end_after_output ? "only after all tiles left data_out (feedback)" : "right after the tiles (control)",
                 valueOf(PT_FB_STALL_CYCLES), valueOf(PT_FB_STALL_AFTER));
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        action endaction
        action
            active <= True;
            last_progress <= cycle_ctr;
        endaction
        await(saw_end || stuck);
        // Let the unit retire the End it just emitted.
        delay(20);
        action
            $display("\n===== RESULTS =====");
            $display("Tiles offered:     %0d / %0d", gen_idx, num_tiles);
            $display("Tiles out:         %0d / %0d", tile_count, num_tiles);
            $display("End sent / seen:   %0d / %0d", pack(end_sent), pack(saw_end));
            $display("Refused cycles with a tile waiting: %0d (tiles offered by then: %0d)",
                     refused_with_tile, offered_at_stall);
            $display("Last tile offered: cycle %0d, last tile out: cycle %0d",
                     last_offer_cycle, last_tile_cycle);
            $display("Order errors:      %0d", order_errors);
            $display("Boundary errors:   %0d", boundary_errors);
            $display("End errors:        %0d", end_errors);
            $display("All outputs End-dequeued: %0d", pack(rmu.all_outputs_end_token_dequeued));
            if (refused_with_tile == 0)
                $display("FAILED (INCONCLUSIVE): the sink never refused a waiting tile, so the bypass never disarmed");
            else if (stuck)
                $display("FAILED: no progress for %0d cycles with %0d of %0d tiles out (End sent: %0d)",
                         valueOf(PT_FB_NO_PROGRESS_LIMIT), tile_count, num_tiles, pack(end_sent));
            else if (order_errors != 0 || boundary_errors != 0 || end_errors != 0)
                $display("FAILED: passthrough did not preserve the stream");
            else
                $display("PASSED");
            Bool passed = refused_with_tile != 0 && !stuck && order_errors == 0
                          && boundary_errors == 0 && end_errors == 0;
            if (passed) test_success(); else test_failure();
        endaction
    endseq);
endmodule

// Unthrottled producer, End only after every tile has left: the Mamba shape.
(* synthesize *)
module mkPMUPassthroughFeedbackTailTest(Empty);
    Empty inner <- mkPassthroughFeedback(True, 0, 64, True);
endmodule

// Two tiles in flight around the loop: every stored tile becomes the tail.
(* synthesize *)
module mkPMUPassthroughFeedbackWindowTest(Empty);
    Empty inner <- mkPassthroughFeedback(True, 2, 64, True);
endmodule

// Control: same stream and stall, End right after the tiles.
(* synthesize *)
module mkPMUPassthroughFeedbackControlTest(Empty);
    Empty inner <- mkPassthroughFeedback(False, 0, 64, True);
endmodule

// The window loop for 1200 tiles, more than the 1024 on-chip frames, with no
// off-chip credits: every frame is the tail once, so this passes only if the
// frames are still freed behind the reader.
(* synthesize *)
module mkPMUPassthroughFeedbackRecycleTest(Empty);
    Empty inner <- mkPassthroughFeedback(True, 2, 1200, False);
endmodule

// Control for the recycle case: same length and no off-chip credits, End at once.
(* synthesize *)
module mkPMUPassthroughFeedbackRecycleControlTest(Empty);
    Empty inner <- mkPassthroughFeedback(False, 0, 1200, False);
endmodule
