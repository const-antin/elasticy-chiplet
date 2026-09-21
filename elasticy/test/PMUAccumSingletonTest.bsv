import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;

// Regression test for the accumulating-PMU singleton-reduction bug.
//
// PMUs s11/s13 in elasticy_attention_layernorm are
//   Bufferize { rank: 2, accum_rank: 3, accum_reduces_t_st_level: True }
// i.e. logical-dim reducers. A non-singleton accumulation (size>1 reduced
// axis) collapses the reduced level via phase7_accum_drain_{req,rsp} (st ->
// st - accum_rank + 2; t_st -> t_st - 1). A *singleton* reduced axis (one
// sub-piece) must collapse the SAME way. But the BSV PMU implements
// fill -> (RMW) -> drain, and the reducing drain is gated on rg_accum_filled,
// which is only set when a fill sub-piece COMPLETES with st < accum_rank. A
// singleton's lone sub-piece terminates with st >= accum_rank, so the fill
// never completes, the drain never fires, and the terminator falls through the
// plain store path with t_st UNREDUCED -> the singleton dimension survives
// (observed [1,2,16,1,2,2] instead of [1,2,16,2,2]).
//
// Reference is the non-singleton drain behavior (NOT dfsim): the fix makes the
// store path apply the identical reduction. This test drives the singleton
// group and asserts the terminator's logical level is reduced (t_st 1 -> 0),
// matching what the drain path does to a size>1 reduced axis.
module mkPMUAccumSingletonTest(Empty);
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

    // Exactly the s11/s13 config: rank=2, accum_rank=3, reduces a logical dim.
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
        repeat_cfg: RepeatConfig { count: 0, rank: 0, promotes: False },
        parallel: tagged Invalid, accum_reduces_t_st_level: True, token_promotes_t_st_level: False
    };

    Tile tile_val = scalar_to_tile(unpack(16'h3F80)); // 1.0

    // The terminating tile of the singleton group carries t_st = 1 (it closes
    // exactly one logical level: the reduced singleton). After reduction that
    // level must disappear -> expected terminating output t_st = 0.
    TileSt term_in_t_st = 1;
    TileSt expected_term_t_st = 0;

    function ChannelMessage make_tile_msg(Tile t, StopToken st, TileSt t_st);
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile t, st, 0, t_st),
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
            in_fifos[1].enq(raw);
            $display("[cycle %0d] TOKEN LOOP: end marker forwarded", cycle_ctr);
        end
    endrule

    // Capture the most-recent data-out tile's st / t_st: after the chunk has
    // fully drained, these hold the terminating tile's values.
    Reg#(StopToken) last_out_st  <- mkReg(0);
    Reg#(TileSt)    last_out_t_st <- mkReg(0);
    Reg#(Bool)      saw_end <- mkReg(False);

    rule drain_data_out (out_fifos[1].notEmpty);
        let raw = out_fifos[1].first;
        out_fifos[1].deq;
        ChannelMessage m = unpack(raw);
        drain_count <= drain_count + 1;
        if (m.body matches tagged Tag_Data {.inner_data, .st, .end_tok, .t_st}) begin
            if (inner_data matches tagged Tag_Tile .t) begin
                drain_count <= drain_count + 1;
                last_out_st  <= st;
                last_out_t_st <= t_st;
                $display("[cycle %0d] DATA OUT #%0d: st=%0d t_st=%0d tile=%h", cycle_ctr, drain_count, st, t_st, t);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            saw_end <= True;
            $display("[cycle %0d] DATA OUT: standalone end token after %0d tiles",
                     cycle_ctr, drain_count);
        end
    endrule

    mkAutoFSM(seq
        $display("\n===== PMU Accum Singleton-Reduction Test =====");
        $display("Config: rank=2, accum_rank=3, accum_reduces_t_st_level=True");
        $display("Single accumulation group (one sub-piece), terminator st=3 t_st=1.");
        $display("Expected: drained terminator t_st reduced to %0d (singleton level collapsed).", expected_term_t_st);

        action
            my_id <= tagged Valid gid;
            let _s <- pmu_unit.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured.", cycle_ctr);

        // The lone sub-piece: inner tiles at st=0, then the group terminator
        // that closes the reduced singleton at st=accum_rank (3). There is NO
        // st==2 (rank) fill boundary before it, so the buggy BSV never marks
        // the fill complete and never takes the reducing drain path.
        action in_fifos[0].enq(pack(make_tile_msg(tile_val, 0, 0)));
            $display("[cycle %0d] tile 0 (1.0), st=0 t_st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_val, 0, 0)));
            $display("[cycle %0d] tile 1 (1.0), st=0 t_st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_val, 0, 0)));
            $display("[cycle %0d] tile 2 (1.0), st=0 t_st=0", cycle_ctr); endaction
        action in_fifos[0].enq(pack(make_tile_msg(tile_val, 3, term_in_t_st)));
            $display("[cycle %0d] tile 3 (1.0), st=3 t_st=1 (singleton reduced-dim terminator)", cycle_ctr); endaction

        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cycle %0d] Sent standalone end token", cycle_ctr);
        endaction

        $display("[cycle %0d] All tiles sent. Waiting for drained output...", cycle_ctr);

        while (drain_count < 4 && cycle_ctr < 2000)
            noAction;
        while (!saw_end && cycle_ctr < 2000)
            noAction;

        $display("\n===== RESULTS =====");
        $display("Data out count: %0d", drain_count);
        $display("Terminating tile: st=%0d t_st=%0d (expected t_st=%0d)", last_out_st, last_out_t_st, expected_term_t_st);
        $display("End marker seen: %0d (expected 1)", saw_end);
        if (drain_count == 4 && saw_end && last_out_t_st == expected_term_t_st)
            $display("PASSED");
        else
            $display("FAILED: singleton reduced dimension was not collapsed (t_st not reduced)");
        $display("Final cycle: %0d", cycle_ctr);
    endseq);
endmodule
