import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import Configs::*;
import UnifiedMeta::*;
import MetaInstructions::*;

module mkUnifiedRepeatWidthTest(Empty);
    let unit <- mkUnifiedMeta(0);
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
        MetaInstruction ins = defaultMetaInstruction;
        ins.flow = MetaRepeat;
        ins.inputs[0] = tagged Valid 0;
        ins.outputs[0] = tagged Valid 0;
        ins.parameters[0] = 608;
        unit.set_instruction(tagged Valid ins, gid.sid);
        configured <= True;
    endrule
    rule feed (configured && !ended);
        ChannelMessage message = ChannelMessage {id: gid,
            body: sent ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 42, 1, 1)};
        unit.recv[0].datain(pack(message));
    endrule
    rule accepted (configured && !ended);
        if (unit.recv[0].accept()) begin
            if (sent) ended <= True;
            else sent <= True;
        end
    endrule
    rule check (configured);
        let bits = unit.send[0].dataout();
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
                else begin $display("PASSED: unified repeat emitted 608 tiles and End"); $finish(0); end
            end
            unit.send[0].ack();
        end
    endrule
endmodule
