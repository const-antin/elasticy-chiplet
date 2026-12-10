import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
`include "src/SCU/Operators/RepeatStatic.bsv"

module mkRepeatWidthTest(Empty);
    let unit <- mkRepeatStatic(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(16)) received <- mkReg(0);
    Reg#(Bool) sent <- mkReg(False);
    Reg#(Bool) ended <- mkReg(False);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    rule timeout;
        cycles <= cycles + 1;
        if (cycles > 2000) begin $display("FAILED: repeat timeout"); $finish(1); end
    endrule
    rule configure (!configured);
        unit.set_new_config(tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig {
            input_idx: 0, output_idx: 0, num_repeats: 608});
        configured <= True;
    endrule
    rule feed (configured && !ended);
        ChannelMessage message = ChannelMessage {id: gid,
            body: sent ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 42, 1, 1)};
        unit.recv.datain(pack(message));
    endrule
    rule accepted (configured && !ended);
        if (unit.recv.accept()) begin
            if (sent) ended <= True;
            else sent <= True;
        end
    endrule
    rule check (configured);
        let bits = unit.send.dataout();
        if (bits matches tagged Valid .value) begin
            ChannelMessage message = unpack(value);
            if (message.body matches tagged Tag_Data {.inner, .st, .t_st}) begin
                if (inner matches tagged Tag_Tile .tile) begin
                    if (tile != 42 || received >= 608 || st != (received == 607 ? 2 : 0)) begin
                        $display("FAILED: repeat payload/count/tag at %0d", received); $finish(1);
                    end
                    received <= received + 1;
                end else begin $display("FAILED: unexpected ref"); $finish(1); end
            end else if (message.body matches tagged Tag_EndToken) begin
                if (received != 608) begin $display("FAILED: received %0d, expected 608", received); $finish(1); end
                else begin $display("PASSED: standalone repeat emitted 608 tiles and End"); $finish(0); end
            end
            unit.send.ack();
        end
    endrule
endmodule
