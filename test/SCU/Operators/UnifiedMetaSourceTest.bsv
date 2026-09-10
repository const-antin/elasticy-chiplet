import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import MetaInstructions::*;
import Configs::*;
import UnifiedMeta::*;

// Both dynamic and fixed counters run on the actual shared engine. Input
// presentation and commit accounting are separate rules, matching stage FIFOs.
module mkCounterSourceCheck#(Bool dynamicCount)(Empty);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(UInt#(4)) received <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    let sourceID = GlobalPortID {sid: StreamID {id: 9, compute_type: ComputeType_IO}, pid: 0};
    let outputID = GlobalPortID {sid: sid, pid: 1};
    Bool ready = !(cycle >= 4 && cycle <= 7);
    UInt#(4) total = dynamicCount ? 6 : 4;
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 50) begin $display("FAIL counter timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaCount; c.triggered = True; c.dynamic_count = dynamicCount;
        c.parameters[0] = 1; c.inputs[0] = tagged Valid 0; c.outputs[0] = tagged Valid 1;
        if (dynamicCount)
            dut.set_new_config(tagged Valid (tagged Tag_FlatMapCounter FlatMapCounterConfig {input_idx: 0, output_idx: 1}), sid);
        else
            dut.set_new_config(tagged Valid (tagged Tag_Counter CounterConfig {input_idx: tagged Valid 0, output_idx: 1, max: 1}), sid);
    endrule
    rule feed(cycle > 0 && sent < 5);
        UInt#(32) count = sent == 0 ? 0 : (sent == 3 ? 4 : 1);
        ChannelMessage msg = ChannelMessage {id: sourceID,
            body: sent == 4 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(count)), 1, 3)};
        dut.recv[0].datain(pack(msg));
    endrule
    rule accepted(cycle > 0 && sent < 5);
        if (dut.recv[0].accept) begin
            if (!ready) begin $display("FAIL stalled counter lost trigger"); $finish(1); end
            sent <= sent + 1;
        end
    endrule
    rule drain(cycle > 0 && !ended && ready);
        if (dut.send[0].dataout matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.id != outputID) begin $display("FAIL counter generated ID ", fshow(msg.id)); $finish(1); end
            if (received == total) begin
                if (msg.body != tagged Tag_EndToken) begin $display("FAIL counter missing End"); $finish(1); end
                ended <= True;
            end else if (msg.body matches tagged Tag_Data {tagged Tag_Tile .value, .st, .tst}) begin
                UInt#(4) expected = dynamicCount && received >= 2 ? received - 2 : 0;
                Bool last = !dynamicCount || received < 2 || received == 5;
                if (value != zeroExtend(pack(expected)) || st != (last ? 2 : 0) || tst != 3) begin
                    $display("FAIL counter item %0d: ", received, fshow(msg)); $finish(1);
                end
                received <= received + 1;
            end else begin $display("FAIL counter expected data"); $finish(1); end
            dut.send[0].ack;
        end else if (!(dynamicCount && cycle == 1)) begin
            $display("FAIL counter II=1 bubble cycle %0d", cycle); $finish(1);
        end
    endrule
    rule finish(ended);
        if (sent != 5 || !dut.all_outputs_end_token_dequeued) begin $display("FAIL counter completion"); $finish(1); end
        $display("PASS counter dynamic=%0d II=1, zero/one counts, stalls, IDs and End", dynamicCount); $finish(0);
    endrule
endmodule

module mkUnifiedMetaCounterSourceTest(Empty);
    let check <- mkCounterSourceCheck(False);
endmodule
module mkUnifiedMetaDynamicCounterSourceTest(Empty);
    let check <- mkCounterSourceCheck(True);
endmodule

// Repeated references retain their source ID and deallocate only on the final
// accepted copy. A second independent engine verifies zero repeats consume data.
module mkUnifiedMetaRepeatSourceTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let zero <- mkUnifiedMeta(1);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(4)) sent <- mkReg(0);
    Reg#(UInt#(4)) zeroSent <- mkReg(0);
    Reg#(UInt#(4)) received <- mkReg(0);
    Reg#(Bool) ended <- mkReg(False);
    Reg#(Bool) zeroEnded <- mkReg(False);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    let sourceID = GlobalPortID {sid: StreamID {id: 9, compute_type: ComputeType_IO}, pid: 0};
    Bool ready = !(cycle >= 2 && cycle <= 4);
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 40) begin $display("FAIL repeat timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaRepeat; c.parameters[0] = 3;
        c.inputs[0] = tagged Valid 0; c.outputs[0] = tagged Valid 1;
        dut.set_new_config(tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 0, output_idx: 1, num_repeats: 3}), sid);
        zero.set_new_config(tagged Valid (tagged Tag_RepeatStatic RepeatStaticConfig {input_idx: 0, output_idx: 1, num_repeats: 0}), sid);
    endrule
    rule feed(cycle > 0 && sent < 2);
        dut.recv[0].datain(pack(ChannelMessage {id: sourceID,
            body: sent == 1 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Ref tuple2(64'h1234, True), 1, 3)}));
    endrule
    rule feedZero(cycle > 0 && zeroSent < 2);
        zero.recv[0].datain(pack(ChannelMessage {id: sourceID,
            body: zeroSent == 1 ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 99, 1, 3)}));
    endrule
    rule accepted(cycle > 0);
        if (dut.recv[0].accept) sent <= sent + 1;
        if (zero.recv[0].accept) zeroSent <= zeroSent + 1;
    endrule
    rule drain(cycle > 0 && !ended && ready);
        if (dut.send[0].dataout matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.id != sourceID) begin $display("FAIL repeat source ID"); $finish(1); end
            if (received == 3) begin
                if (msg.body != tagged Tag_EndToken) begin $display("FAIL repeat missing End"); $finish(1); end
                ended <= True;
            end else if (msg.body matches tagged Tag_Data {tagged Tag_Ref {.address, .free}, .st, .tst}) begin
                if (address != 64'h1234 || free != (received == 2) || st != (received == 2 ? 2 : 0) || tst != 3) begin
                    $display("FAIL repeated reference %0d: ", received, fshow(msg)); $finish(1);
                end
                received <= received + 1;
            end else begin $display("FAIL expected reference"); $finish(1); end
            dut.send[0].ack;
        end else begin $display("FAIL repeat II=1 bubble"); $finish(1); end
    endrule
    rule drainZero(cycle > 0 && !zeroEnded);
        if (zero.send[0].dataout matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body != tagged Tag_EndToken || msg.id != sourceID) begin $display("FAIL zero repeat emitted data"); $finish(1); end
            zero.send[0].ack; zeroEnded <= True;
        end
    endrule
    rule finish(ended && zeroEnded);
        if (sent != 2 || zeroSent != 2 || !dut.all_outputs_end_token_dequeued || !zero.all_outputs_end_token_dequeued) begin
            $display("FAIL repeat completion"); $finish(1);
        end
        $display("PASS RepeatStatic II=1, stalls, final reference flag, zero repeats and End"); $finish(0);
    endrule
endmodule
