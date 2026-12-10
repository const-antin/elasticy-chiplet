import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Configs::*;
import StmtFSM::*;
import ReconfigurableIOUnit::*;

(* synthesize *)
module mkSelectGenCapacityTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let dut <- mkReconfigurableIOUnit(ins, outs, my_id, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(UInt#(32)) total <- mkReg(128);
    Reg#(Bool) backpressure <- mkReg(False);
    Reg#(Bool) truncated <- mkReg(False);
    rule tick;
        cycles <= cycles + 1;
        dut.offchip_read_credit_grant(True);
        dut.offchip_write_credit_grant(False);
        if (cycles == 1500000) begin $display("FAIL: SelectGen lost End"); $finish(1); end
    endrule
    rule consume (!backpressure || cycles % 7 == 0);
        ChannelMessage msg = unpack(outs[0].first);
        outs[0].deq;
        if (msg.body matches tagged Tag_EndToken) begin
            if (ends != 0 || count != total) begin $display("FAIL: early or duplicate End count=%0d", count); $finish(1); end
            ends <= ends + 1;
        end else if (msg.body matches tagged Tag_Data {.d, .st, .tst}) begin
            UInt#(7) expert_bit = 56 + truncate(count % 4);
            UInt#(128) expected_word = (1 << expert_bit) | zeroExtend(count + 1);
            Tile expected = zeroExtend(pack(expected_word));
            StopToken expected_st = count == total - 1 ? 2 : (count % 4 == 3 ? 1 : 0);
            if (d != tagged Tag_Tile expected || st != expected_st || tst != 0 || ends != 0 || count >= total) begin
                $display("FAIL: selector[%0d] expected=%h st=%0d actual=", count, expected, expected_st, fshow(msg)); $finish(1);
            end
            count <= count + 1;
        end else begin $display("FAIL: unexpected message"); $finish(1); end
    endrule
    mkAutoFSM(seq
        action
            let full <- $test$plusargs("full");
            let short <- $test$plusargs("truncated");
            total <= full ? 256 : 128;
            truncated <= short;
            let bp <- $test$plusargs("backpressure"); backpressure <= bp;
        endaction
        action
            Vector#(8, UInt#(32)) shape = replicate(0); shape[0]=total / 4; shape[1]=4;
            dut.set_new_config(tagged Valid tagged Tag_SelectGen SelectGenCfg {
                output_idx: 0, tensor_shape: shape, file_path_id: truncated ? 5 : 4 }, gid.sid);
        endaction
        await(ends == 1);
        delay(32);
        action
            if (!dut.all_outputs_end_token_dequeued) begin $display("FAIL: SelectGen not done"); $finish(1); end
            else $display("PASS: all %0d selectors and End (backpressure=%0d)", total, backpressure);
        endaction
    endseq);
endmodule
