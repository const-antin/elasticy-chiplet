import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import MetaInstructions::*;
import UnifiedMeta::*;

function ChannelMessageBits testData(UInt#(16) value, StopToken st, TileSt tst);
    return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)), st, tst),
        id: GlobalPortID {sid: StreamID {id: value, compute_type: ComputeType_MU}, pid: 0}});
endfunction
function ChannelMessageBits testEnd(UInt#(16) value);
    return pack(ChannelMessage {body: tagged Tag_EndToken,
        id: GlobalPortID {sid: StreamID {id: value, compute_type: ComputeType_MU}, pid: 0}});
endfunction
function Action require(Bool condition, String reason);
    action if (!condition) begin $display("FAIL %s", reason); $finish(1); end endaction
endfunction
module mkUnifiedMetaGatherTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 150) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaGather; c.rank = 1;
        c.inputs[0] = tagged Valid 0; c.inputs[1] = tagged Valid 1; c.inputs[2] = tagged Valid 2;
        c.outputs[0] = tagged Valid 0;
        c.parameters[0] = 0; c.parameters[1] = 1; c.parameters[2] = 2; c.parameters[3] = 1;
        dut.set_instruction(tagged Valid c, sid);
    endrule
    rule feed_selector(cycle > 0 && sent[0] < 9);
        dut.recv[0].datain(sent[0] < 8 ? testData(sent[0] % 2 == 0 ? 1 : 2, 2, 0) : testEnd(sent[0]+99));
    endrule
    for (Integer p = 1; p < 3; p = p + 1) begin
        rule feed_data(cycle > 0 && sent[p] < 5);
            dut.recv[p].datain(sent[p] == 4 ? testEnd(fromInteger(p*100)+4)
                : testData(fromInteger(p*100) + sent[p], 1, 3));
        endrule
    end
    for (Integer p = 0; p < 3; p = p + 1) begin
        rule monitor(cycle > 0);
            if (dut.recv[p].accept) sent[p] <= sent[p] + 1;
        endrule
    end
    rule drain(cycle > 0);
        if (dut.send[0].dataout matches tagged Valid .bits) begin
            ChannelMessage m = unpack(bits);
            if (received[0] < 8) begin
                UInt#(16) expected_value = (received[0] % 2 == 0 ? 100 : 200) + received[0]/2;
                require(cycle == received[0]+1, "Gather consecutive singleton II1");
                require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(expected_value)),3,3), "Gather data trace");
                require(m.id.sid.id == expected_value, "Gather source ID");
                dut.send[0].ack; received[0] <= received[0]+1;
            end else begin
                require(m.body == tagged Tag_EndToken, "Gather End trace");
                if (cycle >= 12) begin dut.send[0].ack; received[0] <= received[0]+1; end
            end
        end else if (cycle <= 8) require(False, "Gather initial or recurring bubble");
    endrule
    rule finish(cycle == 15);
        require(sent[0] == 9 && sent[1] == 5 && sent[2] == 5 && received[0] == 9 && dut.all_outputs_end_token_dequeued,
                "Gather completion");
        $display("PASS unified Gather consecutive singleton II1 and stalled End"); $finish(0);
    endrule
