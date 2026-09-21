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

// ============================================================================
// GH #2: when does a rank-4 Bufferize with a TOKEN SELF-LOOP start draining?
//
// tiny_linear_two wedges at cycle 2,954,387 with its output buffer (s3, config_8
// at grid (3,2) = PMU[1,1]) holding every set, every one of its 640 virtual
// pages, and 4096 tiles spilled off-chip -- while reporting tiles_loaded=0. In
// 2.95M cycles it never served a single read.
//
// s3 is fed by the AccumBigTile CU (which closes groups at rank 3) and its token
// output is wired straight back to its own token input, so it triggers its own
// reads. The question this test answers is whether such a buffer emits a token
// once per completed rank-3 group -- draining as it goes -- or holds everything
// until the single rank-4 close at the very end of the program. If it is the
// latter, s3 must buffer the entire output before emitting anything, and running
// out of storage first is arithmetic rather than a race.
//
// The config below is copied field-for-field from config_8.
// ============================================================================

typedef 8 TILES_PER_GROUP;   // tiles between rank-3 closes
typedef 6 NUM_GROUPS;        // rank-3 groups before the single rank-4 close

module mkPMUOutputBufDrainTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
    (* no_implicit_conditions, fire_when_enabled *)
    rule count_cycles;
        cycle_ctr <= cycle_ctr + 1;
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU },
        pid: 0
    };

    // config_8 verbatim: rank 4, data in on port 2, token in AND out on port 0
    // (the self-loop), data out on port 1.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 4,
        data_input_idx: 2,
        token_input_idx: 0,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 4, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st, EndToken et);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, et, 0),
            id: gid
        };
    endfunction

    Reg#(UInt#(32)) tokens_seen        <- mkReg(0);
    Reg#(UInt#(32)) tiles_out          <- mkConfigReg(0);
    Reg#(UInt#(32)) first_token_cycle  <- mkReg(0);
    Reg#(UInt#(32)) first_tile_cycle   <- mkReg(0);
    Reg#(Bool)      fed_rank4          <- mkReg(False);
    Reg#(UInt#(32)) tiles_before_rank4 <- mkReg(0);
    Reg#(UInt#(32)) toks_before_rank4  <- mkReg(0);
    Reg#(UInt#(32)) gen_idx            <- mkReg(0);
    Reg#(UInt#(32)) grp_idx            <- mkReg(0);

    // The self-loop the fabric wires for s3: token_out (port 0) straight back
    // into token_in (port 0).
    rule token_self_loop (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        ChannelMessage m = unpack(out_fifos[0].first);
        if (m.body matches tagged Tag_Data .inner) begin
            let {inner_data, st, end_tok, t_st} = inner;
            if (inner_data matches tagged Tag_Ref .r) begin
                Ref_Inner ref_val = tpl_1(r);
                ChannelMessage back = ChannelMessage {
                    body: tagged Tag_Data tuple4(
                        tagged Tag_Ref tuple2(ref_val, False), 0, end_tok, t_st),
                    id: gid
                };
                in_fifos[0].enq(pack(back));
                tokens_seen <= tokens_seen + 1;
                if (tokens_seen == 0) first_token_cycle <= cycle_ctr;
                if (!fed_rank4) toks_before_rank4 <= toks_before_rank4 + 1;
                $display("[cc %0d] TOKEN #%0d emitted (st=%0d et=%0d) fed_rank4=%0d",
                         cycle_ctr, tokens_seen, st, end_tok, pack(fed_rank4));
            end
        end
    endrule

    rule drain_data (out_fifos[1].notEmpty);
        out_fifos[1].deq;
        tiles_out <= tiles_out + 1;
        if (tiles_out == 0) first_tile_cycle <= cycle_ctr;
        if (!fed_rank4) tiles_before_rank4 <= tiles_before_rank4 + 1;
    endrule

    // Ideal off-chip credit hub. Without it the unit can never write an
    // off-chip page (the store path is gated on the write grant), so it wedges
    // at on-chip capacity and never exercises spill at all.
    rule grant_offchip;
        pmu.offchip_read_credit_grant(pmu.offchip_read_credit_wanted());
        pmu.offchip_write_credit_grant(pmu.offchip_write_credit_wanted());
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_bfs_req_space;  let _ <- pmu.pmu_out_req_space[d].get(); endrule
        rule drain_bfs_rsp_space;  let _ <- pmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_bfs_dealloc;    let _ <- pmu.pmu_out_dealloc[d].get();   endrule
        rule drain_bfs_upd;        let _ <- pmu.pmu_out_upd[d].get();       endrule
        rule drain_bfs_req_data;   let _ <- pmu.pmu_out_req_data[d].get();  endrule
    end

    rule drain_noc (nb_out.notEmpty);
        nb_out.deq;
    endrule

    UInt#(32) total_tiles = fromInteger(valueOf(TILES_PER_GROUP))
                          * fromInteger(valueOf(NUM_GROUPS));

    mkAutoFSM(seq
        $display("\n===== rank-4 self-looped Bufferize drain test (GH #2) =====");
        $display("%0d groups x %0d tiles, rank-3 close per group, rank-4 close at the end",
                 valueOf(NUM_GROUPS), valueOf(TILES_PER_GROUP));

        action
            my_id <= tagged Valid gid;
            pmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cc %0d] configured", cycle_ctr);

        for (grp_idx <= 0; grp_idx < fromInteger(valueOf(NUM_GROUPS)); grp_idx <= grp_idx + 1) seq
            for (gen_idx <= 0; gen_idx < fromInteger(valueOf(TILES_PER_GROUP));
                 gen_idx <= gen_idx + 1)
                action
                    Bool last_in_grp = (gen_idx + 1 == fromInteger(valueOf(TILES_PER_GROUP)));
                    Bool last_grp    = (grp_idx + 1 == fromInteger(valueOf(NUM_GROUPS)));
                    // rank-3 close each group; the final tile closes rank 4 and
                    // ends the stream, exactly as the program's output does.
                    StopToken st = last_in_grp ? (last_grp ? 4 : 3) : 0;
                    EndToken  et = (last_in_grp && last_grp) ? 1 : 0;
                    in_fifos[2].enq(pack(make_tile_msg(
                        grp_idx * fromInteger(valueOf(TILES_PER_GROUP)) + gen_idx, st, et)));
                    if (last_in_grp && last_grp) fed_rank4 <= True;
                    if (last_in_grp)
                        $display("[cc %0d] fed group %0d close (st=%0d et=%0d), tiles_out so far=%0d",
                                 cycle_ctr, grp_idx, st, et, tiles_out);
                endaction
            // let the buffer react to the group close before the next group
            delay(200);
        endseq

        $display("[cc %0d] all input fed (rank-4 close delivered)", cycle_ctr);

        delay(4000);

        action
            $display("\n===== RESULTS =====");
            $display("Tokens emitted total:        %0d", tokens_seen);
            $display("Tokens BEFORE rank-4 close:  %0d", toks_before_rank4);
            $display("Tiles drained total:         %0d / %0d", tiles_out, total_tiles);
            $display("Tiles BEFORE rank-4 close:   %0d", tiles_before_rank4);
            if (tiles_before_rank4 > 0)
                $display("VERDICT: drains incrementally per rank-3 group -- s3 going silent for 2.95M cycles is a BUG");
            else if (tiles_out > 0)
                $display("VERDICT: holds everything until the rank-4 close -- s3 buffering the whole output is BY DESIGN, and the wedge is a capacity/rank problem");
            else
                $display("VERDICT: emitted nothing at all even after the rank-4 close -- reproduces the s3 wedge directly");
        endaction
    endseq);
