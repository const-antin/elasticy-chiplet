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

// Follow-up repro for GH issue #10: two independent 2x8 matrices (config_1's
// exact B2L config from RetileBug.bsv, m=1) streamed back-to-back through the
// SAME PMU instance. Once PMURetileB2LSingleMatrixTest.bsv's port-closing bug
// was fixed, a real full-system run (4 repeated matrices via an outer
// broadcast dimension on the AR_Linear reader) showed matrix 1 complete
// correctly but matrix 2's store stall after only 3 of its 8 heads (6 of 16
// tiles) -- a second, independent bug. This harness isolates that with just
// two matrices and no outer-dimension stop-token complexity at all.
//
// Root cause: src/SCU/elements/ReconfigurableMemoryUnit.bsv's storage
// admission counter (rank_count_r) spends one credit per raw input row
// (dequeue_data_tile's pw_rank_inc, once per rank-boundary pair -- 8 times
// per matrix here) but only refunds one credit per dealloc-flagged ref
// arriving on the token conduit (dequeue_and_pass's dec_rank). A plain
// bufferize sends one such ref per row (exact 1:1), but this parallel B2L
// config batches all 8 rows behind just 2 refs (the m-group trigger + one
// chunk_col-advance continuation), so credit drains ~4x faster than it's
// refunded and never recovers -- matrix 2 wedges partway through storing once
// the accumulated deficit exceeds storage_limit.
//
// Run with (from the elasticy-asic repo root, with bsc on PATH):
//   LC_ALL=C LANG=C make test_pmu_retile_b2l_multi

typedef 32 NUM_INPUT_TILES;

function Tuple3#(UInt#(32), StopToken, TileSt) pmu_retile_b2l_multi_input(UInt#(6) idx);
    UInt#(4) j = truncate(idx % 16); // position within this matrix (0..15)
    UInt#(32) v = extend(idx);
    StopToken st = (j == 15) ? 5 : ((j % 2 == 0) ? 1 : 2);
    TileSt t_st = (j >= 14) ? 3 : 0;
    return tuple3(v, st, t_st);
endfunction

