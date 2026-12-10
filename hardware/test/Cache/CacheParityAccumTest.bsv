package CacheParityAccumTest;

// ============================================================================
// Differential parity harness: non-parallel accumulation with t_st reduction.
//
// This test has NO golden expectation of its own, deliberately. It drives the
// memory unit with a fixed stimulus and prints every output message as a
// stable one-line record, so the SAME test built against the two memory
// backends can be diffed:
//
//   make TOPFILE=test/Cache/CacheParityAccumTest.bsv \
//        TOPMODULE=mkCacheParityAccumTest \
//        B_SIM_BUILD_DIR=build/ct/pa-pmu BIN_DIR=build/ct/pa-pmu/bin \
//        b_compile_mono b_link b_sim | grep '^PARITY'
//
//   ... and again with BSC_DEFS="-D USE_CACHE_MEMORY -D CACHE_TEST_LOCAL_L2"
//       into a DIFFERENT build dir, then diff the two PARITY streams.
//
// Build dirs are keyed on TOPFILE/TOPMODULE and NOT on BSC_DEFS, so reusing one
// directory silently compares a backend against itself.
//
// Why differential rather than asserted: BSV_PMU is the reference
// implementation. Writing down what the levels "should" be duplicates its
// logic and risks encoding the same misunderstanding twice -- the cache
// backend's stop-token bugs were all cases where CachePMU's own comments
// claimed to mirror BSV_PMU and did not. A diff cannot be fooled that way.
//
// The configuration is the one that diverged in flash decode C=1 at a PMU in
// the real fabric: rank 2, accum_rank 4 (so the drain threshold npDrain(4) = 3
// and the sub-piece boundary npSub(4) = 2), accum_reduces_t_st_level set, and
// token_promotes_t_st_level clear -- which makes drainTileSt a pass-through, so
// every t_st on the output is one the accumulate path itself produced.
// ============================================================================

import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;

