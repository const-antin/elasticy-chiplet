import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;
import TestBase::*;

// Both lanes must sustain tx=1 with the production one-entry pipeline FIFOs.
// Cover same-port cut-through, remapped output, and ignored token/data aliasing.
module mkPMUPassthroughParallelLanesTest(Test);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let memory <- mkMemoryUnit(inputs, outputs, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) active_cycle <- mkReg(0);
    Reg#(UInt#(3)) scenario <- mkReg(0);
    Reg#(Bool) active <- mkReg(False);
    Vector#(2, Reg#(UInt#(32))) sent <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) received <- replicateM(mkReg(0));
    Vector#(2, Reg#(UInt#(32))) window_count <- replicateM(mkReg(0));
    Vector#(2, Reg#(Bool)) ended <- replicateM(mkReg(False));
    rule tick;
        cycle <= cycle + 1;
        if (active) active_cycle <= active_cycle + 1;
    endrule
    rule timeout (cycle > 20000);
        $display("TWO_LANE_FAIL timeout scenario=%0d received=%0d,%0d", scenario, received[0], received[1]);
        test_failure();
    endrule
    rule credits;
        memory.offchip_read_credit_grant(True);
        memory.offchip_write_credit_grant(True);
    endrule
    for (Integer lane=0; lane<2; lane=lane+1) begin
        Integer port = lane == 0 ? 0 : 2;
        rule feed (active && sent[lane] <= 2048);
            Tile tile = extend(pack(sent[lane]+1));
            ChannelMessage msg = ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile tile, 0, 0), id: gid};
            if (sent[lane] == 2048) msg.body = tagged Tag_EndToken;
            inputs[port].enq(pack(msg));
            sent[lane] <= sent[lane]+1;
        endrule
    end
    for (Integer port=0; port<3; port=port+1) begin
        Integer lane = port == 0 ? 0 : 1;
        rule drain (active && outputs[port].notEmpty
                    && (port == 0 || (scenario == 1 ? port == 1 : port == 2)));
            ChannelMessage msg = unpack(outputs[port].first);
            if (msg.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
                Tile expected = extend(pack(received[lane]+1));
                if (ended[lane] || received[lane] >= 2048 || tile != expected || st != 0 || tst != 0) begin
                    $display("TWO_LANE_FAIL scenario=%0d lane=%0d order=%0d", scenario, lane, received[lane]);
                    test_failure();
                end
                received[lane] <= received[lane]+1;
                if (active_cycle >= 64 && active_cycle < 1088)
                    window_count[lane] <= window_count[lane]+1;
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (ended[lane] || received[lane] != 2048) begin
                    $display("TWO_LANE_FAIL early/duplicate End scenario=%0d lane=%0d", scenario, lane);
                    test_failure();
                end
                ended[lane] <= True;
            end else begin
                $display("TWO_LANE_FAIL unexpected message"); test_failure();
            end
            outputs[port].deq;
        endrule
    end
    mkAutoFSM(seq
        action my_id <= tagged Valid gid; endaction
        for (scenario <= 0; scenario < 3; scenario <= scenario + 1) seq
            action
                let unused <- memory.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
                    size_hint: 0, rank: 1, data_input_idx: 2, data_output_idx: scenario == 1 ? 1 : 2,
                    token_input_idx: scenario == 2 ? 2 : 3, token_output_idx: 3, storage_limit: 65535,
                    evict_priority: tagged Invalid, accum_rank: tagged Invalid,
                    repeat_cfg: RepeatConfig {count: 0, rank: 1, promotes: False},
                    parallel: tagged Invalid, accum_reduces_t_st_level: False,
                    token_promotes_t_st_level: False, passthrough: True });
            endaction
            delay(700);
            action
                active_cycle <= 0;
                for (Integer lane=0; lane<2; lane=lane+1) begin
                    sent[lane] <= 0; received[lane] <= 0;
                    window_count[lane] <= 0; ended[lane] <= False;
                end
                active <= True;
            endaction
            await(ended[0] && ended[1] && memory.all_outputs_end_token_dequeued);
            action
                active <= False;
                $display("TWO_LANE_SUMMARY scenario=%0d lane0=%0d lane2=%0d received0=%0d received2=%0d",
                         scenario, window_count[0], window_count[1], received[0], received[1]);
                if (window_count[0] != 1024 || window_count[1] != 1024) begin
                    $display("TWO_LANE_FAIL independent lanes must each sustain tx=1");
                    test_failure();
                end
            endaction
        endseq
        $display("TWO_LANE_PASS all scenarios, ordered data and End retirement");
        test_success();
    endseq);
endmodule
