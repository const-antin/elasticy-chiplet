package CacheParityLadder;

// ============================================================================
// Cache-vs-PMU parity, smallest case first.
//
// Each rung adds ONE feature to the one below it, so the first rung that
// diverges is the simplest reproduction of whatever is wrong:
//
//   0 store1     one tile, one chunk, rank 1        -- store and read back
//   1 chunk4     four tiles in one chunk
//   2 walk_tst   ... with t_st walking 0..3
//   3 twochunks  two chunks back to back
//   4 rank2      rank 2, so chunks nest under an outer level
//   5 promotes   ... with token_promotes_t_st_level, which turns on drainTileSt
//   6 repeat3    repeat_cfg.count = 3, the internal replay
//   7 b2l_8x1     Blocked_To_Linear retile, n=8 cols_per_chunk=1
//   8 b2l_2x4     Blocked_To_Linear retile, n=2 cols_per_chunk=4
//   9 reconfig    rung 4's stimulus, run twice across a reconfiguration
//  10 smallpool   config_35 from flash decode: size_hint 8, storage_limit 5
//  11 longchunk   the same, with twelve interior tiles before the terminator
//
// Rungs 7 and 8 are the two ParallelConfig shapes the flash-decode program
// actually uses. They drive the par_* rules, a large block of CachePMU that
// nothing else here reaches.
//
// Rung 3 currently diverges, and NOT in the cache's favour being wrong: the
// stimulus is six distinct tiles, the cache emits six, and the PMU emits seven
// -- one tile twice. The refs match, so both backends were asked the same
// thing. It is most likely an artefact of this harness rather than a PMU bug:
// the loopback injects a ref the moment it appears, and the two backends have
// different miss latencies, so a ref lands mid-read on one and between reads
// on the other. Serializing injection behind a quiet counter was tried and is
// worse -- it made the PMU re-read whole chunks -- so it is left immediate.
//
// Do NOT "fix" the cache to match rung 3 without first establishing which
// behaviour is correct.
//
// Accumulation continues in CacheParityAccumTest.bsv (fill/drain, and the
// singleton reduce axis).
//
// Like that file these carry NO golden expectation: the PMU backend is the
// reference. res/cache_parity.sh builds each top against both backends and
// diffs the PARITY records per port.
//
// Written after debugging the full 16-node DAM simulation of a real workload
// for far too long. A wrong stop level is individually legal and travels
// several hops before anything rejects it, so up there the symptom is a
// BinaryMap mismatch or a fabric-wide stall with no indication of which unit
// produced it -- at forty-five minutes per rebuild. These rungs turn round in
// about three minutes and name the unit directly.
// ============================================================================

import Vector::*;
import List::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Configs::*;
import Types::*;
import Parameters::*;
import ReconfigurableMemoryUnit::*;

typedef 16 LADDER_MAX_STIM;

