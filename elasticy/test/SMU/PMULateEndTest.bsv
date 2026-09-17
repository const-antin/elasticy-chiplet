import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;
import TestBase::*;

// The final data read can retire before the source's trailing End arrives.
// Internal replay must still emit exactly one End after that late close.
module mkPMULateEndTest(Test);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let memory <- mkMemoryUnit(inputs, outputs, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) sent_end <- mkReg(False);
    Reg#(Bool) saw_end <- mkReg(False);
    rule tick; cycle <= cycle + 1; endrule
    rule timeout if (cycle > 2000);
        $display("ERROR: late End timeout, received=%0d sent_end=%0d saw_end=%0d", received, sent_end, saw_end);
        test_failure();
    endrule
    rule grant_credits;
        memory.offchip_read_credit_grant(True);
        memory.offchip_write_credit_grant(True);
    endrule
    rule drain if (cycle % 3 == 0);
        ChannelMessage msg = unpack(outputs[0].first);
        outputs[0].deq();
        if (msg.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            if (received >= 2 || tile != zeroExtend(pack(received + 7))) begin
                $display("ERROR: late End payload count=%0d tile=%h", received, tile);
                test_failure();
            end
            received <= received + 1;
        end else if (msg.body matches tagged Tag_EndToken) begin
            if (!sent_end || received != 2 || saw_end) test_failure();
            saw_end <= True;
        end else test_failure();
    endrule
    mkAutoFSM(seq
        action my_id <= tagged Valid gid; endaction
        action
            let unused <- memory.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                rank: 1, data_input_idx: 0, data_output_idx: 0,
                token_input_idx: 0, token_output_idx: 0, storage_limit: 5,
                evict_priority: tagged Valid 3, accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig {count: 1, rank: 1, promotes: True},
                parallel: tagged Invalid, accum_reduces_t_st_level: False,
                token_promotes_t_st_level: False, passthrough: False
            });
        endaction
        action inputs[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 7, 0, 0), id: gid})); endaction
        action inputs[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 8, 1, 1), id: gid})); endaction
        await(received == 2);
        delay(32);
        action
            inputs[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
            sent_end <= True;
        endaction
        await(saw_end);
        delay(8);
        test_success();
    endseq);
endmodule
