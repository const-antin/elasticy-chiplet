import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import MetaInstructions::*;
import UnifiedMeta::*;

function Action require(Bool condition, String reason);
    action if (!condition) begin $display("FAIL %s", reason); $finish(1); end endaction
endfunction

module mkUnifiedMetaReshapeTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(16)) tx <- mkReg(0);
    Reg#(UInt#(16)) rx <- mkReg(0);
    Wire#(Bool) expected_accept <- mkDWire(False);
    rule tick;
        cycle <= cycle+1;
        if (cycle > 100) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaChunk; c.parameters[0] = 3; c.parameters[1] = 0;
        c.fill = 3; c.pad_enabled = True;
        c.inputs[0] = tagged Valid 0; c.outputs[0] = tagged Valid 0;
        dut.set_instruction(tagged Valid c,sid);
    endrule
    rule feed(cycle > 0 && tx <= 7);
        StopToken st = tx < 6 ? (tx % 3 == 2 ? 1 : 0) : 1;
        ChannelMessage m = ChannelMessage {
            body: tx < 7 ? tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(tx+100)),st,truncate(tx % 4)) : tagged Tag_EndToken,
            id: GlobalPortID {sid: StreamID {id: tx+100, compute_type: ComputeType_MU}, pid: 0}};
        dut.recv[0].datain(pack(m));
    endrule
    rule monitor(cycle > 0);
        require(dut.recv[0].accept == expected_accept, "UnifiedMetaReshape upstream released closing data before final pad");
        if (dut.recv[0].accept) tx <= tx+1;
    endrule
    rule drain(cycle > 0);
        if (dut.send[0].dataout matches tagged Valid .bits) begin
            ChannelMessage m = unpack(bits);
            if (rx < 9) begin
                Tile expected_value = rx < 7 ? zeroExtend(pack(rx+100)) : scalar_to_tile(3);
                StopToken expected_st = 0;
                if (rx == 2 || rx == 5 || rx == 8) expected_st = 2;
                TileSt expected_tst = rx < 7 ? truncate(rx % 4) : 0;
                require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile expected_value,expected_st,expected_tst), "UnifiedMetaReshape rendered payload/st/tst trace");
                require(m.id.sid.id == (rx < 7 ? rx+100 : 106), "UnifiedMetaReshape source ID preserved through padding");
                if (rx < 6) require(cycle == rx+1, "UnifiedMetaReshape no-padding II1");
            end else begin
                require(rx == 9 && m.body == tagged Tag_EndToken && m.id.sid.id == 107, "UnifiedMetaReshape terminal End trace");
            end
            // Stop after the continuous prefix, then independently stall
            // real data, intermediate pads, final pads and the End token.
            if (rx < 6 || cycle % 3 == 0) begin
                dut.send[0].ack;
                expected_accept <= rx < 6 || rx >= 8;
                rx <= rx+1;
            end
        end else if (cycle <= 6) require(False, "UnifiedMetaReshape first or subsequent output bubble");
    endrule
    rule finish(cycle == 70);
        require(tx == 8 && rx == 10 && dut.all_outputs_end_token_dequeued, "UnifiedMetaReshape completion");
        $display("PASS UnifiedMetaReshape II1, rendered padding, held closing data, stalls, stop tokens and End"); $finish(0);
    endrule
endmodule

module mkUnifiedMetaGridReshapeTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(16)) tx <- mkReg(0);
    Reg#(UInt#(16)) rx <- mkReg(0);
    Wire#(Bool) expected_accept <- mkDWire(False);
    rule tick;
        cycle <= cycle+1;
        if (cycle > 100) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaGridChunk; c.parameters[0] = 2; c.parameters[1] = 2; c.parameters[2] = 2;
        c.fill = 3; c.pad_enabled = True;
        c.inputs[0] = tagged Valid 0; c.outputs[0] = tagged Valid 0;
        dut.set_instruction(tagged Valid c,sid);
    endrule
    rule feed(cycle > 0 && tx <= 10);
        StopToken st = tx < 8 ? (tx % 4 == 3 ? 2 : (tx % 4 == 1 ? 1 : 0)) : (tx == 9 ? 3 : 0);
        ChannelMessage m = ChannelMessage {
            body: tx < 10 ? tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(tx+100)),st,truncate(tx % 4)) : tagged Tag_EndToken,
            id: GlobalPortID {sid: StreamID {id: tx+100, compute_type: ComputeType_MU}, pid: 0}};
        dut.recv[0].datain(pack(m));
    endrule
    rule monitor(cycle > 0);
        require(dut.recv[0].accept == expected_accept, "UnifiedMetaGridReshape upstream released closing data before final pad");
        if (dut.recv[0].accept) tx <= tx+1;
    endrule
    rule drain(cycle > 0);
        if (dut.send[0].dataout matches tagged Valid .bits) begin
            ChannelMessage m = unpack(bits);
            if (rx < 16) begin
                Tile expected_value = rx < 10 ? zeroExtend(pack(rx+100)) : scalar_to_tile(3);
                StopToken expected_st = 0;
                if (rx < 8) expected_st = rx == 7 ? 3 : (rx % 4 == 3 ? 2 : (rx % 4 == 1 ? 1 : 0));
                else if (rx == 9 || rx == 11) expected_st = 2;
                else if (rx == 13) expected_st = 1;
                else if (rx == 15) expected_st = 4;
                TileSt expected_tst = 0;
                require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile expected_value,expected_st,expected_tst), "UnifiedMetaGridReshape rendered payload/st/tst trace");
                require(m.id.sid.id == (rx < 10 ? rx+100 : 109), "UnifiedMetaGridReshape source ID preserved through padding");
                if (rx < 8) require(cycle == rx+1, "UnifiedMetaGridReshape no-padding II1");
            end else begin
                require(rx == 16 && m.body == tagged Tag_EndToken && m.id.sid.id == 110, "UnifiedMetaGridReshape terminal End trace");
            end
            // Stop after the continuous prefix, then independently stall
            // real data, intermediate pads, final pads and the End token.
            if (rx < 8 || cycle % 3 == 0) begin
                dut.send[0].ack;
                expected_accept <= rx < 9 || rx >= 15;
                rx <= rx+1;
            end
        end else if (cycle <= 8) require(False, "UnifiedMetaGridReshape first or subsequent output bubble");
    endrule
    rule finish(cycle == 70);
        require(tx == 11 && rx == 17 && dut.all_outputs_end_token_dequeued, "UnifiedMetaGridReshape completion");
        $display("PASS UnifiedMetaGridReshape II1, rendered padding, held closing data, stalls, stop tokens and End"); $finish(0);
    endrule
endmodule
