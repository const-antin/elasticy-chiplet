import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import UnifiedMeta::*;

// Three real Reassemble data streams: two selected singleton rows and an
// empty, never-selected lane. Their genuine Ends arrive independently after
// the selector closes. Output closure and reconfiguration must wait for all.
module mkReassembleInputCompletionTest(Empty);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(Bool) swap_ends <- mkReg(False);
    Vector#(NUM_PORTS, Reg#(UInt#(3))) sent <- replicateM(mkReg(0));
    Reg#(UInt#(3)) received <- mkReg(0);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 7, compute_type: ComputeType_IO}, pid: 0};
    GlobalPortID selector_id = GlobalPortID {sid: gid.sid, pid: 3};
    function ChannelMessageBits datum(Tile value, StopToken st);
        return pack(ChannelMessage {id: gid, body: tagged Tag_Data tuple3(tagged Tag_Tile value, st, 1)});
    endfunction
    function ChannelMessageBits ending();
        return pack(ChannelMessage {id: gid, body: tagged Tag_EndToken});
    endfunction
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule configure (cycle == 0);
        let swapped <- $test$plusargs("swap-ends");
        swap_ends <= swapped;
        Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(UInt#(TLog#(NUM_PORTS)))) ports = replicate(tagged Invalid);
        ports[0] = tagged Valid 0; ports[1] = tagged Valid 1; ports[2] = tagged Valid 2;
        Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partitions = replicate(0);
        partitions[0] = 1; partitions[1] = 2; partitions[2] = 3;
        dut.set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
            input_idx: ports, output_idx: 0, num_inputs: 3, sel_fifo_idx: 3,
            idx_lo: 0, idx_hi: 2, partition_indices: partitions, hold_rank: 2 }, gid.sid);
    endrule
    rule selector (cycle > 0 && sent[0] < 2);
        dut.recv[0].datain(sent[0] == 0 ? datum(3, 2)
            : pack(ChannelMessage {id: selector_id, body: tagged Tag_EndToken}));
    endrule
    for (Integer p = 1; p < 3; p = p + 1) begin
        rule data_input (cycle > 0 && sent[p] < 2);
            UInt#(16) close_at = ((p == 1) != swap_ends) ? 40 : 70;
            if (sent[p] == 0 || cycle >= close_at)
                dut.recv[p].datain(sent[p] == 0 ? datum(fromInteger(p * 11), 2) : ending());
        endrule
    end
    rule unused_lane (cycle >= 5 && sent[3] == 0);
        dut.recv[3].datain(ending());
    endrule
    for (Integer p = 0; p < valueOf(NUM_PORTS); p = p + 1) begin
        rule accept_input (dut.recv[p].accept);
            sent[p] <= sent[p] + 1;
        endrule
    end
    rule output_stream (dut.send[0].dataout matches tagged Valid .raw);
        ChannelMessage cm = unpack(raw);
        if (received < 2) begin
            Tile value = received == 0 ? 11 : 22;
            StopToken stop = received == 0 ? 2 : 3;
            if (cm.body != tagged Tag_Data tuple3(tagged Tag_Tile value, stop, 1)) begin
                $display("FAIL: Reassemble payload/stop mismatch"); $finish(1);
            end
        end else if (received != 2 || cm.body != tagged Tag_EndToken || cm.id != selector_id || cycle < 70) begin
            $display("FAIL: Reassemble output End before all data input Ends were consumed"); $finish(1);
        end
        // Accept an unrelated empty-lane End while the first payload stalls,
        // then keep the final End offered after all input FIFOs have emptied.
        if ((received < 2 && cycle >= 10) || cycle >= 90) begin
            received <= received + 1;
            dut.send[0].ack;
        end
    endrule
    rule before_close (cycle == 30);
        if (dut.all_outputs_end_token_dequeued || received != 2 || sent[3] != 1) begin
            $display("FAIL: Reassemble premature completion or undrained empty lane"); $finish(1);
        end
    endrule
    rule stalled_end (cycle == 80);
        if (dut.all_outputs_end_token_dequeued || received != 2
            || sent[0] != 2 || sent[1] != 2 || sent[2] != 2 || sent[3] != 1) begin
            $display("FAIL: Reassemble lost input closure under output backpressure"); $finish(1);
        end
    endrule
    rule finish (cycle == 100);
        if (!dut.all_outputs_end_token_dequeued || received != 3
            || sent[0] != 2 || sent[1] != 2 || sent[2] != 2 || sent[3] != 1) begin
            $display("FAIL: Reassemble did not close all enabled inputs"); $finish(1);
        end
        $display("PASS: Reassemble consumed delayed and never-selected input Ends swap=%0d", swap_ends);
        $finish(0);
    endrule
endmodule
