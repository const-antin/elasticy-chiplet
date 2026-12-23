package UnaryExpTest;

import ALU::*;
import CommitIfc::*;
import Configs::*;
import Parameters::*;
import Types::*;
import UnaryMap::*;

// Each of 256 tiles supplies the low byte from its lane index. Together
// these exercise every BF16 encoding through the configured UnaryMap.
module mkUnaryExpTest(Empty);
    let alu <- mkALU;
    let unary <- mkUnaryMap(alu.compute_unary, 0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bit#(8)) page <- mkReg(0);
    Reg#(UInt#(12)) cycle <- mkReg(0);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};

    rule tick;
        cycle <= cycle + 1;
        if (cycle == 1000) $fatal(1, "UnaryExp timeout");
    endrule
    rule configure (!configured);
        unary.set_new_config(tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
            opc: EXP_BF16, input_idx: 0, output_idx: 0, constant: 0});
        configured <= True;
    endrule
    rule send (configured);
        Tile x = 0;
        for (Integer i = 0; i < 256; i = i+1) begin
            Bit#(8) lane = fromInteger(i);
            x[i*16+15:i*16] = {page, lane};
        end
        unary.recv.datain(pack(ChannelMessage {id: gid,
            body: tagged Tag_Data tuple3(tagged Tag_Tile x, 3, 2)}));
    endrule
    rule check (configured &&& unary.send.dataout matches tagged Valid .raw);
        ChannelMessage msg = unpack(raw);
        if (msg.body matches tagged Tag_Data {.payload, .st, .ts}
                &&& payload matches tagged Tag_Tile .actual) begin
            if (st != 3 || ts != 2 || msg.id != gid) $fatal(1, "UnaryExp metadata mismatch");
            $display("EXP %0d %0d %h", page, cycle, actual);
        end else $fatal(1, "UnaryExp expected tile");
        unary.send.ack;
        page <= page + 1;
        if (page == 255) $finish(0);
    endrule
endmodule
endpackage