module mkLadderCore#(StopToken rank, UInt#(8) repeat_count, Bool promotes,
                     UInt#(16) size_hint_, UInt#(32) storage_limit_,
                     Maybe#(ParallelConfig) par_cfg,
                     Vector#(LADDER_MAX_STIM, Tuple3#(Scalar, StopToken, TileSt)) stim,
                     UInt#(8) n_stim, Bool ready, Bool reconfig)(Empty);

    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let unit <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0,
                             replicate(False));

    Reg#(UInt#(32)) cyc  <- mkReg(0);
    Reg#(UInt#(32)) outs <- mkReg(0);
    Reg#(UInt#(8))  ix   <- mkReg(0);

    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles; cyc <= cyc + 1; endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0 };

    ReconfigurableMemoryUnitConfig cfg = tagged Tag_Bufferize BufferizeConfig {
        size_hint: 0, passthrough: False,
        rank: rank,
        data_input_idx: 0, token_input_idx: 1,
        token_output_idx: 0, data_output_idx: 1,
        storage_limit: storage_limit_, evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: zeroExtend(repeat_count), rank: rank, promotes: False },
        parallel: par_cfg,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: promotes };

    function ChannelMessage tile_msg(Scalar v, StopToken st, TileSt t_st);
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile scalar_to_tile(v), st, t_st),
            id: gid };
    endfunction
    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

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

    // No cycle numbers in the record: the backends have different miss
    // latencies, so timing differs legitimately while the sequence must not.
    rule drain_out (out_fifos[1].notEmpty);
        let raw = out_fifos[1].first; out_fifos[1].deq;
        ChannelMessage m = unpack(raw);
        if (m.body matches tagged Tag_Data {.inner, .st, .t_st}) begin
            if (inner matches tagged Tag_Tile .t) begin
                outs <= outs + 1;
                $display("PARITY OUT st=%0d t_st=%0d tile=%h", st, t_st, t);
            end
        end else if (channel_message_inner_stream_end(m))
            $display("PARITY OUT_END after=%0d", outs);
    endrule

    mkAutoFSM(seq
        await(ready);
        action my_id <= tagged Valid gid; endaction
        action let u <- unit.set_new_config(tagged Valid cfg); endaction
        while (ix < n_stim) action
            in_fifos[0].enq(pack(tile_msg(tpl_1(stim[ix]), tpl_2(stim[ix]), tpl_3(stim[ix]))));
            ix <= ix + 1;
        endaction
        action in_fifos[0].enq(pack(end_msg)); endaction
        // Reconfigure and run the same stimulus again. The program moves
        // through three phases and reconfigures its units between them, and
        // nothing else here exercises that: every other rung configures once.
        // A unit that comes out of reconfiguration unable to answer a
        // connection request looks exactly like the fabric's hang.
        if (reconfig) seq
            await(cyc > 1500);
            action let u2 <- unit.set_new_config(tagged Valid cfg); endaction
            action ix <= 0; endaction
            while (ix < n_stim) action
                in_fifos[0].enq(pack(tile_msg(tpl_1(stim[ix]), tpl_2(stim[ix]), tpl_3(stim[ix]))));
                ix <= ix + 1;
            endaction
            action in_fifos[0].enq(pack(end_msg)); endaction
        endseq
        // mkAutoFSM finishes the simulation as soon as its Stmt completes, so
        // the drain has to be waited for here or the trace is empty on both
        // backends and compares equal.
        await(cyc > 6000);
        action $display("PARITY DONE outs=%0d", outs); endaction
    endseq);
endmodule

// Same shape as vecFromListPad in the generated PackedConfigs.bsv: recursive
// rather than indexed, because List has no dynamic subscript.
typedef Tuple3#(Scalar, StopToken, TileSt) StimTup;

function Vector#(LADDER_MAX_STIM, StimTup) mkStim(List#(StimTup) xs);
    function Vector#(LADDER_MAX_STIM, StimTup) go(Integer i, List#(StimTup) rest,
                                                  Vector#(LADDER_MAX_STIM, StimTup) acc);
        Vector#(LADDER_MAX_STIM, StimTup) out;
        if (i >= valueOf(LADDER_MAX_STIM)) out = acc;
        else case (rest) matches
            tagged Nil: out = acc;
            default: begin
                Vector#(LADDER_MAX_STIM, StimTup) tmp = acc;
                tmp[i] = List::head(rest);
                out = go(i + 1, List::tail(rest), tmp);
            end
        endcase
        return out;
    endfunction
    return go(0, xs, replicate(tuple3(0, 0, 0)));
endfunction

// ---------------------------------------------------------------------------
// One synthesized top for every rung, selected at RUN time by a plusarg.
//
// Originally this was seven synthesized tops. Build directories are keyed on
// TOPFILE/TOPMODULE, so that recompiled the whole design -- memory unit,
// BSV_PMU or CachePMU, the cache, all of src/ -- once per rung per backend:
// fourteen full builds to vary a few lines of testbench. Everything a rung
// varies (rank, repeat count, the promotes flag, the stimulus) is an ordinary
// runtime value, so one binary per backend covers all of them and each rung
// then runs in seconds.
//
// Boolean plusargs rather than $value$plusargs, matching the idiom already in
// this tree (PMUAccumEndRetirementTest.bsv, AddressStreamFile.bsv).
// ---------------------------------------------------------------------------

typedef struct {
    UInt#(16) size_hint;
    UInt#(32) storage_limit;
    Bool      reconfig;
    StopToken rank;
    UInt#(8)  repeat_count;
    Bool      promotes;
    Maybe#(ParallelConfig) par_cfg;
    UInt#(8)  n_stim;
    Vector#(LADDER_MAX_STIM, StimTup) stim;
} Rung;

