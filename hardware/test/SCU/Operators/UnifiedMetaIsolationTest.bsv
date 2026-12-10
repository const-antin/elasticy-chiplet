import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import FIFOF::*;
import StmtFSM::*;
import ReconfigurableMetaUnit::*;
import TestBase::*;

// The wrapper must classify the SID before offering a selected FIFO head to
// the shared core. A foreign End must never terminate a configured operator.
module mkUnifiedMetaIsolationTest(Test);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
    StreamID own_sid = StreamID {id: 7, compute_type: ComputeType_MU};
    StreamID foreign_sid = StreamID {id: 8, compute_type: ComputeType_MU};
    GlobalPortID own_id = GlobalPortID {sid: own_sid, pid: 0};
    GlobalPortID foreign_id = GlobalPortID {sid: foreign_sid, pid: 3};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid own_id);
    let dut <- mkReconfigurableMetaUnit(inputs, outputs, my_id, 0);
    Reg#(UInt#(10)) cycles <- mkReg(0);
    Reg#(UInt#(2)) phase <- mkReg(0);
    Reg#(UInt#(3)) copy <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 700) begin $display("FAIL isolation timeout"); test_failure(); end
    endrule
    function ChannelMessage dataMsg(GlobalPortID id, Tile tile, StopToken st);
        return ChannelMessage {id: id, body: tagged Tag_Data tuple3(tagged Tag_Tile tile, st, 3)};
    endfunction
    function ChannelMessage endMsg(GlobalPortID id);
        return ChannelMessage {id: id, body: tagged Tag_EndToken};
    endfunction
    function Action expectMessage(Integer lane, ChannelMessage expected);
        return action
            ChannelMessage actual = unpack(outputs[lane].first);
            if (actual != expected) begin
                $display("FAIL isolation output lane=%0d phase=%0d", lane, phase);
                test_failure();
            end
            outputs[lane].deq;
        endaction;
    endfunction
    function Action noClaimedOutput();
        return action
            if (outputs[1].notEmpty || dut.all_outputs_end_token_dequeued) begin
                $display("FAIL foreign traffic entered operator or completed it"); test_failure();
            end
        endaction;
    endfunction
    mkAutoFSM(seq
        for (phase <= 0; phase < 2; phase <= phase + 1) seq
            action
                if (phase == 0) begin
                    Vector#(NUM_PORTS, Maybe#(PortID)) out_map = replicate(tagged Invalid);
                    out_map[0] = tagged Valid 1;
                    dut.set_new_config(tagged Valid tagged Tag_Broadcast BroadcastConfig {input_idx: 0, output_idx: out_map}, own_sid);
                end else
                    dut.set_new_config(tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 0, output_idx: 1, num_repeats: 3}, own_sid);
            endaction
            // Fill passthrough output 0, then hold another foreign data+End.
            inputs[0].enq(pack(dataMsg(foreign_id, 11, 2)));
            inputs[0].enq(pack(dataMsg(foreign_id, 12, 1)));
            delay(3);
            inputs[0].enq(pack(dataMsg(foreign_id, 13, 3)));
            inputs[0].enq(pack(endMsg(foreign_id)));
            delay(5);
            action
                ChannelMessage retained = unpack(inputs[0].first);
                if (retained != dataMsg(foreign_id, 13, 3) || outputs[0].notFull) begin
                    $display("FAIL foreign input consumed under passthrough backpressure"); test_failure();
                end
            endaction
            noClaimedOutput();
            expectMessage(0, dataMsg(foreign_id, 11, 2));
            expectMessage(0, dataMsg(foreign_id, 12, 1));
            expectMessage(0, dataMsg(foreign_id, 13, 3));
            expectMessage(0, endMsg(foreign_id));
            delay(2);
            noClaimedOutput();
            // Own SID on an unselected physical port also bypasses unchanged.
            inputs[2].enq(pack(dataMsg(own_id, 21, 2)));
            inputs[2].enq(pack(endMsg(own_id)));
            expectMessage(2, dataMsg(own_id, 21, 2));
            expectMessage(2, endMsg(own_id));
            noClaimedOutput();
            // Stall the first repeat group, with foreign traffic queued behind.
            inputs[0].enq(pack(dataMsg(own_id, 7, 2)));
            inputs[0].enq(pack(dataMsg(foreign_id, 14, 2)));
            delay(5);
            if (phase == 1) action
                ChannelMessage retained = unpack(inputs[0].first);
                if (retained != dataMsg(own_id, 7, 2) || dut.all_outputs_end_token_dequeued) begin
                    $display("FAIL repeat payload not held under backpressure"); test_failure();
                end
            endaction
            for (copy <= 0; copy < (phase == 0 ? 1 : 3); copy <= copy + 1)
                expectMessage(1, dataMsg(own_id, 7, phase == 0 ? 2 : (copy == 2 ? 3 : 0)));
            expectMessage(0, dataMsg(foreign_id, 14, 2));
            delay(2);
            noClaimedOutput();
            // A second group proves foreign traffic did not advance repeat state.
            inputs[0].enq(pack(dataMsg(own_id, 8, 2)));
            inputs[0].enq(pack(endMsg(own_id)));
            for (copy <= 0; copy < (phase == 0 ? 1 : 3); copy <= copy + 1)
                expectMessage(1, dataMsg(own_id, 8, phase == 0 ? 2 : (copy == 2 ? 3 : 0)));
            expectMessage(1, endMsg(own_id));
            await(dut.all_outputs_end_token_dequeued);
            delay(4);
            action
                for (Integer lane = 0; lane < valueOf(NUM_PORTS); lane = lane + 1)
                    if (inputs[lane].notEmpty || outputs[lane].notEmpty) begin
                        $display("FAIL isolation duplicate or retained message"); test_failure();
                    end
                $display("PASS wrapper SID isolation phase=%0d", phase);
            endaction
        endseq
        action $display("PASS Broadcast/RepeatStatic wrapper SID isolation and backpressure"); test_success(); endaction
    endseq);
endmodule
