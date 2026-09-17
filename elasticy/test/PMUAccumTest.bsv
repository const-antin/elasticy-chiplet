import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;


module mkPMUAccumTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu_unit <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    Reg#(UInt#(32)) drain_count <- mkReg(0);

    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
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
        storage_limit: 10,
        evict_priority: tagged Valid 4,
        // accum_rank=3 (buffer.rs convention): collapse the level-2 axis -- the
        // fill sub-piece closes at st=1 and the reduce drains at st=2, matching
        // the input below. (Was accum_rank=2 under the old drain-at-rank
        // convention; bumped +1 when the non-parallel accum was aligned to
        // buffer.rs: drain at max(ar-1,1), sub-piece rewind at max(ar-2,0).)
        accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
        parallel: tagged Invalid, accum_reduces_t_st_level: False, token_promotes_t_st_level: False
    };

    Tile tile_fill = scalar_to_tile(unpack(16'h3F80));
    Tile tile_accum = scalar_to_tile(unpack(16'h4000));
    Tile expected_sum = scalar_to_tile(unpack(16'h4040));

    function ChannelMessage make_tile_msg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile t, st, et, 0),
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
            let {inner_data, st, end_tok, t_st} = inner_tuple;
            if (inner_data matches tagged Tag_Ref .r) begin
                Ref_Inner ref_val = tpl_1(r);
                ChannelMessage out_m = m;
                out_m.body = tagged Tag_Data tuple4(tagged Tag_Ref tuple2(ref_val, True), 0, end_tok, t_st);
                in_fifos[1].enq(pack(out_m));
                $display("[cycle %0d] TOKEN LOOP: ref back with dealloc, st=%0d", cycle_ctr, st);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            // The read side needs the token stream's end to emit its own marker
            // on the data output, so forward it rather than dropping it.
            in_fifos[1].enq(raw);
            $display("[cycle %0d] TOKEN LOOP: end marker forwarded", cycle_ctr);
        end
    endrule

    Reg#(UInt#(32)) match_count <- mkReg(0);

    Reg#(Bool) saw_end <- mkReg(False);

    // Only real tiles advance drain_count: the standalone end marker is its own
    // message on this port, and counting it would both inflate the total and let
    // the wait loop below finish before the last tile arrived.
    rule drain_data_out (out_fifos[1].notEmpty);
        let raw = out_fifos[1].first;
        out_fifos[1].deq;
        ChannelMessage m = unpack(raw);
        drain_count <= drain_count + 1;
        if (m.body matches tagged Tag_Data {.inner_data, .st, .end_tok, .*}) begin
            if (inner_data matches tagged Tag_Tile .t) begin
                drain_count <= drain_count + 1;
                $display("[cycle %0d] DATA OUT #%0d: st=%0d tile=%h", cycle_ctr, drain_count, st, t);
                if (t == expected_sum) begin
                    match_count <= match_count + 1;
                    $display("  OK: matches expected 3.0");
                end else
                    $display("  MISMATCH: expected %h got %h", expected_sum, t);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            saw_end <= True;
            $display("[cycle %0d] DATA OUT: standalone end token after %0d tiles",
                     cycle_ctr, drain_count);
        end
    endrule

    mkAutoFSM(seq
        $display("\n===== PMU Multi-Tile Accum Test =====");
        $display("Config: rank=1, accum_rank=3, data_in=0, token_out=0, token_in=1, data_out=1");
        $display("Fill: 4 tiles of 1.0 (st=0,0,0,1)");
        $display("Accum+Drain: 4 tiles of 2.0 (st=0,0,0,2)");
        $display("Expected: 4 output tiles of 3.0");

        action
            my_id <= tagged Valid gid;
            let _s <- pmu_unit.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured.", cycle_ctr);

        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 0)));
            $display("[cycle %0d] FILL tile 0 (1.0), st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 0)));
            $display("[cycle %0d] FILL tile 1 (1.0), st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 0)));
            $display("[cycle %0d] FILL tile 2 (1.0), st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_fill, 1)));
            $display("[cycle %0d] FILL tile 3 (1.0), st=1 (group boundary)", cycle_ctr); endaction

        $display("[cycle %0d] Fill complete. Sending accum+drain group...", cycle_ctr);

        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 0)));
            $display("[cycle %0d] ACCUM tile 0 (2.0), st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 0)));
            $display("[cycle %0d] ACCUM tile 1 (2.0), st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 0)));
            $display("[cycle %0d] ACCUM tile 2 (2.0), st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_accum, 2)));
            $display("[cycle %0d] DRAIN tile 3 (2.0), st=2 (accum_rank trigger)", cycle_ctr); endaction

        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cycle %0d] Sent standalone end token", cycle_ctr);
        endaction

        $display("[cycle %0d] All tiles sent. Waiting for output...", cycle_ctr);

        while (drain_count < 4 && cycle_ctr < 2000)
            noAction;
        while (!saw_end && cycle_ctr < 2000)
            noAction;

        $display("\n===== RESULTS =====");
        $display("Data out count: %0d (expected 4)", drain_count);
        $display("Matching tiles: %0d (expected 4)", match_count);
        $display("End marker seen: %0d (expected 1)", saw_end);
        if (drain_count == 4 && match_count == 4 && saw_end)
            $display("PASSED");
        else
            $display("FAILED");
        $display("Final cycle: %0d", cycle_ctr);
    endseq);
endmodule
