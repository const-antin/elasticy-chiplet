import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import CommitIfc::*;
import Configs::*;
import Types::*;
import Parameters::*;
import PMUTypes::*;
import BSV_PMU::*;
import ReconfigurableMemoryUnit::*;
import OffChipCredit::*;
import TestBase::*;

// Test 1: Basic store-load through a single PMU via ReconfigurableMemoryUnit
module mkBSVPMUTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    FIFOF#(ChannelMessageBits) neighbor_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False));

    // A lone PMU always gets its off-chip credits (no bandwidth contention to arbitrate).
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        pmu_unit.offchip_read_credit_grant(True);
        pmu_unit.offchip_write_credit_grant(True);
    endrule

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_received <- mkReg(0);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    function ChannelMessage makeTileMsg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0),
            id: gid
        };
    endfunction

    mkAutoFSM(seq
        // Configure PMU with rank=1
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize
                BufferizeConfig { size_hint: 0,
                    passthrough: False,
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096, accum_reduces_t_st_level: False, token_promotes_t_st_level: False,
                    evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                    parallel: tagged Invalid
                };
            let _st <- pmu_unit.set_new_config(cfg);
        endaction

        action
        endaction

        // Store 2 tiles with stop tokens [0, 1]
        action
            $display("[%0t] TEST: Storing tile 1 with st=0", $time);
            input_fifos[0].enq(pack(makeTileMsg(0, 0)));
        endaction

        action
            $display("[%0t] TEST: Storing tile 2 with st=1 (triggers token emission)", $time);
            input_fifos[0].enq(pack(makeTileMsg(1, 1)));
        endaction

        // Wait for token output on port 1
        while (!output_fifos[1].notEmpty) noAction;

        action
            ChannelMessage msg = unpack(output_fifos[1].first);
            output_fifos[1].deq;
            token_message <= msg;
            $display("[%0t] TEST: Got token output: ", $time, fshow(msg.body));
        endaction

        // Feed token back as input (port 1) to trigger load
        action
            ChannelMessage tok = token_message;
            if (tok.body matches tagged Tag_Data .it) begin
                let {inner_data, st, t_st} = it;
                tok.body = tagged Tag_Data tuple3(inner_data, st + 1, t_st);
            end
            $display("[%0t] TEST: Feeding token back for load", $time);
            input_fifos[1].enq(pack(tok));
        endaction

        // Wait for data outputs on port 0
        while (tiles_received < 2) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                tiles_received <= tiles_received + 1;
                $display("[%0t] TEST: Got data output %0d: ", $time, tiles_received, fshow(msg.body));
            end
        endaction

        $display("[%0t] TEST: All tiles received successfully!", $time);
        repeat(20) noAction;

        test_success();
    endseq);

endmodule

// Test 2: Multi-set store-load (more tiles than FRAMES_PER_SET)
module mkBSVPMUMultiSetTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    FIFOF#(ChannelMessageBits) neighbor_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False));

    // A lone PMU always gets its off-chip credits (no bandwidth contention to arbitrate).
    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        pmu_unit.offchip_read_credit_grant(True);
        pmu_unit.offchip_write_credit_grant(True);
    endrule

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_stored  <- mkReg(0);
    Reg#(UInt#(32)) tiles_loaded  <- mkReg(0);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    // Store FRAMES_PER_SET + 2 tiles to force a second set allocation
    UInt#(32) total_tiles = fromInteger(valueOf(FRAMES_PER_SET)) + 2;

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize
                BufferizeConfig { size_hint: 0,
                    passthrough: False,
                    rank: unpack(truncate(pack(total_tiles))),
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096, accum_reduces_t_st_level: False, token_promotes_t_st_level: False,
                    evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                    parallel: tagged Invalid
                };
            let _st <- pmu_unit.set_new_config(cfg);
        endaction


        // Store tiles: all with st=0 except last with st=rank
        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? unpack(truncate(pack(total_tiles))) : 0;
            Tile t = extend(pack(tiles_stored));
            ChannelMessage msg = ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0),
                id: gid
            };
            if (input_fifos[0].notFull) begin
                input_fifos[0].enq(pack(msg));
                tiles_stored <= tiles_stored + 1;
                $display("[%0t] TEST: Storing tile %0d st=%0d", $time, tiles_stored, st);
            end
        endaction

        // Wait for token
        while (!output_fifos[1].notEmpty) noAction;

        action
            ChannelMessage msg = unpack(output_fifos[1].first);
            output_fifos[1].deq;
            token_message <= msg;
            $display("[%0t] TEST: Got token: ", $time, fshow(msg.body));
        endaction

        // Feed token back
        action
            ChannelMessage tok = token_message;
            if (tok.body matches tagged Tag_Data .it) begin
                let {inner_data, st, t_st} = it;
                tok.body = tagged Tag_Data tuple3(inner_data, st, t_st);
            end
            input_fifos[1].enq(pack(tok));
        endaction

        // Collect loaded tiles
        while (tiles_loaded < total_tiles) action
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                tiles_loaded <= tiles_loaded + 1;
                $display("[%0t] TEST: Loaded tile %0d: ", $time, tiles_loaded, fshow(msg.body));
            end
        endaction

        $display("[%0t] TEST: Multi-set test passed! Stored and loaded %0d tiles.", $time, total_tiles);
        repeat(20) noAction;

        test_success();
    endseq);