endmodule
module mkUnifiedMetaMergeTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 150) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaMerge; c.rank = 1;
        c.inputs[0] = tagged Valid 0; c.inputs[1] = tagged Valid 1;
        c.outputs[0] = tagged Valid 0; c.outputs[1] = tagged Valid 1;
        c.parameters[0] = 2; c.parameters[1] = 6;
        dut.set_instruction(tagged Valid c,sid);
    endrule
    for (Integer p = 0; p < 2; p = p + 1) begin
        rule feed(cycle >= (p == 0 ? 3 : 1) && sent[p] < 2);
            dut.recv[p].datain(sent[p] == 0 ? testData(p == 0 ? 201 : 101,1,3) : testEnd(sent[p]+99));
        endrule
        rule monitor(cycle > 0);
            if (dut.recv[p].accept) sent[p] <= sent[p]+1;
            if (p == 1 && cycle < 5) require(!dut.recv[p].accept, "Merge released data before index ack");
        endrule
        rule drain(cycle > 0);
            if (dut.send[p].dataout matches tagged Valid .bits) begin
                ChannelMessage m = unpack(bits);
                if (received[p] < 2) begin
                    UInt#(16) value = p == 0 ? (received[p] == 0 ? 101 : 201) : (received[p] == 0 ? 64 : 4);
                    require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(value)),p == 0 ? 1 : 0,p == 0 ? 3 : 0), "Merge trace changed under partial ack");
                    require(m.id.sid.id == (received[p] == 0 ? 101 : 201), "Merge frozen source ID");
                end else require(received[p] == 2 && m.body == tagged Tag_EndToken, "Merge End exactly once");
                if (p == 0 || cycle >= 5) begin
                    dut.send[p].ack; received[p] <= received[p]+1;
                end
            end
        endrule
    end
    rule finish(cycle == 20);
        require(sent[0] == 2 && sent[1] == 2 && received[0] == 3 && received[1] == 3 && dut.all_outputs_end_token_dequeued,
                "Merge completion");
        $display("PASS unified Merge partial output ack freezes arbitration when other lane arrives"); $finish(0);
    endrule
endmodule
module mkUnifiedMetaContextsTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 150) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaContexts; c.parameters[0] = 2; c.fill = 3; c.initial_st = 1; c.initial_tst = 2;
        c.inputs[0] = tagged Valid 0; c.inputs[1] = tagged Valid 1; c.inputs[2] = tagged Valid 2;
        c.outputs[0] = tagged Valid 0; c.outputs[1] = tagged Valid 1;
        dut.set_instruction(tagged Valid c,sid);
    endrule
    for (Integer p = 0; p < 3; p = p + 1) begin
        rule feed(cycle > 0 && (p == 1 ? (cycle >= 5 && (sent[p] < 4 || (sent[p] == 4 && cycle >= 100))) : sent[p] < 3));
            UInt#(16) value = p == 1 ? (sent[p] < 2 ? 11+sent[p] : 19+sent[p]) : 2;
            dut.recv[p].datain(sent[p] < (p == 1 ? 4 : 2) ? testData(value,1,2) : testEnd(sent[p]+99));
        endrule
        rule monitor(cycle > 0);
            if (dut.recv[p].accept) sent[p] <= sent[p]+1;
        endrule
    end
    for (Integer p = 0; p < 2; p = p + 1) begin
        rule drain(cycle > 0);
            if (dut.send[p].dataout matches tagged Valid .bits) begin
                ChannelMessage m = unpack(bits);
                if (received[p] < 4) begin
                    Tile value = p == 0 ? (received[p] < 2 ? scalar_to_tile(3) : zeroExtend(pack(received[p]+9))) : zeroExtend(pack(received[p]));
                    require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile value,1,received[p] < 2 ? 2 : 3), "Contexts data/index partial-ack trace");
                    require(m.id.sid.id == (received[p] < 2 ? 7 : received[p]+9), "Contexts generated or forwarded ID");
                end else require(received[p] == 4 && m.body == tagged Tag_EndToken && sent[1] >= 4, "Contexts End before final stale feedback discard");
                if ((p == 0 && cycle % 2 == 1) || (p == 1 && cycle % 3 == 0)) begin
                    dut.send[p].ack; received[p] <= received[p]+1;
                end
            end
        endrule
    end
    rule check_completed(cycle == 90);
        require(!dut.all_outputs_end_token_dequeued && sent[1] == 4
                && received[0] == 5 && received[1] == 5,
                "Contexts emits output Ends but holds configuration until feedback End");
    endrule
    rule finish(cycle == 105);
        require(sent[0] == 3 && sent[1] == 5 && sent[2] == 3 && received[0] == 5 && received[1] == 5 && dut.all_outputs_end_token_dequeued,
                "Contexts completion and late auxiliary End drain");
        $display("PASS unified Contexts split data/index acks, final discards and input closure before completion"); $finish(0);
    endrule
endmodule