// g1_term is the FIRST group's terminator level, which selects the path:
//   2  = the sub-piece boundary, below npDrain(4)=3, so the group completes a
//        fill and the second group accumulates onto it and drains.
//   3  = at the drain threshold, so the terminator takes the SINGLETON path -- a
//        reduce axis of one sub-piece, which never completes a fill at all.
module mkParityCore#(StopToken g1_term)(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu_unit <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0,
                                 replicate(False));

    Reg#(UInt#(32)) cyc  <- mkReg(0);
    Reg#(UInt#(32)) outs <- mkReg(0);

    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cyc <= cyc + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig {
        size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 10,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Valid 4,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: True,
        token_promotes_t_st_level: False
    };

    function ChannelMessage tile_msg(Tile t, StopToken st, TileSt t_st);
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, t_st), id: gid };
    endfunction
    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // Refs loop straight back with their dealloc bit set, preserving st and
    // t_st so whatever the drain stamped is observable on the data output.
    FIFOF#(ChannelMessageBits) loop_buf <- mkFIFOF;
    rule tok_capture (out_fifos[0].notEmpty);
        loop_buf.enq(out_fifos[0].first); out_fifos[0].deq;
    endrule
    rule tok_inject (loop_buf.notEmpty && in_fifos[1].notFull);
        let raw = loop_buf.first; loop_buf.deq;
        ChannelMessage m = unpack(raw);
        if (m.body matches tagged Tag_Data .tup) begin
            let {inner, st, t_st} = tup;
            if (inner matches tagged Tag_Ref .r) begin
                ChannelMessage o = m;
                o.body = tagged Tag_Data tuple3(
                    tagged Tag_Ref tuple2(tpl_1(r), True), st, t_st);
                in_fifos[1].enq(pack(o));
                $display("PARITY REF st=%0d t_st=%0d", st, t_st);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            in_fifos[1].enq(raw);
            $display("PARITY REF_END");
        end
    endrule

    // The record deliberately omits the cycle number: the two backends have
    // different miss latencies, so timing differs legitimately while the
    // sequence of levels must not.
    rule drain_out (out_fifos[1].notEmpty);
        let raw = out_fifos[1].first; out_fifos[1].deq;
        ChannelMessage m = unpack(raw);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}) begin
            if (inner matches tagged Tag_Tile .t) begin
                outs <= outs + 1;
                $display("PARITY OUT st=%0d t_st=%0d tile=%h", st, t_st, t);
            end
        end else if (channel_message_inner_stream_end(m)) begin
            $display("PARITY OUT_END after=%0d", outs);
        end
    endrule

    Tile t1 = scalar_to_tile(1);
    Tile t2 = scalar_to_tile(2);

    // Fill, then accumulate onto it, then drain -- the path the real
    // accumulator takes, and the one accum_drain_rsp serves.
    //
    // With accum_rank 4 the sub-piece boundary is npSub(4) = 2 and the drain
    // threshold is npDrain(4) = 3. So the FIRST group closes at st=2: below
    // the threshold, which completes a fill rather than draining it. The
    // second group accumulates onto that filled group tile by tile, and its
    // st=3 terminator crosses the threshold and drains the sum.
    //
    // An earlier version of this stimulus ended both groups at st=3. That put
    // every terminator on the singleton path -- a reduce axis of one sub-piece,
    // which never completes a fill at all -- so it exercised a corner rather
    // than the accumulate the program actually performs. It did find two real
    // bugs there, but it could not reach the drain.
    //
    // t_st walks 0..3 inside each group so the reduction
    // (accum_reduces_t_st_level) is observable on the output.
    Stmt feed = seq
        action my_id <= tagged Valid gid; endaction
        action let u <- pmu_unit.set_new_config(tagged Valid buf_cfg); endaction
        action in_fifos[0].enq(pack(tile_msg(t1, 0, 0))); endaction
        action in_fifos[0].enq(pack(tile_msg(t1, 0, 1))); endaction
        action in_fifos[0].enq(pack(tile_msg(t1, 0, 2))); endaction
        action in_fifos[0].enq(pack(tile_msg(t1, g1_term, 3))); endaction
        action in_fifos[0].enq(pack(tile_msg(t2, 0, 0))); endaction
        action in_fifos[0].enq(pack(tile_msg(t2, 0, 1))); endaction
        action in_fifos[0].enq(pack(tile_msg(t2, 0, 2))); endaction
        action in_fifos[0].enq(pack(tile_msg(t2, 3, 3))); endaction
        action in_fifos[0].enq(pack(end_msg)); endaction
        // mkAutoFSM finishes the simulation the moment its Stmt completes, so
        // the drain has to be waited for HERE. Without this the run ends a few
        // cycles after the last enqueue and the trace is one tile long on both
        // backends -- which compares equal and proves nothing.
        await(cyc > 3000);
        action
            // Always exits 0: a backend that stalls shows up as a SHORTER
            // PARITY stream, which the diff reports, rather than as a
            // non-zero status that hides the trace.
            $display("PARITY DONE outs=%0d", outs);
        endaction
    endseq;
    mkAutoFSM(feed);
endmodule


// The accumulate path: fill, accumulate, drain. Backends agree.
(* synthesize *)
module mkCacheParityAccumTest(Empty);
    let _core <- mkParityCore(2);
endmodule

// The singleton path, which STILL DIVERGES and is expected to.
//
// Deliberately NOT part of test_cache_all: it is an executable record of an
// open bug, kept because a reproducer that runs in three minutes is worth more
// than a paragraph. It also serves as the negative control for
// res/cache_parity.sh -- without a case that genuinely differs, a parity gate
// that always reported agreement would be indistinguishable from a working one.
//
// Known state: the first group's four tiles match the PMU backend exactly; the
// divergence starts with the second group, where the cache emits more tiles
// than the PMU. A singleton reduce axis never completes a fill, so consecutive
// groups reuse rg_accum_pos and rg_accum_base without the reset a completed
// fill would have performed.
(* synthesize *)
module mkCacheParitySingletonTest(Empty);
    let _core <- mkParityCore(3);
endmodule

endpackage