function Rung rungSpec(Integer k);
    // 0 one tile / 1 four tiles / 2 t_st walking / 3 two chunks
    // 4 rank 2 / 5 rank 2 + promotes / 6 repeat 3
    List#(StimTup) one   = Cons(tuple3(1,1,0), Nil);
    List#(StimTup) four  = Cons(tuple3(1,0,0), Cons(tuple3(2,0,0), Cons(tuple3(3,0,0),
                           Cons(tuple3(4,1,0), Nil))));
    List#(StimTup) walk  = Cons(tuple3(1,0,0), Cons(tuple3(2,0,1), Cons(tuple3(3,0,2),
                           Cons(tuple3(4,1,3), Nil))));
    List#(StimTup) two   = Cons(tuple3(1,0,0), Cons(tuple3(2,0,1), Cons(tuple3(3,1,2),
                           Cons(tuple3(4,0,0), Cons(tuple3(5,0,1), Cons(tuple3(6,1,2), Nil))))));
    List#(StimTup) nest  = Cons(tuple3(1,0,0), Cons(tuple3(2,0,1), Cons(tuple3(3,1,2),
                           Cons(tuple3(4,0,0), Cons(tuple3(5,0,1), Cons(tuple3(6,2,3), Nil))))));
    // A LONG chunk: twelve interior tiles before the terminator. Rung 10 used
    // the same config but closed after three, so a ref went out and the RMU's
    // admission credit came straight back. The real stream runs far longer
    // between terminators, which is what can exhaust a pool sized from PMU
    // frame geometry.
    List#(StimTup) longc = Cons(tuple3(1,0,0), Cons(tuple3(2,0,1), Cons(tuple3(3,0,2),
                           Cons(tuple3(4,0,3), Cons(tuple3(5,0,0), Cons(tuple3(6,0,1),
                           Cons(tuple3(7,0,2), Cons(tuple3(0,0,3), Cons(tuple3(1,0,0),
                           Cons(tuple3(2,0,1), Cons(tuple3(3,0,2), Cons(tuple3(4,2,3),
                           Nil))))))))))));
    List#(StimTup) rep   = Cons(tuple3(1,0,0), Cons(tuple3(2,0,1), Cons(tuple3(3,1,2), Nil)));
    // Blocked_To_Linear retile. The matrix is n chunks of cols_per_chunk
    // tiles; each chunk closes at st=1 and the matrix at st=2.
    //   b2l_8x1: n=8, cols_per_chunk=1 -- every tile is its own chunk
    //   b2l_2x4: n=2, cols_per_chunk=4
    List#(StimTup) b2l81 = Cons(tuple3(1,1,0), Cons(tuple3(2,1,1), Cons(tuple3(3,1,2),
                           Cons(tuple3(4,1,3), Cons(tuple3(5,1,0), Cons(tuple3(6,1,1),
                           Cons(tuple3(7,1,2), Cons(tuple3(0,2,3), Nil))))))));
    List#(StimTup) b2l24 = Cons(tuple3(1,0,0), Cons(tuple3(2,0,1), Cons(tuple3(3,0,2),
                           Cons(tuple3(4,1,3), Cons(tuple3(5,0,0), Cons(tuple3(6,0,1),
                           Cons(tuple3(7,0,2), Cons(tuple3(0,2,3), Nil))))))));
    ParallelConfig p81 = ParallelConfig { n: 8, m: 1, rows_per_mgroup: 1,
                                          cols_per_chunk: 1, mode: Blocked_To_Linear };
    ParallelConfig p24 = ParallelConfig { n: 2, m: 1, rows_per_mgroup: 1,
                                          cols_per_chunk: 4, mode: Blocked_To_Linear };
    case (k)
        0:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 1, repeat_count: 0, promotes: False, par_cfg: tagged Invalid,   n_stim: 1, stim: mkStim(one)  };
        1:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 1, repeat_count: 0, promotes: False, par_cfg: tagged Invalid,   n_stim: 4, stim: mkStim(four) };
        2:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 1, repeat_count: 0, promotes: False, par_cfg: tagged Invalid,   n_stim: 4, stim: mkStim(walk) };
        3:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 1, repeat_count: 0, promotes: False, par_cfg: tagged Invalid,   n_stim: 6, stim: mkStim(two)  };
        4:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 2, repeat_count: 0, promotes: False, par_cfg: tagged Invalid,   n_stim: 6, stim: mkStim(nest) };
        5:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 2, repeat_count: 0, promotes: True,  par_cfg: tagged Invalid,   n_stim: 6, stim: mkStim(nest) };
        6:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 1, repeat_count: 3, promotes: False, par_cfg: tagged Invalid,   n_stim: 3, stim: mkStim(rep)  };
        7:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 2, repeat_count: 0, promotes: False, par_cfg: tagged Valid p81, n_stim: 8, stim: mkStim(b2l81) };
        8:       return Rung { size_hint: 0, storage_limit: 10, reconfig: False, rank: 2, repeat_count: 0, promotes: False, par_cfg: tagged Valid p24, n_stim: 8, stim: mkStim(b2l24) };
        // 9 -- the same chunks, but with a RECONFIGURATION in the middle.
        9:       return Rung { size_hint: 0, storage_limit: 10, reconfig: True,  rank: 2, repeat_count: 0, promotes: False, par_cfg: tagged Invalid, n_stim: 6, stim: mkStim(nest) };
        // 10 -- config_35 from flash decode, the FIRST unit to fail in C=1.
        //       Differs from rung 4 only in size_hint and storage_limit, which
        //       are what make the RMU take its small-pool admission path --
        //       a path gated on FRAMES_PER_SET and SETS, PMU linked-storage
        //       geometry that means nothing for a cache.
        10:      return Rung { size_hint: 8, storage_limit: 5,  reconfig: False, rank: 2, repeat_count: 1, promotes: True,  par_cfg: tagged Invalid, n_stim: 6, stim: mkStim(nest) };
        // 11 -- config_35 again, but with a long chunk: the admission pool has
        //       to hold twelve tiles before any ref can refund a credit.
        default: return Rung { size_hint: 8, storage_limit: 5,  reconfig: False, rank: 2, repeat_count: 1, promotes: True,  par_cfg: tagged Invalid, n_stim: 12, stim: mkStim(longc) };
    endcase
