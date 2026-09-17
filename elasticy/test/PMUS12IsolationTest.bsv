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

// Isolation repro for StreamID 12 in example/out/dynamic_combined_elasticy
// (2026-08-18 debugging session): a non-accumulating Bufferize with
// repeat_cfg.count==2 (>1), which takes the wrapper's INTERNAL self-loop path
// (rg_self_loop_repeat<=1 -- ReconfigurableMemoryUnit.bsv:436-440): token_out
// is captured into rg_self_loop_token and replayed straight into token_in
// without ever touching output_fifos/the network (unlike StreamID 30's
// "direct", count==0 path -- see PMUS30IsolationTest.bsv). tmp_2.txt showed
// the real unit's data-in standalone end token arriving cleanly (CC 4596/4796
// at (3,0)->(3,2)) and DONE_DBG PMC loc=(3,2) stuck at pmu=0 forever with
// zero output ever seen at (3,2)->(3,3) (its MMU target) -- not even a single
// data tile, let alone an end token. Question: does
// all_outputs_end_token_dequeued() ever go True after feeding the same shape
// of data + a standalone end token on the data side?
module mkPMUS12IsolationTest(Empty);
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
        sid: StreamID { id: 12, compute_type: ComputeType_PMU },
        pid: 0
    };

    // Exact config_31 / StreamID 12 shape from PackedConfigs.bsv.
    ReconfigurableMemoryUnitConfig buf_cfg = tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
        passthrough: False,
        rank: 2,
        data_input_idx: 0,
        token_input_idx: 1,
        token_output_idx: 0,
        data_output_idx: 1,
        storage_limit: 5,
        evict_priority: tagged Valid 4,
        accum_rank: tagged Invalid,
        repeat_cfg: RepeatConfig { count: 2, rank: 2, promotes: True },
        parallel: tagged Invalid,
        accum_reduces_t_st_level: False,
        token_promotes_t_st_level: False
    };

    function ChannelMessage make_tile_msg(UInt#(32) idx, StopToken st);
        Tile data = extend(pack(idx));
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile data, st, 0),
            id: gid
        };
    endfunction

    ChannelMessage end_msg = ChannelMessage { body: tagged Tag_EndToken, id: gid };

    Reg#(UInt#(32)) data_out_count <- mkReg(0);
    Reg#(Bool) saw_data_out_et <- mkReg(False);

    // This is the count=2 self-loop config, so unlike StreamID 30's test,
    // token_out never touches output_fifos[0] at all (it's fully internal to
    // the wrapper) -- this rule exists only to flag it if that assumption is
    // wrong.
    Reg#(UInt#(32)) leaked_token_out_count <- mkReg(0);
    rule drain_token_out (out_fifos[0].notEmpty);
        out_fifos[0].deq;
        leaked_token_out_count <= leaked_token_out_count + 1;
        $display("[cycle %0d] LEAKED TOKEN_OUT #%0d (should NOT happen in self-loop mode!)",
                 cycle_ctr, leaked_token_out_count);
    endrule

    rule drain_data_out (out_fifos[1].notEmpty);
        out_fifos[1].deq;
        ChannelMessage cm = unpack(out_fifos[1].first);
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

    mkAutoFSM(seq
        $display("\n===== PMU StreamID 12 Isolation Test (accum_rank=Invalid, repeat_cfg.count=2) =====");

        action
            my_id <= tagged Valid gid;
            rmu.set_new_config(tagged Valid buf_cfg);
        endaction
        $display("[cycle %0d] Configured", cycle_ctr);

        // 16 tiles, rank-2 chunk boundary every 8th element (st=2), matching
        // the shape observed in tmp_2.txt for this stream's data_in traffic.
        for (gen_idx <= 0; gen_idx < 16; gen_idx <= gen_idx + 1)
            action
                StopToken st = (gen_idx % 8 == 7) ? 2 : 0;
                in_fifos[0].enq(pack(make_tile_msg(gen_idx, st)));
            endaction

        action
            in_fifos[0].enq(pack(end_msg));
            $display("[cycle %0d] FED standalone end token on data_in (port 0)", cycle_ctr);
        endaction

        while (!rmu.all_outputs_end_token_dequeued() && cycle_ctr < 20000)
            noAction;

        action
            $display("\n===== RESULTS =====");
            $display("DATA_OUT tiles: %0d, standalone end token seen on data_out: %0d",
                      data_out_count, saw_data_out_et);
            $display("Leaked token_outs: %0d (expected 0)", leaked_token_out_count);
            $display("all_outputs_end_token_dequeued: %0d (expected 1)",
                      rmu.all_outputs_end_token_dequeued());
            if (rmu.all_outputs_end_token_dequeued())
                $display("PASSED: pmu1 signaled done at cycle %0d", cycle_ctr);
            else
                $display("FAILED: pmu1 NEVER signaled done (timed out at cycle %0d)", cycle_ctr);
        endaction
    endseq);
endmodule
