import Vector::*;
import Types::*;
import Parameters::*;
import FIFOF::*;
import Configs::*;
import StmtFSM::*;
import ReconfigurableMetaUnit::*;
import SpecialFIFOs::*;

// Mirrors DFSIM's multihot_tree_preserves_experts_and_one_group_boundary.
// Bits 0 and 1 share the left subtree; bit 59 exercises a high global index
// and foreign bits at both leaves. The second selector is one-hot with a
// zero stop increment. Distinct payloads verify expert order is preserved.
(* synthesize *)
module mkReassembleGroupBoundaryTest(Empty);
    Vector#(3, Vector#(REASSEMBLE_MAX_NUM_INPUTS, FIFOF#(ChannelMessageBits))) ins <- replicateM(replicateM(mkPipelineFIFOF));
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 0, compute_type: ComputeType_MU}, pid: 0};
    Vector#(3, Vector#(NUM_PORTS, FIFOF#(ChannelMessageBits))) outs <- replicateM(replicateM(mkPipelineFIFOF));
    Vector#(3, Reg#(Maybe#(GlobalPortID))) ids <- replicateM(mkReg(tagged Valid gid));
    function makeNode(Integer n) = actionvalue
        let unit <- mkReconfigurableMetaUnit(ins[n], outs[n], ids[n], 0);
        return unit;
    endactionvalue;
    Vector#(3, ReconfigurableMetaUnit_IFC) rs <- genWithM(makeNode);
    Reg#(UInt#(32)) cycles <- mkReg(0);
    Reg#(UInt#(32)) count <- mkReg(0);
    Reg#(UInt#(32)) ends <- mkReg(0);
    Reg#(Bool) backpressure <- mkReg(False);
    function ChannelMessageBits tile(Bit#(128) value, StopToken st);
        return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(value), st, 1), id: gid});
    endfunction
    ChannelMessageBits end_msg = pack(ChannelMessage {body: tagged Tag_EndToken, id: gid});
    rule tick;
        cycles <= cycles + 1;
        if (cycles == 4000) begin $display("FAIL: Reassemble watchdog"); $finish(1); end
    endrule
    for (Integer n=0; n<2; n=n+1) begin
        rule forward;
            ins[2][n].enq(outs[n][0].first);
            outs[n][0].deq;
        endrule
    end
    rule consume (!backpressure || cycles % 7 == 0);
        ChannelMessage msg = unpack(outs[2][0].first);
        outs[2][0].deq;
        case (msg.body) matches
            tagged Tag_Data {.data, .st, .tst}: begin
                Bit#(128) expected = count == 0 ? 10 : count == 1 ? 11 : count == 2 ? 20 : count == 3 ? 30 : 40;
                StopToken expected_st = count == 0 ? 0 : count == 3 ? 4 : 2;
                if (data != tagged Tag_Tile zeroExtend(expected) || st != expected_st || tst != 1 || count >= 5 || ends != 0) begin
                    $display("FAIL: output %0d expected value=%0d st=%0d, got ", count, expected, expected_st, fshow(msg));
                    $finish(1);
                end
                count <= count + 1;
            end
            tagged Tag_EndToken: begin
                if (count != 5 || ends != 0) begin $display("FAIL: early/duplicate End"); $finish(1); end
                ends <= ends + 1;
            end
        endcase
    endrule
    mkAutoFSM(seq
        action
            let bp <- $test$plusargs("backpressure"); backpressure <= bp;
            for (Integer n=0; n<3; n=n+1) begin
                Vector#(MAX_FANIN, UInt#(TLog#(MAX_PARTITION))) partitions=replicate(0);
                partitions[0] = n == 0 ? 1 : 59;
                Vector#(REASSEMBLE_MAX_NUM_INPUTS, Maybe#(PortID)) ports = replicate(tagged Invalid);
                ports[0] = tagged Valid 0;
                if (n != 1) ports[1] = tagged Valid 1;
                rs[n].set_new_config(tagged Valid tagged Tag_Reassemble ReassembleConfig {
                    input_idx: ports, output_idx: 0,
                    num_inputs: n == 1 ? 1 : 2, sel_fifo_idx: 3,
                    idx_lo: n == 1 ? 59 : 0, idx_hi: n == 0 ? 1 : 59,
                    partition_indices: partitions, hold_rank: 2 }, gid.sid);
            end
        endaction
        action
            for (Integer n=0; n<3; n=n+1) ins[n][3].enq(tile((128'b1 << 59) | 3, 3));
            ins[0][0].enq(tile(10,0)); ins[0][1].enq(tile(20,3)); ins[1][0].enq(tile(30,3));
        endaction
        action
            for (Integer n=0; n<3; n=n+1) ins[n][3].enq(tile(128'b1 << 59, 1));
            ins[0][0].enq(tile(11,3)); ins[1][0].enq(tile(40,3));
        endaction
        action
            for (Integer n=0; n<3; n=n+1) ins[n][3].enq(end_msg);
            ins[0][0].enq(end_msg); ins[0][1].enq(end_msg); ins[1][0].enq(end_msg);
        endaction
        await(ends == 1);
        delay(64);
        action
            if (count != 5 || ends != 1 || !rs[2].all_outputs_end_token_dequeued) begin
                $display("FAIL: wrong completion state"); $finish(1);
            end else $display("PASS: shared UnifiedMeta nested multihot reassembly preserves expert order and one group boundary (backpressure=%0d)",backpressure);
        endaction
    endseq);
endmodule