module mkUnifiedMetaContextsII1Test(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle+1;
        if (cycle > 30) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaContexts; c.parameters[0] = 1; c.fill = 3; c.initial_st = 1; c.initial_tst = 2;
        c.inputs[0] = tagged Valid 0; c.inputs[1] = tagged Valid 1; c.inputs[2] = tagged Valid 2;
        c.outputs[0] = tagged Valid 0; c.outputs[1] = tagged Valid 1;
        dut.set_instruction(tagged Valid c,sid);
    endrule
    for (Integer p = 0; p < 3; p = p + 1) begin
        rule feed(cycle > 0 && sent[p] < 9 && (p != 1 || sent[1] < sent[0]));
            dut.recv[p].datain(sent[p] < 8 ? testData(1,0,0) : testEnd(sent[p]+99));
        endrule
        rule monitor(cycle > 0);
            if (dut.recv[p].accept) sent[p] <= sent[p]+1;
        endrule
    end
    for (Integer p = 0; p < 2; p = p + 1) begin
        rule drain(cycle > 0);
            if (dut.send[p].dataout matches tagged Valid .bits) begin
                ChannelMessage m = unpack(bits);
                if (received[p] < 8) begin
                    require(cycle == received[p]+1, "Contexts count1 has discard bubble");
                    require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile (p == 0 ? scalar_to_tile(3) : 0),1,3), "Contexts count1 trace");
                end else require(received[p] == 8 && m.body == tagged Tag_EndToken, "Contexts count1 End trace");
                dut.send[p].ack; received[p] <= received[p]+1;
            end else if (cycle <= 8) require(False, "Contexts count1 missing II1 output");
        endrule
    end
    rule finish(cycle == 15);
        require(sent[0] == 9 && sent[1] == 9 && sent[2] == 9 && received[0] == 9 && received[1] == 9 && dut.all_outputs_end_token_dequeued,
                "Contexts count1 completion");
        $display("PASS unified Contexts count1 simultaneous discard/init II1"); $finish(0);
    endrule
endmodule

module mkUnifiedMetaContextsDiscardStallTest(Empty);
    let dut <- mkUnifiedMeta(0);
    let sid = StreamID {id: 7, compute_type: ComputeType_MU};
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Vector#(NUM_PORTS, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Vector#(NUM_PORTS, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle+1;
        if (cycle > 100) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        MetaInstruction c = defaultMetaInstruction;
        c.flow = MetaContexts; c.parameters[0] = 1; c.fill = 3; c.initial_st = 1; c.initial_tst = 2;
        c.inputs[0] = tagged Valid 0; c.inputs[1] = tagged Valid 1; c.inputs[2] = tagged Valid 2;
        c.outputs[0] = tagged Valid 0; c.outputs[1] = tagged Valid 1;
        dut.set_instruction(tagged Valid c,sid);
    endrule
    for (Integer p = 0; p < 3; p = p + 1) begin
        rule feed(cycle > 0 && sent[p] < 9 && (p != 1 || sent[1] < sent[0]));
            dut.recv[p].datain(sent[p] < 8 ? testData(1,0,0) : testEnd(sent[p]+99));
        endrule
        rule monitor(cycle > 0);
            if (dut.recv[p].accept) sent[p] <= sent[p]+1;
        endrule
    end
    for (Integer p = 0; p < 2; p = p + 1) begin
        rule drain(cycle > 0);
            if (dut.send[p].dataout matches tagged Valid .bits) begin
                ChannelMessage m = unpack(bits);
                if (received[p] < 8) begin
                    require(m.body == tagged Tag_Data tuple3(tagged Tag_Tile (p == 0 ? scalar_to_tile(3) : 0),1,3), "Contexts count1 trace");
                end else require(received[p] == 8 && m.body == tagged Tag_EndToken, "Contexts count1 End trace");
                if ((p == 0 && cycle % 2 == 1) || (p == 1 && cycle % 3 == 0)) begin
                    dut.send[p].ack; received[p] <= received[p]+1;
                end
            end
        endrule
    end
    rule finish(cycle == 80);
        require(sent[0] == 9 && sent[1] == 9 && sent[2] == 9 && received[0] == 9 && received[1] == 9 && dut.all_outputs_end_token_dequeued,
                "Contexts count1 completion");
        $display("PASS unified Contexts simultaneous discard/init survives partial data/index acknowledgements"); $finish(0);
    endrule
endmodule