endmodule

// Test 3: PASSTHROUGH preserves the stored stop token.
//
// Cut-through mode never chops the stream by rank, so a tile must come back
// out carrying the stop level it went in with. It did not: the passthrough
// self-read (`phase8_passthrough_self_read`) has no token to derive from and
// hardcodes `st: 0` in its PMUReadReq, and the read side then applied
// `tt.st = rg_rank + load_st` -- rewriting EVERY passthrough tile's stop token
// to `rg_rank`. Downstream that surfaces as
// "BinaryMap received inputs with different stop tokens".
//
// The bug survived because `eliminate_streamify` was silently dropping
// `passthrough` when it fused Bufferize+Streamify, so the flag never reached
// hardware through the standard [T1] idiom and this path was dead code. Both
// halves are fixed; this pins the hardware half.
module mkBSVPMUPassthroughStopTokenTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    FIFOF#(ChannelMessageBits) neighbor_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False));

    (* no_implicit_conditions, fire_when_enabled *)
    rule grant_offchip_credits;
        pmu_unit.offchip_read_credit_grant(True);
        pmu_unit.offchip_write_credit_grant(True);
    endrule

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };
    function ChannelMessage makeTileMsg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile t, st, 0), id: gid };
    endfunction

    // Stop tokens fed in, in order. RANK IS 1, so the pre-fix behaviour
    // (tt.st = rg_rank + 0) collapses all of them to 1 -- which is why the
    // third tile's st=2 is the discriminating one.
    Reg#(UInt#(32)) rg_seen <- mkReg(0);
    Reg#(Bool)      rg_bad  <- mkReg(False);
    Reg#(UInt#(32)) rg_spin <- mkReg(0);

    mkAutoFSM(seq
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize
                BufferizeConfig { size_hint: 0,
                    passthrough: True,          // <-- the mode under test
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096, accum_reduces_t_st_level: False,
                    token_promotes_t_st_level: False,
                    evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig { count: 0, rank: 1, promotes: True },
                    parallel: tagged Invalid
                };
            let _st <- pmu_unit.set_new_config(cfg);
        endaction
        action noAction; endaction

        action input_fifos[0].enq(pack(makeTileMsg(10, 0))); endaction
        action input_fifos[0].enq(pack(makeTileMsg(11, 0))); endaction
        // st=2 closes an outer level; passthrough must not flatten it.
        action input_fifos[0].enq(pack(makeTileMsg(12, 2))); endaction
        // Passthrough needs the data-input end token: `phase7_end_token_
        // passthrough` sets rg_pt_end_stored, which is what lets the read side
        // finish. Without it the unit stores and never terminates.
        action
            input_fifos[0].enq(pack(ChannelMessage { body: tagged Tag_EndToken, id: gid }));
        endaction

        // Passthrough self-reads: no token feedback needed. Bounded so a
        // non-emitting passthrough FAILS instead of hanging the suite.
        while (rg_seen < 3 && rg_spin < 4000) action
            rg_spin <= rg_spin + 1;
            if (output_fifos[0].notEmpty) begin
                ChannelMessage msg = unpack(output_fifos[0].first);
                output_fifos[0].deq;
                if (msg.body matches tagged Tag_Data .it) begin
                    let {d, st, t_st} = it;
                    StopToken want = (rg_seen == 2) ? 2 : 0;
                    $display("[%0t] PT: tile %0d out st=%0d (want %0d)",
                             $time, rg_seen, st, want);
                    if (st != want) rg_bad <= True;
                end
                rg_seen <= rg_seen + 1;
            end
        endaction

        repeat(40) noAction;
        action
            if (rg_seen < 3) begin
                $display("VERDICT: FAIL -- passthrough emitted only %0d of 3 tiles (timed out)", rg_seen);
                test_failure();
            end else if (rg_bad) begin
                $display("VERDICT: FAIL -- passthrough rewrote the stored stop tokens");
                test_failure();
            end else begin
                $display("VERDICT: OK -- passthrough preserved stored stop tokens");
            end
        endaction
        test_success();
    endseq);
endmodule
