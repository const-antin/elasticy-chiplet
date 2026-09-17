import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;

// Reproduces the exact nesting depth in GitHub issue #5 (PMU s2 / config_5 in
// tiny_linear): a non-parallel accumulator with rank=2, accum_rank=3,
// accum_reduces_t_st_level=True, fed a 3-level-nested stream of shape
// [OUTER=4, MID=4(reduced), INNER=4(kept)] -- i.e. 4 outer groups, each made
// of 4 mid-groups (1 fill + 3 accumulate passes) of 4 inner tiles, matching
// the issue's input shape [4,4,4,1,1] -> expected output [4,4,1,1] (16 tiles).
//
// PMUAccumTest.bsv only exercises a SINGLE accum group with no outer level
// above the drain boundary. This test adds the outer level (drain fires
// mid-group-close at st=2 for outer groups 0-2, and at st=3 with et=1 on the
// final outer group) to see whether the PMU's accum drain/refill handoff
// across MULTIPLE drains handles that outer boundary correctly, or produces
// the ragged/stalled behavior reported in the issue.
module mkPMUAccumMultiGroupTest(Empty);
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

    // Exactly PMU s2 / config_5's Tag_Bufferize from issue #5, modulo
    // storage_limit (bumped so all 4 outer-group sub-pieces fit on-chip).
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 10,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Valid 3,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False
    };

    Tile tile_fill  = scalar_to_tile(unpack(16'h3F80));  // 1.0
    Tile tile_accum = scalar_to_tile(unpack(16'h4000));  // 2.0
    Tile expected_sum = scalar_to_tile(unpack(16'h40E0)); // 1.0 + 2.0*3 = 7.0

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
                out_m.body = tagged Tag_Data tuple4(tagged Tag_Ref tuple2(ref_val, True), st, end_tok, t_st);
                in_fifos[1].enq(pack(out_m));
                $display("[cycle %0d] TOKEN LOOP: ref back with dealloc, st=%0d", cycle_ctr, st);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            // Forward the token stream's end so the read side emits its own
            // marker on the data output.
            in_fifos[1].enq(raw);
            $display("[cycle %0d] TOKEN LOOP: end marker forwarded", cycle_ctr);
        end
    endrule

    Reg#(UInt#(32)) match_count <- mkReg(0);
    Reg#(UInt#(32)) st1_count <- mkReg(0);
    Reg#(UInt#(32)) st2_count <- mkReg(0);
    Reg#(Bool) saw_end <- mkReg(False);
    Reg#(UInt#(32)) end_after_tile_count <- mkReg(0);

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
                end else
                    $display("  MISMATCH: expected %h got %h", expected_sum, t);
                if (st == 1) st1_count <= st1_count + 1;
                if (st == 2) st2_count <= st2_count + 1;
            end
        end else if (channel_message_inner_stream_end(m)) begin
            saw_end <= True;
            end_after_tile_count <= drain_count;
            $display("[cycle %0d] DATA OUT: standalone end token after %0d tiles",
                     cycle_ctr, drain_count);
        end
    endrule

    Reg#(UInt#(32)) o_idx <- mkReg(0);
    Reg#(UInt#(32)) m_idx <- mkReg(0);
    Reg#(UInt#(32)) i_idx <- mkReg(0);

    mkAutoFSM(seq
        $display("\n===== PMU Multi-Group Accum Test (issue #5 nesting) =====");
        $display("Config: rank=2, accum_rank=3, accum_reduces_t_st_level=True");
        $display("Input: 4 outer x 4 mid(reduced) x 4 inner(kept) = 64 tiles");
        $display("Expected output: 4 outer x 4 inner = 16 tiles, all = 7.0, last et=1");

        action
            my_id <= tagged Valid gid;
            pmu_unit.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured.", cycle_ctr);

        for (o_idx <= 0; o_idx < 4; o_idx <= o_idx + 1) seq
            for (m_idx <= 0; m_idx < 4; m_idx <= m_idx + 1) seq
                for (i_idx <= 0; i_idx < 4; i_idx <= i_idx + 1) action
                    Tile v = (m_idx == 0) ? tile_fill : tile_accum;
                    Bool last_inner = (i_idx == 3);
                    Bool last_mid   = (m_idx == 3);
                    Bool last_outer = (o_idx == 3);
                    StopToken st = !last_inner ? 0
                                   : (!last_mid ? 1
                                      : (!last_outer ? 2 : 3));
                    in_fifos[0].enq(pack(make_tile_msg(v, st)));
                    $display("[cycle %0d] IN o=%0d m=%0d i=%0d val=%h st=%0d",
                             cycle_ctr, o_idx, m_idx, i_idx, v, st);
                endaction
            endseq
        endseq

        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cycle %0d] Sent standalone end token", cycle_ctr);
        endaction

        $display("[cycle %0d] All 64 input tiles sent. Waiting for output...", cycle_ctr);

        while (drain_count < 16 && cycle_ctr < 5000)
            noAction;
        while (!saw_end && cycle_ctr < 5000)
            noAction;

        $display("\n===== RESULTS =====");
        $display("Data out count: %0d (expected 16)", drain_count);
        $display("Matching (7.0) tiles: %0d (expected 16)", match_count);
        $display("st==1 count: %0d (expected 3 -- 3 non-final outer groups, each drains to output st=2-1=1)", st1_count);
        $display("st==2 count: %0d (expected 1 -- final outer group drains to output st=3-1=2)", st2_count);
        $display("End marker seen: %0d after %0d tiles (expected 1 after 16)",
                 saw_end, end_after_tile_count);
        if (drain_count == 16 && match_count == 16 && st1_count == 3 && st2_count == 1
            && saw_end && end_after_tile_count == 16)
            $display("PASSED");
        else
            $display("FAILED");
        $display("Final cycle: %0d", cycle_ctr);
    endseq);
endmodule
