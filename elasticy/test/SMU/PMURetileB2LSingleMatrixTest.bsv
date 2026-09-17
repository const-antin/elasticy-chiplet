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

// Isolated repro for GH issue #10 (Inverse Retile PMU stalls out): config_1's
// exact Bufferize/parallel B2L config from RetileBug.bsv (n=8, m=1,
// rows_per_mgroup=2, cols_per_chunk=1, storage_limit=8), fed the exact
// 16-tile input sequence captured from the original failing run's
// interconnect trace (IO (3,9) -> PMU (5,8) port 0).
//
// This isolated the first of two bugs behind the issue: BSV_PMU.bsv's
// parallel (non-accum) "m-group complete" store trigger stamped the raw
// input tile's own end-token straight onto a ref that wasn't necessarily the
// last one needed. With rows_per_mgroup>1 (a second chunk_col sub-block read
// still has to go out over the same port afterward), that premature et=1
// permanently latches src/Handshake/HandshakeOutput.bsv's mkOutputHandshake
// `completed` flag, silently dropping the second ref -- the PMU emits only
// row 0 (8 of 16 tiles) and wedges forever. This harness models that
// generic-port one-shot-completion behavior directly (msg_has_end_token /
// token_port_completed) so the bug -- and the fix -- reproduce here in
// seconds instead of via the ~35-minute full ModernHeteroSystemTest build.
//
// Run with (from the elasticy-asic repo root, with bsc on PATH):
//   LC_ALL=C LANG=C make test_pmu_retile_b2l

typedef 16 NUM_INPUT_TILES;

function Tuple3#(UInt#(32), StopToken, TileSt) pmu_retile_b2l_input(UInt#(5) idx);
    Tuple3#(UInt#(32), StopToken, TileSt) r = tuple3(0, 0, 0);
    case (idx)
        0:  r = tuple3(0,  1, 0);
        1:  r = tuple3(1,  2, 0);
        2:  r = tuple3(2,  1, 0);
        3:  r = tuple3(3,  2, 0);
        4:  r = tuple3(4,  1, 0);
        5:  r = tuple3(5,  2, 0);
        6:  r = tuple3(6,  1, 0);
        7:  r = tuple3(7,  2, 0);
        8:  r = tuple3(8,  1, 0);
        9:  r = tuple3(9,  2, 0);
        10: r = tuple3(10, 1, 0);
        11: r = tuple3(11, 2, 0);
        12: r = tuple3(12, 1, 0);
        13: r = tuple3(13, 2, 0);
        14: r = tuple3(14, 1, 3);
        15: r = tuple3(15, 5, 3);
        default: r = tuple3(0, 0, 0);
    endcase
    return r;
endfunction

module mkPMURetileB2LSingleMatrixTest(Empty);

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

    // config_1 from RetileBug.bsv (m corrected from 2 -> 1: rows_per_mgroup=2
    // already accounts for both rows of this 2x8 matrix within a single
    // m-group -- the compiler invariant is rows_per_mgroup = rows/m, and
    // this retile's actual row count is 2).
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
        $display("[cc %0d] Configured (config_1 from RetileBug.bsv)", cycle_ctr);
    endrule

    Reg#(UInt#(5)) gen_idx <- mkReg(0);
    Reg#(Bool) all_sent <- mkReg(False);

    // Feeds the NUM_INPUT_TILES real tiles, then -- strictly after all of
    // them -- the standalone end-of-stream marker (Tag_EndToken, no inner
    // Data), mirroring how a real upstream stream terminates under the
    // tuple3/Tag_EndToken convention (see BSV_PMU.bsv's module doc).
    rule feed_input (started && !all_sent);
        let idx = gen_idx;
        if (idx == fromInteger(valueOf(NUM_INPUT_TILES))) begin
            in_fifos[0].enq(pack(end_msg));
            all_sent <= True;
            $display("[cc %0d] All %0d input tiles + standalone end token enqueued", cycle_ctr, valueOf(NUM_INPUT_TILES));
        end else begin
            match {.v, .st, .t_st} = pmu_retile_b2l_input(idx);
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

    // src/Handshake/HandshakeOutput.bsv's mkOutputHandshake (the generic
    // per-output-port wrapper every group's ports go through, including this
    // PMU's port 1 self-loop) latches `completed <= True` the first time the
    // standalone end token drains through it (rules detect_end_token /
    // apply_idle_on_drain), and its Idle-state request driver then
    // permanently refuses to issue another outbound request on that port
    // (`if (!completed &&& ...)`) -- the only reset is the reconfigure()
    // method, which isn't called mid-stream. Model that exact one-shot
    // behavior here so a regression reproduces the real deadlock instead of
    // just quietly forwarding every ref regardless of end-of-stream status.
    function Bool msg_has_end_token(ChannelMessageBits bits);
        return channel_message_inner_stream_end(unpack(bits));
    endfunction

    // token_output_idx==token_input_idx==1, and this config's targets route
    // port 1 back to this same PMU's own location -- with repeat_cfg.count==0
    // (not a self-loop repeat), that hop is a real round trip through the
    // interconnect (request/grant/response, then the data flit), not an
    // instant same-cycle wrapper self-loop. Model that with a fixed-latency
    // pipe rather than forwarding same-cycle.
    Integer token_rtt = 20;
    Vector#(20, Reg#(Maybe#(ChannelMessageBits))) token_delay <- replicateM(mkReg(tagged Invalid));
    Reg#(Bool) token_port_completed <- mkReg(False);
    rule token_delay_pipe;
        Maybe#(ChannelMessageBits) incoming = tagged Invalid;
        if (out_fifos[1].notEmpty && !token_port_completed) begin
            incoming = tagged Valid out_fifos[1].first;
            out_fifos[1].deq;
        end else if (out_fifos[1].notEmpty && token_port_completed) begin
            // Matches the real bug: the message is dequeued from the RMU's
            // own output fifo (RMU_TRACE/TOKEN_OUT lines still print) but the
            // handshake wrapper never issues a request for it, so it's
            // silently dropped instead of ever reaching token_input.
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
