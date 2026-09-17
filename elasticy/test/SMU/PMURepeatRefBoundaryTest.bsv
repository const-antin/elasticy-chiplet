import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;
import TestBase::*;

// Reference replay must hide a stored logical boundary on intermediate
// copies, then emit the reference's boundary on the deallocating copy.
module mkPMURepeatRefBoundaryTest(Test);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    FIFOF#(ChannelMessageBits) neighbor_in <- mkFIFOF;
    FIFOF#(ChannelMessageBits) neighbor_out <- mkFIFOF;
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Invalid);
    let memory <- mkMemoryUnit(inputs, outputs, my_id, 0, 0, 0, neighbor_in, neighbor_out, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Data) token <- mkRegU;
    rule tick; cycle <= cycle + 1; endrule
    rule timeout if (cycle > 5000);
        $display("ERROR: reference replay boundary timeout, received=%0d", received);
        test_failure();
    endrule
    rule grant_credits;
        memory.offchip_read_credit_grant(True);
        memory.offchip_write_credit_grant(True);
    endrule
    rule drain if (cycle % 3 == 0);
        ChannelMessage msg = unpack(outputs[0].first);
        if (msg.body matches tagged Tag_Data {.data, .st, .tst} &&& data matches tagged Tag_Tile .tile) begin
            TileSt expected = received == 2 ? 1 : 0;
            if (received >= 3 || tile != 7 || tst != expected) begin
                $display("ERROR: replay %0d expected t_st=%0d got %0d, tile=%h", received, expected, tst, tile);
                test_failure();
            end
            received <= received + 1;
            outputs[0].deq();
        end
    endrule
    function ChannelMessageBits request(Bool final_copy);
        case (token) matches
            tagged Tag_Ref .ref_data: return pack(ChannelMessage {
                body: tagged Tag_Data tuple3(tagged Tag_Ref tuple2(tpl_1(ref_data), final_copy),
                    final_copy ? 1 : 0, 0), id: gid});
            default: return ?;
        endcase
    endfunction
    mkAutoFSM(seq
        action my_id <= tagged Valid gid; endaction
        action
            let unused <- memory.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig { size_hint: 0,
                rank: 2, data_input_idx: 0, data_output_idx: 0,
                token_input_idx: 1, token_output_idx: 1, storage_limit: 5,
                evict_priority: tagged Valid 4, accum_rank: tagged Invalid,
                repeat_cfg: RepeatConfig {count: 0, rank: 2, promotes: False},
                parallel: tagged Invalid, accum_reduces_t_st_level: False,
                token_promotes_t_st_level: True, passthrough: False
            });
        endaction
        action inputs[0].enq(pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile 7, 2, 3), id: gid})); endaction
        action
            ChannelMessage msg = unpack(outputs[1].first);
            if (msg.body matches tagged Tag_Data {.data, .st, .tst}) token <= data;
            else test_failure();
            outputs[1].deq();
        endaction
        action inputs[1].enq(request(False)); endaction
        await(received == 1);
        action inputs[1].enq(request(False)); endaction
        await(received == 2);
        action inputs[1].enq(request(True)); endaction
        await(received == 3);
        test_success();
    endseq);
endmodule
