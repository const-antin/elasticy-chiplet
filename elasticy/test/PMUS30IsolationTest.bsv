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

// Isolation repro for StreamID 30 in example/out/dynamic_combined_elasticy
// (2026-08-18 debugging session): a non-parallel accumulating Bufferize with
// repeat_cfg.count==0, which takes the wrapper's "direct" (non-self-loop)
// token_out/token_in path (ReconfigurableMemoryUnit.bsv:362-371). In the real
// system, PackedConfigs.bsv routes token_output_idx (port 1) back over the
// VC Interconnect into this SAME unit's token_input_idx (port 0) -- a genuine
// network self-loop, not the internal wrapper self-loop used when
// repeat_cfg.count>1. `loop_token_out_to_in` below mimics that one network
// hop.
//
// Stimulus below mirrors the shape of the ACTUAL captured data_in (port 1)
// sequence for this unit's occupancy of (8,1) in tmp_2.txt (extracted by CC
// order): each real accumulate group there was 15 tiles at st=2 followed by
// one terminator tile at st=4 (==accum_rank), and the real run had 32 such
// groups before the standalone Tag_EndToken. A first version of this test
// used a synthetic "3 fillers at st=0 + 1 terminator" shape and DID hang;
// a full 32-group/512-tile replay (matching the real run exactly) ALSO hung
// with the identical signature (one TOKEN_OUT emission, then nothing) before
// the run had to be killed for taking too long to simulate at that size.
// This version keeps the real st=2/st=4 shape but only 3 groups, to get a
// fast, clean, definitive pass/fail without the 512-tile simulation being
// too slow to finish.
module mkPMUS30IsolationTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits))  in_fifos  <- replicateM(mkFIFOF);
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
        sid: StreamID { id: 30, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Exact config_64 / StreamID 30 shape from PackedConfigs.bsv.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 1,
        token_input_idx: 0,
        token_output_idx: 1,
        data_output_idx: 0,
        storage_limit: 5,
        evict_priority: tagged Valid 2,
        accum_rank: tagged Valid 4,
        repeat_cfg: RepeatConfig { count: 0, rank: 2, promotes: False },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: True,
        token_promotes_t_st_level: True
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    // Network self-loop mimic: real placement wires token_out (port 1) back to
    // this unit's own token_in (port 0) over the VC Interconnect -- a genuine
    // multi-cycle round trip, not a same-cycle combinational bypass. Staged
    // through two delay registers (instead of one rule directly draining
    // out_fifos[1] into in_fifos[0]) so it doesn't create a same-cycle
    // read-after-write dependency against the wrapper's own internal
    // attach_inputs rule, which touches both FIFOs itself.
    Reg#(Maybe#(ChannelMessageBits)) delay_stage1 <- mkReg(tagged Invalid);
    Reg#(Maybe#(ChannelMessageBits)) delay_stage2 <- mkReg(tagged Invalid);

    rule loop_stage0_capture (out_fifos[1].notEmpty && !isValid(delay_stage1));
        let raw = out_fifos[1].first;
        out_fifos[1].deq;
        delay_stage1 <= tagged Valid raw;
        $display("[cycle %0d] SELF-LOOP stage0: captured token_out message", cycle_ctr);
    endrule

    rule loop_stage1_advance (isValid(delay_stage1) && !isValid(delay_stage2));
        delay_stage2 <= delay_stage1;
        delay_stage1 <= tagged Invalid;
    endrule

    rule loop_stage2_deliver (delay_stage2 matches tagged Valid .raw &&& in_fifos[0].notFull);
        in_fifos[0].enq(raw);
        delay_stage2 <= tagged Invalid;
        ChannelMessage cm = unpack(raw);
        $display("[cycle %0d] SELF-LOOP stage2: delivered message %s into token_in", cycle_ctr, fshow(cm));
        if (channel_message_inner_stream_end(cm))
            $display("[cycle %0d] SELF-LOOP: token_out standalone end token routed back to token_in", cycle_ctr);
    endrule

    Reg#(UInt#(32)) data_out_count <- mkReg(0);
    Reg#(Bool) saw_data_out_et <- mkReg(False);

    rule drain_data_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        ChannelMessage cm = unpack(out_fifos[0].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .*}) begin
            data_out_count <= data_out_count + 1;
            $display("[cycle %0d] DATA_OUT tile %0d  st=%0d", cycle_ctr, data_out_count, st);
        end else if (channel_message_inner_stream_end(cm)) begin
            $display("[cycle %0d] DATA_OUT standalone end token, after %0d tiles", cycle_ctr, data_out_count);
            saw_data_out_et <= True;
        end
    endrule

    for (Integer d = 0; d < valueOf(NUM_DIRS); d = d + 1) begin
        rule drain_req_space;  let _ <- rmu.pmu_out_req_space[d].get(); endrule
        rule drain_rsp_space;  let _ <- rmu.pmu_out_rsp_space[d].get(); endrule
        rule drain_dealloc;    let _ <- rmu.pmu_out_dealloc[d].get();   endrule
        rule drain_upd;        let _ <- rmu.pmu_out_upd[d].get();       endrule
        rule drain_req_data;   let _ <- rmu.pmu_out_req_data[d].get();  endrule
    end
    rule drain_noc (nb_out.notEmpty); nb_out.deq; endrule

    Wire#(Bool) rd_grant <- mkDWire(True);
    Wire#(Bool) wr_grant <- mkDWire(True);
    rule grant_credits;
        rmu.offchip_read_credit_grant(rd_grant);
        rmu.offchip_write_credit_grant(wr_grant);
    endrule

    Reg#(UInt#(32)) gen_idx <- mkReg(0);
    Reg#(UInt#(32)) grp_idx <- mkReg(0);

    mkAutoFSM(seq
        $display("\n===== PMU StreamID 30 Isolation Test (accum_rank=4, repeat_cfg.count=0) =====");
        $display("Replaying real-shaped sequence: 3 groups x (15 tiles st=2 + 1 tile st=4) + end token");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured", cycle_ctr);

        for (grp_idx <= 0; grp_idx < 3; grp_idx <= grp_idx + 1) seq
            for (gen_idx <= 0; gen_idx < 15; gen_idx <= gen_idx + 1)
                action
                    in_fifos[1].enq(pack(make_tile_msg(grp_idx*16+gen_idx, 2)));
                endaction
            action
                in_fifos[1].enq(pack(make_tile_msg(grp_idx*16+15, 4)));
            endaction
        endseq

        // Standalone end-of-stream marker on the data side, strictly after
        // every real tile -- mirrors the real run's separate Tag_EndToken.
        action
            in_fifos[1].enq(pack(end_msg));
            $display("[cycle %0d] FED standalone end token on data_in (port 1), after 48 real tiles", cycle_ctr);
        endaction

        while (!rmu.all_outputs_end_token_dequeued() && cycle_ctr < 10000)
            noAction;

        action
            $display("\n===== RESULTS =====");
            $display("DATA_OUT tiles: %0d, standalone end token seen on data_out: %0d",
                      data_out_count, saw_data_out_et);
            $display("all_outputs_end_token_dequeued: %0d (expected 1)",
                      rmu.all_outputs_end_token_dequeued());
            if (rmu.all_outputs_end_token_dequeued())
                $display("PASSED: pmu1 signaled done at cycle %0d", cycle_ctr);
            else
                $display("FAILED: pmu1 NEVER signaled done (timed out at cycle %0d)", cycle_ctr);
        endaction
    endseq);
endmodule
