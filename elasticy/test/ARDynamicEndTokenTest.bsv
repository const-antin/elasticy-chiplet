import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Configs::*;
import StmtFSM::*;
import ReconfigurableIOUnit::*;

(* synthesize *)
module mkARDynamicEndTokenTest(Empty);
    Vector#(NUM_INPUTS, FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS, FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_IO}, pid: 0};
    Reg#(Maybe#(GlobalPortID)) my_id <- mkReg(tagged Valid gid);
    let dut <- mkReconfigurableIOUnit(ins, outs, my_id, 0);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(Bool) burst <- mkReg(False);
    Reg#(Bool) backpressure <- mkReg(False);
    rule tick;
        cycles <= cycles + 1;
        dut.offchip_read_credit_grant(True);
        dut.offchip_write_credit_grant(False);
        if (cycles == 500) begin $display("FAIL: dynamic reader lost End"); $finish(1); end
    endrule
    rule consume (!backpressure || cycles % 7 == 0);
        ChannelMessage msg = unpack(outs[0].first);
        outs[0].deq;
        if (msg.body matches tagged Tag_EndToken) begin
            if (ends != 0 || count != (burst ? 2 : 0)) begin $display("FAIL: early or duplicate End"); $finish(1); end
            ends <= ends + 1;
        end else if (msg.body matches tagged Tag_Data {.d, .st, .tst}) begin
            if (!burst || count >= 2 || ends != 0 || d != tagged Tag_Tile 0 ||
                st != (count == 0 ? 0 : 1) || tst != 0) begin
                $display("FAIL: unexpected synthetic data or stop rank"); $finish(1);
            end
            count <= count + 1;
        end else begin $display("FAIL: unexpected message"); $finish(1); end
    endrule
    mkAutoFSM(seq
        action
            let b <- $test$plusargs("burst"); burst <= b;
            let bp <- $test$plusargs("backpressure"); backpressure <= bp;
        endaction
        action
            Vector#(8, UInt#(32)) shape = replicate(0); shape[0]=2;
            dut.set_new_config(tagged Valid tagged Tag_AR_Dynamic AR_DynCfg {
                output_idx: 0, pulse_in_idx: 0, tensor_shape: shape,
                out_shape: shape, stride: replicate(1), transposed: False,
                file_path_id: -1, trigger_rank: 2 }, gid.sid);
        endaction
        delay(8);
        if (burst) ins[0].enq(pack(ChannelMessage {
            body: tagged Tag_Data tuple3(tagged Tag_Tile 0, 2, 0), id: gid}));
        ins[0].enq(pack(ChannelMessage {body: tagged Tag_EndToken, id: gid}));
        await(ends == 1);
        delay(32);
        action
            if (!dut.all_outputs_end_token_dequeued) begin $display("FAIL: reader not done"); $finish(1); end
            else $display("PASS: dynamic reader forwards End once (burst=%0d backpressure=%0d)", burst, backpressure);
        endaction
    endseq);
endmodule
