import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

// Exercise the predecessor from the Qwen placement: rank2/accum_rank4,
// with an external reference loop. Delay the loop's genuine trailing End
// after acknowledging the output Ends, as a routed loop can do. Completion
// must wait for that input to be consumed before admitting the next SID.
module mkPMUInputCompletionTest(Empty);
    // Registered inputs and loopback model the routed return delay. Bypass
    // outputs preserve the PMU's static accept-before-output schedule; a third
    // registered boundary here creates an unsupported Bluesim scheduling cycle.
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkBypassFIFOF);
    FIFOF#(ChannelMessageBits) loopback <- mkSizedFIFOF(4);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 1, compute_type: ComputeType_PMU}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid gid);
    let unit <- mkMemoryUnit(inputs, outputs, id, 0, 0, 0, replicate(False));
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(Bool) got_data <- mkReg(False);
    Reg#(Bool) got_data_end <- mkReg(False);
    Reg#(Bool) got_ref_end <- mkReg(False);
    Reg#(Bool) returned_end <- mkReg(False);
    Reg#(Bool) transitioned <- mkReg(False);
    Reg#(Bool) completion_reported <- mkReg(False);

    rule tick;
        cycle <= cycle + 1;
    endrule
    rule credits;
        unit.offchip_read_credit_grant(True);
        unit.offchip_write_credit_grant(True);
    endrule
    rule timeout (cycle == 4000);
        $display("FAIL: PMU input completion timeout"); $finish(1);
    endrule
    rule configure (!configured);
        unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint: 8, passthrough: False, rank: 2,
            data_input_idx: 1, token_input_idx: 0, token_output_idx: 1, data_output_idx: 0,
            storage_limit: 5, accum_reduces_t_st_level: True, token_promotes_t_st_level: False,
            evict_priority: tagged Valid 4, accum_rank: tagged Valid 4,
            repeat_cfg: RepeatConfig {count: 0, rank: 2, promotes: False}, parallel: tagged Invalid });
        configured <= True;
    endrule
    rule send_data (configured && sent < 9);
        ChannelMessage cm = ChannelMessage {id: gid, body: tagged Tag_EndToken};
        if (sent < 8)
            cm.body = tagged Tag_Data tuple3(tagged Tag_Tile 0, sent == 7 ? 5 : 2, sent == 7 ? 3 : 1);
        inputs[1].enq(pack(cm));
        sent <= sent + 1;
    endrule
    rule capture_ref (configured && !transitioned && outputs[1].notEmpty);
        ChannelMessage cm = unpack(outputs[1].first);
        if (cm.body matches tagged Tag_Data {.d, .st, .tst} &&& d matches tagged Tag_Ref {.addr, .*})
            cm.body = tagged Tag_Data tuple3(tagged Tag_Ref tuple2(addr, True), st, tst);
        if (cm.body matches tagged Tag_EndToken) got_ref_end <= True;
        loopback.enq(pack(cm));
        outputs[1].deq;
    endrule
    rule return_ref (loopback.notEmpty);
        ChannelMessage cm = unpack(loopback.first);
        Bool is_end = channel_message_inner_stream_end(cm);
        // Timed network delay avoids a combinational dependency from the
        // output dequeue back into the production pipeline input FIFO.
        if (!is_end || cycle >= 2000) begin
            inputs[0].enq(loopback.first);
            loopback.deq;
            if (is_end) returned_end <= True;
        end
    endrule
    rule consume (configured && !transitioned && outputs[0].notEmpty);
        ChannelMessage cm = unpack(outputs[0].first);
        outputs[0].deq;
        case (cm.body) matches
            tagged Tag_Data {.d, .st, .tst}: begin
                if (got_data || d != tagged Tag_Tile 0 || st != 4) begin
                    $display("FAIL: accumulator payload/count/stop"); $finish(1);
                end
                got_data <= True;
            end
            tagged Tag_EndToken: begin
                if (!got_data || got_data_end) begin
                    $display("FAIL: duplicate/early data End"); $finish(1);
                end
                got_data_end <= True;
            end
            default: begin $display("FAIL: unexpected output"); $finish(1); end
        endcase
    endrule
    rule observe_completion (configured && !completion_reported && got_data_end && got_ref_end
                                   && unit.all_outputs_end_token_dequeued);
        if (!unit.external_inputs_closed) begin
            $display("FAIL: PMU completion without external input closure"); $finish(1);
        end
        if (!returned_end || inputs[0].notEmpty || inputs[1].notEmpty) begin
            $display("FAIL: prior accumulator reports done before consuming its reference End");
            $finish(1);
        end else completion_reported <= True;
    endrule
    rule check_external_input_ownership (configured && !transitioned && !returned_end);
        if (unit.external_inputs_closed) begin
            $display("FAIL: external reference End did not retain input ownership"); $finish(1);
        end
    endrule
    // The scheduler records done before applying the next configuration.
    (* preempts = "admit_next_configuration, (observe_completion, consume, capture_ref)" *)
    rule admit_next_configuration (completion_reported && !transitioned);
            unit.set_new_config(tagged Valid tagged Tag_Shuffle ShuffleConfig {
                data_input_idx: 0, index_input_idx: 1, data_output_idx: 0, index_output_idx: 1,
                num_buckets: 1, rank: 1, logical_rank: 1, index_offset: 0, evict_priority: tagged Valid 1 });
            GlobalPortID next_id = gid;
            next_id.sid.id = 2;
            id <= tagged Valid next_id;
            transitioned <= True;
    endrule
    rule complete (transitioned);
        $display("PASS: accumulator consumed all input Ends before Shuffle reconfiguration");
        $finish(0);
    endrule
endmodule