endfunction

typedef 12 LADDER_RUNGS;

(* synthesize *)
module mkParityLadder(Empty);
    Vector#(LADDER_RUNGS, Rung) table_ = genWith(rungSpec);
    Reg#(UInt#(TLog#(LADDER_RUNGS))) sel <- mkReg(0);
    Reg#(Bool) ready <- mkReg(False);

    rule pick (!ready);
        UInt#(TLog#(LADDER_RUNGS)) k = 0;
        Bool h0 <- $test$plusargs("rung0");  if (h0) k = 0;
        Bool h1 <- $test$plusargs("rung1");  if (h1) k = 1;
        Bool h2 <- $test$plusargs("rung2");  if (h2) k = 2;
        Bool h3 <- $test$plusargs("rung3");  if (h3) k = 3;
        Bool h4 <- $test$plusargs("rung4");  if (h4) k = 4;
        Bool h5 <- $test$plusargs("rung5");  if (h5) k = 5;
        Bool h6 <- $test$plusargs("rung6");  if (h6) k = 6;
        Bool h7 <- $test$plusargs("rung7");  if (h7) k = 7;
        Bool h8 <- $test$plusargs("rung8");  if (h8) k = 8;
        Bool h9 <- $test$plusargs("rung9");  if (h9) k = 9;
        Bool h10 <- $test$plusargs("rung10"); if (h10) k = 10;
        Bool h11 <- $test$plusargs("rung11"); if (h11) k = 11;
        sel <= k;
        ready <= True;
        $display("PARITY RUNG=%0d", k);
    endrule

    let _c <- mkLadderCore(table_[sel].rank, table_[sel].repeat_count,
                           table_[sel].promotes,
                           table_[sel].size_hint, table_[sel].storage_limit,
                           table_[sel].par_cfg,
                           table_[sel].stim, table_[sel].n_stim, ready,
                           table_[sel].reconfig);
endmodule

endpackage
