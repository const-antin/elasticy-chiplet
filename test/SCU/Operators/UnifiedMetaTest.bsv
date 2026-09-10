import Vector::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import MetaInstructions::*;
import MetaControlTypes::*;
import UnifiedMeta::*;

// A composition with no legacy operator name: multicast plus st promotion.
// Each input/output transfer must happen on every cycle, including the first.
module mkUnifiedMetaTest(Empty);
    let dut <- mkUnifiedMeta(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(16)) sent <- mkReg(0);
    let sid = StreamID { id: 7, compute_type: ComputeType_MU };
    let gid = GlobalPortID { sid: sid, pid: 0 };
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 100) begin $display("FAIL timeout"); $finish(1); end
    endrule
    rule configure(cycle == 0);
        $display("MetaInstruction bits=%0d MetaState bits=%0d", valueOf(SizeOf#(MetaInstruction)), valueOf(SizeOf#(MetaState)));
        MetaInstruction ins = defaultMetaInstruction;
        ins.route = MetaMulticast;
        ins.stop_op = MetaPromote;
        ins.rank = 1;
        ins.inputs[0] = tagged Valid 0;
        ins.outputs[0] = tagged Valid 0;
        ins.outputs[1] = tagged Valid 1;
        dut.set_instruction(tagged Valid ins, sid);
    endrule
    rule feed(cycle > 0 && sent < 16);
        dut.recv[0].datain(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)), 1, 3), id: gid }));
    endrule
    rule monitor(cycle > 0 && sent < 16);
        if (dut.recv[0].accept) sent <= sent + 1;
    endrule
    for (Integer lane = 0; lane < 2; lane = lane + 1) begin
        rule drain(cycle > 0 && cycle <= 16);
            if (dut.send[lane].dataout matches tagged Valid .bits) begin
                ChannelMessage msg = unpack(bits);
                if (msg.body matches tagged Tag_Data {tagged Tag_Tile .payload, .st, .tst}) begin
                    if (payload != zeroExtend(pack(cycle - 1)) || st != 2 || tst != 3 || msg.id != gid) begin
                        $display("FAIL output lane %0d cycle %0d", lane, cycle); $finish(1);
                    end
                end else begin $display("FAIL expected data"); $finish(1); end
                dut.send[lane].ack;
            end else begin $display("FAIL throughput bubble cycle %0d", cycle); $finish(1); end
        endrule
    end
    rule configure_counter(cycle == 17);
        MetaInstruction ins = defaultMetaInstruction;
        ins.flow = MetaCount;
        ins.route = MetaMulticast;
        ins.stop_op = MetaPromote;
        ins.parameters[0] = 16;
        ins.outputs[0] = tagged Valid 0;
        ins.outputs[1] = tagged Valid 1;
        dut.set_instruction(tagged Valid ins, sid);
    endrule
    for (Integer lane = 0; lane < 2; lane = lane + 1) begin
        rule drain_counter(cycle >= 18 && cycle <= 34);
            if (dut.send[lane].dataout matches tagged Valid .bits) begin
                ChannelMessage msg = unpack(bits);
                if (cycle == 34) begin
                    if (msg.body != tagged Tag_EndToken) begin $display("FAIL composed counter End"); $finish(1); end
                end else if (msg.body matches tagged Tag_Data {tagged Tag_Tile .payload, .st, .tst}) begin
                    if (payload != zeroExtend(pack(cycle - 18)) || st != (cycle == 33 ? 2 : 1) || tst != 0 || msg.id != gid) begin
                        $display("FAIL composed counter lane %0d cycle %0d", lane, cycle); $finish(1);
                    end
                end else begin $display("FAIL composed counter data"); $finish(1); end
                dut.send[lane].ack;
            end else begin $display("FAIL composed counter bubble"); $finish(1); end
        endrule
    end
    rule finish(cycle == 35);
        if (sent != 16) begin $display("FAIL input throughput"); $finish(1); end
        else begin $display("PASS composable MU II=1"); $finish(0); end
    endrule
endmodule
