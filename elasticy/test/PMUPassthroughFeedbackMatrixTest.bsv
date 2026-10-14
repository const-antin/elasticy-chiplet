import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import RegFile::*;
import ConfigReg::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;
import PMUTypes::*;
import GetPut::*;

// Passthrough Bufferize on a feedback path (GH #80): parameterized matrix.
//
// A passthrough bufferize is a cut-through FIFO: every tile must leave as soon
// as the output accepts it. After its bypass has disarmed, the PMU used to hold
// its newest stored tile until the data_in End arrived. On a Scan feedback path
// the End is produced only after the consumer has seen every tile, so the
// held tile deadlocks the loop. This harness models that consumer.
// PMUPassthroughFeedbackTest.bsv covers the reported shapes; this one sweeps
// windows, input gaps, repeated stalls and End timing around them.
//
// One build runs every scenario. Parameters are binary plusargs, +<name>_<bit>
// with a two-digit bit index; test/run_pmu_passthrough_feedback_matrix.py
// builds the flags. Every name has a distinct prefix because Bluesim matches plusargs by
// prefix.
//
//   tiles     tiles in the stream
//   free      tiles the producer may send before it waits on the output
//   window    after that, at most this many tiles outstanding (0: no limit).
//             free == window models a Select with `window` contexts; the
//             first round is initial state, later tiles each need one
//             feedback tile.
//   stallat   the sink refuses `stalllen` cycles once this many tiles are out
//   stalllen  and a tile is waiting, which forces a beat into the PMU and so
//             disarms the bypass (0: never)
//   stallevery  repeat that stall every this many tiles out (0: once)
//   burst     tiles per input burst (0: continuous)
//   gap       idle cycles between bursts
//   vary      burst sizes cycle 1..burst so held tiles land at every frame
//   endfb     send the End only after every tile is out (the feedback case);
//             otherwise right after the last tile is sent
//   enddly    extra cycles before the End
//   nooc      withhold off-chip credits, so a stream longer than on-chip
//             storage finishes only if frames are freed behind the reader
//
// The input FIFO is unguarded and deeper than any stream, and the producer is
// gated on its own counters, for the reasons given in
// PMUPassthroughThroughputTest.bsv.

typedef 2100 FB_INPUT_DEPTH;
typedef 3000 FB_NO_PROGRESS_LIMIT;
typedef 200000 FB_DEADLINE;

// Bluesim matches plusargs by prefix; see the header.
function ActionValue#(UInt#(16)) plusargBits(String name) = actionvalue
    UInt#(16) value = 0;
    for (Integer i = 0; i < 16; i = i + 1) begin
        Bool set <- $test$plusargs(name + "_" + (i < 10 ? "0" : "") + integerToString(i));
        if (set) value = value | (1 << i);
    end
    return value;
endactionvalue;

