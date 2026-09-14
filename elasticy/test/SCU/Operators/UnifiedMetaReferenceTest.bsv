import Vector::*;
import Types::*;
import Parameters::*;
import Configs::*;
import CommitIfc::*;
import UnifiedMeta::*;

interface RefRun;
    method Bool done;
endinterface
module mkRefRun#(Bool skip)(RefRun);
    let dut <- mkUnifiedMeta(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(16)) tick <- mkReg(0);
    Reg#(UInt#(16)) data_index <- mkReg(0);
    Reg#(UInt#(16)) ref_index <- mkReg(0);
    Reg#(UInt#(16)) outputs <- mkReg(0);
    Reg#(Bool) data_ended <- mkReg(False);
    Reg#(Bool) ref_ended <- mkReg(False);
    Reg#(Bool) end_seen <- mkReg(False);
    let sid = StreamID {id: 42, compute_type: ComputeType_MU};
    let gid = GlobalPortID {sid: sid, pid: 3};
    UInt#(16) ref_limit = skip ? 96 : 64;
    StopToken ref_st = skip ? truncate(ref_index % 3) : ((ref_index % 2 == 0) ? 0 : 2);
    rule clock_rule;
        tick <= tick + 1;
        if (tick > 400) begin $display("FAIL reference timeout skip=%b", skip); $finish(1); end
    endrule
    rule configure(!configured);
        if (skip) dut.set_new_config(tagged Valid tagged Tag_RepeatRef RepeatRefConfig {
            input_data: 0, input_ref: 1, output_idx: 0, rank: 1}, sid);
        else dut.set_new_config(tagged Valid tagged Tag_ExpandRef ExpandRefConfig {
            input_data: 0, input_ref: 1, output_idx: 0, rank: 1}, sid);
        configured <= True;
    endrule
    rule feed(configured);
        if (!data_ended) dut.recv[0].datain(pack(ChannelMessage {id: gid,
            body: data_index == 32 ? tagged Tag_EndToken : tagged Tag_Data tuple3(
                tagged Tag_Ref tuple2(zeroExtend(pack(data_index)), True), 2, 5)}));
        if (!ref_ended) dut.recv[1].datain(pack(ChannelMessage {id: gid,
            body: ref_index == ref_limit ? tagged Tag_EndToken : tagged Tag_Data tuple3(tagged Tag_Tile 0, ref_st, 0)}));
    endrule
    rule consume(configured);
        if (dut.recv[0].accept) begin
            if (data_index == 32) data_ended <= True;
            else data_index <= data_index + 1;
        end
        if (dut.recv[1].accept) begin
            if (ref_index == ref_limit) ref_ended <= True;
            else ref_index <= ref_index + 1;
        end
    endrule
    rule drain(configured);
        let out = dut.send[0].dataout;
        if (data_index < 32 && (!skip || ref_st >= 1) && !isValid(out)) begin
            $display("FAIL reference unexpected bubble skip=%b ref=%0d", skip, ref_index); $finish(1);
        end
        if (out matches tagged Valid .bits) begin
            ChannelMessage msg = unpack(bits);
            if (msg.body matches tagged Tag_Data {tagged Tag_Ref {.address, .free}, .st, .tst}) begin
                StopToken expected_st = skip ? (ref_st > 1 ? 3 : 0) : ref_st;
                if (address != zeroExtend(pack(data_index)) || free != (ref_st >= (skip ? 2 : 1)) ||
                    st != expected_st || tst != 5 || msg.id != gid) begin
                    $display("FAIL reference payload skip=%b ref=%0d", skip, ref_index); $finish(1);
                end
                if (tick % 4 != 0) begin dut.send[0].ack; outputs <= outputs + 1; end
            end else if (msg.body matches tagged Tag_EndToken) begin
                if (!data_ended || !ref_ended || outputs != 64 || end_seen) begin
                    $display("FAIL reference terminal skip=%b outputs=%0d", skip, outputs); $finish(1);
                end
                dut.send[0].ack; end_seen <= True;
            end else begin $display("FAIL reference kind"); $finish(1); end
        end
    endrule
    method Bool done = end_seen && dut.all_outputs_end_token_dequeued;
endmodule
module mkUnifiedMetaReferenceTest(Empty);
    let expand <- mkRefRun(False);
    let repeat_ref <- mkRefRun(True);
    rule finish(expand.done && repeat_ref.done);
        $display("PASS shared ExpandRef/RepeatRef continuous qualified tokens, backpressure, deallocation and End");
        $finish(0);
    endrule
endmodule