endmodule

// ============================================================================
// Same buffer, but fed a stream whose rank-4 close never comes and whose reader
// never asks -- i.e. s3's situation in tiny_linear_two. The unit must abort with
// the OUT OF STORAGE report rather than wedge silently.
// ============================================================================
module mkPMUOutOfSpaceTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) out_fifos <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) nb_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) nb_out <- mkFIFOF;
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let pmu <- mkMemoryUnit(in_fifos, out_fifos, my_id, 0, 0, 0, nb_in, nb_out, replicate(False));

    Reg#(UInt#(32)) cycle_ctr <- mkReg(0);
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
        rank: 4,
        data_input_idx: 2,
        token_input_idx: 0,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 0, rank: 4, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    Reg#(UInt#(32)) fed <- mkReg(0);

    // No token loop and no drain: nothing is ever read back.
    rule sink_tokens (out_fifos[0].notEmpty);
        out_fifos[0].deq;
    endrule
    rule sink_data (out_fifos[1].notEmpty);
        out_fifos[1].deq;
    endrule

    // Ideal off-chip credit hub: the store path is gated on the write grant, so
    // without this the unit stops at on-chip capacity and never spills.
    rule grant_offchip;
        pmu.offchip_read_credit_grant(pmu.offchip_read_credit_wanted());
        pmu.offchip_write_credit_grant(pmu.offchip_write_credit_wanted());
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_bfs_req_space;  let _ <- pmu.pmu_out_req_space[d].get(); endrule
        rule drain_bfs_rsp_space;  let _ <- pmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_bfs_dealloc;    let _ <- pmu.pmu_out_dealloc[d].get();   endrule
        rule drain_bfs_upd;        let _ <- pmu.pmu_out_upd[d].get();       endrule
        rule drain_bfs_req_data;   let _ <- pmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty);
        nb_out.deq;
    endrule

    mkAutoFSM(seq
        $display("\n===== PMU out-of-storage reporting test =====");
        $display("Capacity is %0d on-chip + %0d off-chip pages; feeding an unbounded stream.",
                 valueOf(SETS), valueOf(OFFCHIP_SETS));
        action
            my_id <= tagged Valid gid;
            pmu.set_new_config(tagged Valid buf_cfg);
        endaction

        // Rows close at rank 1 so pages fill normally; ranks 2..4 never close.
        // The enq blocks once the unit is full, which is the point: the PMU is
        // expected to $finish from inside its own OUT OF STORAGE report.
        while (fed < 20000 && cycle_ctr < 400000)
            action
                Tile data = extend(pack(fed));
                StopToken st = ((fed + 1) % 8 == 0) ? 1 : 0;
                in_fifos[2].enq(pack(ChannelMessage {
                    body: tagged Tag_Data tuple4(tagged Tag_Tile data, st, 0, 0),
                    id: gid }));
                fed <= fed + 1;
            endaction

        while (cycle_ctr < 400000) noAction;

        $display("FAILED: fed %0d tiles and filled the unit, but no OUT OF STORAGE report was issued",
                 fed);
    endseq);
endmodule