(* synthesize *)
module mkPMUPassthroughFeedbackMatrixTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) in_fifos <-
        replicateM(mkUGSizedFIFOF(valueOf(FB_INPUT_DEPTH)));
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let rmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, replicate(False));

    Reg#(UInt#(32)) cycle <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle <= cycle + 1;
    endrule

    Reg#(Bool) p_nooc <- mkReg(False);
    rule credits;
        rmu.offchip_read_credit_grant(!p_nooc);
        rmu.offchip_write_credit_grant(!p_nooc);
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    Reg#(UInt#(16)) p_bound <- mkReg(0);

    // The Mamba carry buffer from GH #80: data on port 1, token self-loop on 0.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
        size_hint: 96,
        passthrough: True,
        rank: 1,
        data_input_idx: 1,
        token_input_idx: 0,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: p_bound == 0 ? 65535 : (32'h80000000 + zeroExtend(p_bound)),
        evict_priority: tagged Invalid,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    Reg#(UInt#(16)) p_tiles    <- mkReg(0);
    Reg#(UInt#(16)) p_free     <- mkReg(0);
    Reg#(UInt#(16)) p_window   <- mkReg(0);
    Reg#(UInt#(16)) p_stallat  <- mkReg(0);
    Reg#(UInt#(16)) p_stalllen <- mkReg(0);
    Reg#(UInt#(16)) p_stallevery <- mkReg(0);
    Reg#(UInt#(16)) p_burst    <- mkReg(0);
    Reg#(UInt#(16)) p_gap      <- mkReg(0);
    Reg#(Bool)      p_vary     <- mkReg(False);
    Reg#(Bool)      p_endfb    <- mkReg(False);
    Reg#(UInt#(16)) p_enddly   <- mkReg(0);

    UInt#(32) n_tiles = extend(p_tiles);

    // Stop levels: st=1 closes every 8 tiles, the final tile closes at 2.
    function StopToken stopFor(UInt#(32) idx) =
        idx + 1 == n_tiles ? 2 : ((idx + 1) % 8 == 0 ? 1 : 0);

    // ---------------- producer ----------------
    Reg#(Bool)      gen_active <- mkReg(False);
    Reg#(UInt#(32)) gen_idx    <- mkReg(0);
    Reg#(UInt#(16)) burst_left <- mkReg(0);
    Reg#(UInt#(16)) burst_idx  <- mkReg(0);
    Reg#(UInt#(16)) gap_left   <- mkReg(0);
    Reg#(Bool)      end_sent   <- mkReg(False);
    Reg#(UInt#(16)) end_wait   <- mkReg(0);
    RegFile#(UInt#(11), UInt#(32)) sent_cycle <- mkRegFileFull;

    Reg#(UInt#(32)) out_count <- mkConfigReg(0);

    UInt#(16) next_burst = p_vary && p_burst != 0 ? (burst_idx % p_burst) + 1 : p_burst;
    Bool window_open = gen_idx < extend(p_free) || p_window == 0
                       || gen_idx < out_count + extend(p_window);
    Bool end_trigger = p_endfb ? out_count == n_tiles : gen_idx == n_tiles;

    rule produce (gen_active && !end_sent);
        if (gap_left > 0) begin
            gap_left <= gap_left - 1;
        end else if (gen_idx < n_tiles) begin
            if (window_open) begin
                Tile data = extend(pack(gen_idx));
                in_fifos[1].enq(pack(ChannelMessage {
                    body: tagged Tag_Data tuple3(tagged Tag_Tile data, stopFor(gen_idx), 3),
                    id: gid }));
                sent_cycle.upd(truncate(gen_idx), cycle);
                gen_idx <= gen_idx + 1;
                if (p_burst != 0) begin
                    UInt#(16) left = burst_left == 0 ? next_burst : burst_left;
                    // No gap after the last tile: enddly alone times the End.
                    if (left == 1 && gen_idx + 1 < n_tiles) begin
                        gap_left <= p_gap;
                        burst_idx <= burst_idx + 1;
                    end
                    burst_left <= left - 1;
                end
            end
        end else if (end_trigger) begin
            if (end_wait == p_enddly) begin
                in_fifos[1].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
                end_sent <= True;
                $display("[cc %0d] END sent (tiles out %0d)", cycle, out_count);
            end else
                end_wait <= end_wait + 1;
        end
    endrule

    // Mamba's token self-loop. A passthrough emits no tokens, so this should
    // never carry anything.
    Reg#(UInt#(32)) unexpected_tokens <- mkReg(0);
    rule token_loopback (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        unexpected_tokens <= unexpected_tokens + 1;
        $display("[cc %0d] UNEXPECTED token_out under passthrough", cycle);
    endrule

    // ---------------- sink ----------------
    // Config registers: stall_control reads the output FIFO before sink
    // dequeues it, so sink must not also be ordered after stall_control's
    // writes, or the always-firing stall_control starves it.
    Reg#(UInt#(32)) stall_next <- mkConfigReg(0);
    Reg#(UInt#(16)) stall_left <- mkConfigReg(0);
    Reg#(UInt#(32)) stalls     <- mkReg(0);
    Bool stall_begin = p_stallat != 0 && stall_left == 0
                       && out_count >= stall_next && out_fifos[1].notEmpty;
    Bool sink_ready = !stall_begin && stall_left == 0;

    (* fire_when_enabled, no_implicit_conditions *)
    rule stall_control;
        if (stall_begin) begin
            stall_next <= p_stallevery == 0 ? maxBound : out_count + extend(p_stallevery);
            stall_left <= p_stalllen - 1;
            stalls <= stalls + 1;
            $display("[cc %0d] SINK STALL for %0d cycles after %0d tiles",
                     cycle, p_stalllen, out_count);
        end else if (stall_left > 0)
            stall_left <= stall_left - 1;
    endrule

    Reg#(Bool)      saw_end         <- mkReg(False);
    Reg#(UInt#(32)) end_cycle       <- mkReg(0);
    Reg#(UInt#(32)) first_out_cycle <- mkReg(0);
    Reg#(UInt#(32)) last_out_cycle  <- mkReg(0);
    Reg#(UInt#(32)) last_progress   <- mkReg(0);
    Reg#(UInt#(32)) max_latency     <- mkReg(0);
    Reg#(UInt#(32)) total_latency   <- mkReg(0);
    Reg#(UInt#(32)) last_latency    <- mkReg(0);
    Reg#(UInt#(32)) timing_digest   <- mkReg(0);
    Reg#(UInt#(32)) order_errors    <- mkReg(0);
    Reg#(UInt#(32)) boundary_errors <- mkReg(0);
    Reg#(UInt#(32)) protocol_errors <- mkReg(0);

    rule sink (sink_ready && out_fifos[1].notEmpty);
        out_fifos[1].deq;
        last_progress <= cycle;
        ChannelMessage cm = unpack(out_fifos[1].first);
        if (cm.body matches tagged Tag_EndToken) begin
            if (saw_end || out_count != n_tiles) begin
                protocol_errors <= protocol_errors + 1;
                $display("[cc %0d] END out after only %0d of %0d tiles", cycle, out_count, n_tiles);
            end
            saw_end <= True;
            end_cycle <= cycle;
        end else if (cm.body matches tagged Tag_Data {.d, .st, .tst}) begin
            if (saw_end || out_count >= n_tiles) begin
                protocol_errors <= protocol_errors + 1;
                $display("[cc %0d] EXTRA tile after the stream", cycle);
            end else begin
                if (d.Tag_Tile != extend(pack(out_count))) begin
                    order_errors <= order_errors + 1;
                    if (order_errors < 20)
                        $display("[cc %0d] OUT_OF_ORDER at %0d: got %0d", cycle, out_count, d.Tag_Tile);
                end
                if (st != stopFor(out_count) || tst != 3)
                    boundary_errors <= boundary_errors + 1;
                UInt#(32) latency = cycle - sent_cycle.sub(truncate(out_count));
                if (latency > max_latency) max_latency <= latency;
                total_latency <= total_latency + latency;
                last_latency <= latency;
                // Order-sensitive digest of output timing, so two runs can be
                // compared cycle for cycle.
                timing_digest <= (timing_digest * 31) + cycle;
                if (out_count == 0) first_out_cycle <= cycle;
                last_out_cycle <= cycle;
                out_count <= out_count + 1;
            end
        end
    endrule

    // Drain the unused ports.
    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    Reg#(UInt#(32)) start_cycle <- mkReg(0);
    Bool finished = saw_end && out_count == n_tiles;
    Bool stuck = cycle - last_progress > fromInteger(valueOf(FB_NO_PROGRESS_LIMIT));

    mkAutoFSM(seq
        action
            let tiles    <- plusargBits("tiles");
            let free     <- plusargBits("free");
            let window   <- plusargBits("window");
            let stallat  <- plusargBits("stallat");
            let stalllen <- plusargBits("stalllen");
            let stallevery <- plusargBits("stallevery");
            let burst    <- plusargBits("burst");
            let gap      <- plusargBits("gap");
            let vary     <- plusargBits("vary");
            let endfb    <- plusargBits("endfb");
            let enddly   <- plusargBits("enddly");
            let nooc     <- plusargBits("nooc");
            let bound    <- plusargBits("bound");
            p_bound <= bound;
            p_tiles <= tiles; p_free <= free; p_window <= window;
            p_stallat <= stallat; p_stalllen <= stalllen; p_stallevery <= stallevery;
            stall_next <= extend(stallat);
            p_burst <= burst; p_gap <= gap; p_vary <= vary != 0;
            p_endfb <= endfb != 0; p_enddly <= enddly; p_nooc <= nooc != 0;
            $display("CASE tiles=%0d free=%0d window=%0d stallat=%0d stalllen=%0d stallevery=%0d burst=%0d gap=%0d vary=%0d endfb=%0d enddly=%0d nooc=%0d",
                     tiles, free, window, stallat, stalllen, stallevery, burst, gap, vary, endfb, enddly, nooc);
            if (tiles == 0 || tiles > 2000 || (stallat != 0 && stalllen == 0)) begin
                $display("FAILED: invalid case parameters");
                $finish(1);
            end
        endaction
        // Configure before producing: an unconfigured RMU forwards port 1
        // straight to its output instead of treating it as data_in.
        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
            start_cycle <= cycle;
            last_progress <= cycle;
        endaction
        // The PMU applies the configuration later and holds every lane until
        // then. Producing earlier would queue the stream ahead of it and hide
        // the gaps and stalls under test.
        await(!rmu.configuration_pending);
        action gen_active <= True; endaction

        while (!finished && !stuck && cycle < fromInteger(valueOf(FB_DEADLINE)))
            noAction;

        action
            rmu.print_stats();
            $display("\n===== RESULTS =====");
            $display("Tiles out:        %0d / %0d", out_count, n_tiles);
            $display("Tiles sent:       %0d", gen_idx);
            $display("End sent:         %0d", pack(end_sent));
            $display("End out:          %0d (cycle %0d)", pack(saw_end), end_cycle);
            $display("Configured at:    cycle %0d", start_cycle);
            $display("First tile out:   cycle %0d", first_out_cycle);
            $display("Last tile out:    cycle %0d", last_out_cycle);
            $display("Max latency:      %0d", max_latency);
            $display("Total latency:    %0d", total_latency);
            $display("Last latency:     %0d", last_latency);
            $display("Sink stalls:      %0d", stalls);
            $display("Timing digest:    %0d", timing_digest);
            $display("Order errors:     %0d", order_errors);
            $display("Boundary errors:  %0d", boundary_errors);
            $display("Protocol errors:  %0d", protocol_errors);
            $display("Unexpected tokens: %0d", unexpected_tokens);
            if (!finished)
                $display("FAILED: no progress for %0d cycles with %0d of %0d tiles out (End sent: %0d)",
                         cycle - last_progress, out_count, n_tiles, pack(end_sent));
            else if (order_errors != 0 || boundary_errors != 0
                     || protocol_errors != 0 || unexpected_tokens != 0)
                $display("FAILED: passthrough did not preserve the stream");
            else
                $display("PASSED");
            $finish(0);
        endaction
    endseq);
endmodule
