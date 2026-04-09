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
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False), oc_hub, 0);

    Reg#(ChannelMessage) token_message <- mkRegU;
    Reg#(UInt#(32)) tiles_received <- mkReg(0);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    function ChannelMessage makeTileMsg(Tile t, StopToken st);
        return ChannelMessage {
            body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
            id: gid, ctr: 0
        };
    endfunction

    mkAutoFSM(seq
        // Configure PMU with rank=1
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize
                BufferizeConfig {
                    rank: 1,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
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
            if (tok.body matches tagged Tag_Inner .it) begin
                let {inner_data, st, inner_count, end_tok} = it;
                tok.body = tagged Tag_Inner tuple4(inner_data, st + 1, 0, end_tok);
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
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False), oc_hub, 0);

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
                BufferizeConfig {
                    rank: unpack(truncate(pack(total_tiles))),
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
                };
            let _st <- pmu_unit.set_new_config(cfg);
        endaction


        // Store tiles: all with st=0 except last with st=rank
        while (tiles_stored < total_tiles) action
            StopToken st = (tiles_stored == total_tiles - 1)
                ? unpack(truncate(pack(total_tiles))) : 0;
            Tile t = extend(pack(tiles_stored));
            ChannelMessage msg = ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile t, st, 0, 0),
                id: gid, ctr: 0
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
            if (tok.body matches tagged Tag_Inner .it) begin
                let {inner_data, st, inner_count, end_tok} = it;
                tok.body = tagged Tag_Inner tuple4(inner_data, st, 0, end_tok);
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

// Test 3: Preemption test (store partial, reconfigure, restore, continue)
module mkBSVPMUPreemptionTest(Test);

    Vector#(4, FIFOF#(ChannelMessageBits)) input_fifos  <- replicateM(mkPipelineFIFOF);
    Vector#(4, FIFOF#(ChannelMessageBits)) output_fifos <- replicateM(mkPipelineFIFOF);

    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);

    FIFOF#(ChannelMessageBits) neighbor_in  <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiBypass;

    let pmu_unit <- mkMemoryUnit(input_fifos, output_fifos, my_id, 0, 0, 0,
                                  neighbor_in, neighbor_out, replicate(False), oc_hub, 0);

    Reg#(Maybe#(ReconfigurableMemoryUnitState)) saved_state <- mkReg(tagged Invalid);

    GlobalPortID gid = GlobalPortID {
        sid: StreamID { id: 0, compute_type: ComputeType_PMU }, pid: 0
    };

    mkAutoFSM(seq
        // Configure
        action
            my_id <= tagged Valid gid;
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize
                BufferizeConfig {
                    rank: 2,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
                };
            let _st <- pmu_unit.set_new_config(cfg);
        endaction


        // Store 1 tile (partial stream, st=0 < rank=2 so no token emitted)
        action
            ChannelMessage msg = ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile 42, 0, 0, 0),
                id: gid, ctr: 0
            };
            input_fifos[0].enq(pack(msg));
            $display("[%0t] TEST: Stored partial tile before preemption", $time);
        endaction

        repeat(10) noAction;

        // Reconfigure (preempt) -- save state
        action
            Maybe#(ReconfigurableMemoryUnitConfig) cfg = tagged Valid tagged Tag_Bufferize
                BufferizeConfig {
                    rank: 2,
                    data_input_idx: 0,
                    token_input_idx: 1,
                    token_output_idx: 1,
                    data_output_idx: 0,
                    storage_limit: 4096
                };
            let st <- pmu_unit.set_new_config(cfg);
            saved_state <= st;
            $display("[%0t] TEST: Preempted! Saved state: ", $time, fshow(st));
        endaction

        // Restore state
        action
            pmu_unit.set_state(saved_state);
            $display("[%0t] TEST: Restored state", $time);
        endaction

        // Store 1 more tile with st=2 (>= rank=2, triggers token)
        action
            ChannelMessage msg = ChannelMessage {
                body: tagged Tag_Inner tuple4(tagged Tag_Tile 99, 2, 0, 0),
                id: gid, ctr: 0
            };
            input_fifos[0].enq(pack(msg));
            $display("[%0t] TEST: Stored second tile after restore", $time);
        endaction

        // Wait for token
        while (!output_fifos[1].notEmpty) noAction;

        action
            ChannelMessage msg = unpack(output_fifos[1].first);
            output_fifos[1].deq;
            $display("[%0t] TEST: Got token after preemption/restore: ", $time, fshow(msg.body));
        endaction

        $display("[%0t] TEST: Preemption test passed!", $time);
        repeat(20) noAction;
        test_success();
    endseq);

endmodule
