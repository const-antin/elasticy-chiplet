import ReconfigurableIOUnit::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;

(* synthesize *)
module mkUnifiedIOLiteralTest(Empty);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
    Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
    StreamID sid = StreamID {id: 1, compute_type: ComputeType_IO};
    Reg#(Maybe#(GlobalPortID)) owner <- mkReg(tagged Valid GlobalPortID {sid: sid, pid: 0});
    let dut <- mkReconfigurableIOUnitRDA(ins, outs, owner, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    rule timeout;
        cycles <= cycles + 1;
        if (cycles == 100) $fatal(1, "literal without memory grants timeout");
    endrule
    // No memory grants anywhere in this test: literals do not access memory.
    mkAutoFSM(seq
        dut.control.set_new_config(tagged Valid tagged Tag_AR_Const AR_ConstCfg {
            output_idx: 2, value: 7, count: 2}, sid);
        repeat (2) action
            ChannelMessage m = unpack(outs[2].first); outs[2].deq;
            if (m.body != tagged Tag_Data tuple3(tagged Tag_Tile 7, 0, 0))
                $fatal(1, "literal value/count corrupted");
        endaction
        action
            ChannelMessage m = unpack(outs[2].first); outs[2].deq;
            if (m.body != tagged Tag_EndToken) $fatal(1, "literal EOF missing");
            if (dut.control.offchip_read_credit_wanted || dut.control.offchip_write_credit_wanted)
                $fatal(1, "literal requests memory credit");
        endaction
        await(dut.control.all_outputs_end_token_dequeued);
        dut.control.set_new_config(tagged Valid tagged Tag_AR_Const AR_ConstCfg {
            output_idx: 2, value: 9, count: 0}, sid);
        action
            ChannelMessage m = unpack(outs[2].first); outs[2].deq;
            if (m.body != tagged Tag_Data tuple3(tagged Tag_Tile 9, 0, 0))
                $fatal(1, "FAIL zero literal count must retain verified singleton behavior");
        endaction
        action
            ChannelMessage m = unpack(outs[2].first); outs[2].deq;
            if (m.body != tagged Tag_EndToken) $fatal(1, "FAIL zero literal EOF missing");
        endaction
        await(dut.control.all_outputs_end_token_dequeued);
        $display("PASS UnifiedIOLiteral no memory credits/value count/EOF");
    endseq);
endmodule