module mkPMURetileB2LMultiMatrixTest(Empty);

    Vector#(NUM_INPUTS,  FIFOF#(ChannelMessageBits)) in_fifos  <- replicateM(mkFIFOF);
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

    // Exact (fixed) config_1 from RetileBug.bsv: n=8, m=1, rows_per_mgroup=2,
    // cols_per_chunk=1, storage_limit=8 -- deliberately left at its original
    // (structurally minimal) value to validate the credit-refund fix rather
    // than just working around it by over-provisioning storage.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_output_idx: 1,
        token_input_idx: 1,
        data_output_idx: 2,
        storage_limit: 8,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Valid ParallelConfig {
            n: 8, m: 1, rows_per_mgroup: 2, cols_per_chunk: 1, mode: Blocked_To_Linear
        },
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile(UInt#(32) v, StopToken st, TileSt t_st);
        Tile data = extend(pack(v));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, t_st),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(Bool) started <- mkReg(False);
    rule do_configure (!started);
        started <= True;
        my_id <= tagged Valid gid;
        rmu.set_new_config(tagged Valid buf_cfg);
        $display("[cc %0d] Configured (config_1, two matrices back-to-back)", cycle_ctr);
    endrule

    Reg#(UInt#(6)) gen_idx <- mkReg(0);
    Reg#(Bool) all_sent <- mkReg(False);

    // Feeds both matrices' real tiles, then -- strictly after all of them --
    // the standalone end-of-stream marker, mirroring how a real upstream
    // stream terminates under the tuple3/Tag_EndToken convention (see
    // BSV_PMU.bsv's module doc).
    rule feed_input (started && !all_sent);
        let idx = gen_idx;
        if (idx == fromInteger(valueOf(NUM_INPUT_TILES))) begin
            in_fifos[0].enq(pack(end_msg));
            all_sent <= True;
            $display("[cc %0d] All %0d input tiles + standalone end token enqueued", cycle_ctr, valueOf(NUM_INPUT_TILES));
        end else begin
            match {.v, .st, .t_st} = pmu_retile_b2l_multi_input(idx);
            in_fifos[0].enq(pack(make_tile(v, st, t_st)));
            gen_idx <= idx + 1;
        end
    endrule

    Vector#(16, Reg#(UInt#(32))) hist <- replicateM(mkReg(0));
    Reg#(UInt#(32)) tile_count <- mkReg(0);
    Reg#(UInt#(32)) end_count <- mkReg(0);

    rule drain_data (out_fifos[2].notEmpty);
        out_fifos[2].deq;
        ChannelMessage cm = unpack(out_fifos[2].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .t_st}
            &&& d matches tagged Tag_Tile .tile_data) begin
            UInt#(32) v = unpack(truncate(pack(tile_data)));
            $display("OUT[%0d] cc=%0d value=%0d stop=%0d t_st=%0d", tile_count, cycle_ctr, v, st, t_st);
            tile_count <= tile_count + 1;
            hist[st] <= hist[st] + 1;
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("OUT cc=%0d STANDALONE END TOKEN (after %0d tiles so far)", cycle_ctr, tile_count);
            end_count <= end_count + 1;
        end
    endrule

    // Same one-shot completed-latch model as PMURetileB2LSingleMatrixTest.bsv
    // (matches src/Handshake/HandshakeOutput.bsv's mkOutputHandshake), kept
    // here so this harness still faithfully mirrors the real port behavior
    // even though it's no longer expected to fire after the BSV_PMU.bsv fix.
    function Bool msg_has_end_token(ChannelMessageBits bits);
        return channel_message_inner_stream_end(unpack(bits));
    endfunction

    Integer token_rtt = 20;
    Vector#(20, Reg#(Maybe#(ChannelMessageBits))) token_delay <- replicateM(mkReg(tagged Invalid));
    Reg#(Bool) token_port_completed <- mkReg(False);
    rule token_delay_pipe;
        Maybe#(ChannelMessageBits) incoming = tagged Invalid;
        if (out_fifos[1].notEmpty && !token_port_completed) begin
            incoming = tagged Valid out_fifos[1].first;
            out_fifos[1].deq;
        end else if (out_fifos[1].notEmpty && token_port_completed) begin
            out_fifos[1].deq;
            $display("[cc %0d] TOKEN_OUT on port 1 DROPPED -- output port already completed (et==1 latch)", cycle_ctr);
        end
        for (Integer i = token_rtt - 1; i > 0; i = i - 1)
            token_delay[i] <= token_delay[i - 1];
        token_delay[0] <= incoming;
        if (token_delay[token_rtt - 1] matches tagged Valid .msg) begin
            in_fifos[1].enq(msg);
            $display("[cc %0d] TOKEN_OUT on port 1, delivered to token_input after %0d-cycle RTT", cycle_ctr, token_rtt);
            if (msg_has_end_token(msg))
                token_port_completed <= True;
        end
    endrule

    for (Integer p = 0; p < 4; p = p + 1) begin
        if (p != 1 && p != 2) begin
            rule drain_unused_port (out_fifos[p].notEmpty);
                out_fifos[p].deq;
            endrule
        end
    end

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    function Action print_summary();
        action
            $display("\n===== RESULTS =====");
            $display("input tiles:  %0d", valueOf(NUM_INPUT_TILES));
            $display("output tiles: %0d", tile_count);
            $display("end tokens seen on data_out: %0d", end_count);
            $display("stop-token histogram (value:count):");
            for (Integer s = 0; s < 16; s = s + 1)
                if (hist[s] > 0)
                    $display("  %0d: %0d", s, hist[s]);
        endaction
    endfunction

    rule check_done (all_sent && rmu.all_outputs_end_token_dequeued());
        print_summary();
        $display("STATUS: COMPLETED (all_outputs_end_token_dequeued)");
        $finish(0);
    endrule

    rule timeout (cycle_ctr > 50000);
        print_summary();
        UInt#(32) tiles_sent = all_sent ? fromInteger(valueOf(NUM_INPUT_TILES)) : extend(gen_idx);
        $display("input tiles sent so far: %0d / %0d", tiles_sent, valueOf(NUM_INPUT_TILES));
        $display("STATUS: HARD TIMEOUT at cycle %0d -- possible deadlock", cycle_ctr);
        $finish(1);
    endrule

endmodule
