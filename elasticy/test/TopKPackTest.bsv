package TopKPackTest;
import ALU::*;
import RegFile::*;
import Accum::*;
import CommitIfc::*;
import UnaryMap::*;
import Configs::*;
import Parameters::*;
import Types::*;
`include "TopKMultihotFixtures.bsv"
module mkTopKPackTest(Empty);
    RegFile#(Bit#(9),Bit#(256)) input_data <- mkRegFileLoad("test/TopKRowInput.hex",0,511);
    let alu <- mkALU;
    let unary <- mkUnaryMap(alu.compute_unary, 0);
    let gather <- mkAccum(alu.compute_binary,0);
    rule forward (gather.send.dataout matches tagged Valid .msg);
        unary.recv.datain(msg);
    endrule
    rule commit_gather(unary.recv.accept);
        gather.send.ack;
    endrule
    Reg#(UInt#(8)) testCase <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) endAcked <- mkReg(False);
    Reg#(UInt#(2)) inputRow <- mkReg(0);
    Reg#(UInt#(8)) chunk <- mkReg(0);
    Reg#(UInt#(2)) outputRow <- mkReg(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    GlobalPortID gid = GlobalPortID {sid: StreamID {id: 2, compute_type: ComputeType_CU}, pid: 0};
    rule tick;
        cycle <= cycle + 1;
    endrule
    rule timeout (cycle == 10000);
        $fatal(1, "TOPK timeout case %0d input %0d output %0d",testCase,inputRow,outputRow);
    endrule
    rule configure (!configured);
        unary.set_new_config(tagged Valid tagged Tag_UnaryMap UnaryMapConfig {
            opc: TOPK_MULTIHOT, input_idx: 0, output_idx: 0, constant: topkConfig(testCase)});
        gather.set_new_config(tagged Valid tagged Tag_AccumRetile AccumRetileConfig {rank:2,input_idx:0,output_idx:0});
        configured <= True;
    endrule
    rule offer (configured && inputRow < 3);
        if (inputRow < 2) begin
            StopToken st=chunk+1==topkChunks(testCase)?(inputRow==0?2:3):0;
            // Non-first rows contain poison and must not leak through packing.
            Tile denseTile=(~4096'hffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff) | zeroExtend(input_data.sub((zeroExtend(pack(testCase))<<5)|(zeroExtend(pack(inputRow))<<4)|zeroExtend(pack(chunk))));
            TileSt t_st = inputRow == 0 ? 0 : 1;
            gather.recv.datain(pack(ChannelMessage {id: gid, body: tagged Tag_Data
                tuple3(tagged Tag_Tile denseTile,st,t_st)}));
        end else gather.recv.datain(pack(ChannelMessage {id:gid,body:tagged Tag_EndToken}));
    endrule
    rule advance (configured && inputRow < 3 && gather.recv.accept);
        if (inputRow==2 || chunk+1==topkChunks(testCase)) begin
            inputRow <= inputRow + 1;
            chunk <= 0;
        end else chunk <= chunk + 1;
    endrule
    // Check every offered cycle, including stalled cycles. The next row/End
    // remains offered upstream while the output waits for its seventh-cycle ack.
    rule check (configured && !endAcked &&& unary.send.dataout matches tagged Valid .raw);
        ChannelMessage message = unpack(raw);
        if (message.id != gid) $fatal(1,"TOPK changed port ID");
        if (message.body matches tagged Tag_Data {.payload,.st,.t_st}
                &&& payload matches tagged Tag_Tile .actual) begin
            if (outputRow >= 2 || actual != zeroExtend(topkExpected(testCase,outputRow))
                || st != zeroExtend(outputRow) || t_st != zeroExtend(outputRow))
                $fatal(1,"TOPK case %0d row %0d mask=%h expected=%h st=%0d t_st=%0d",testCase,outputRow,actual,topkExpected(testCase,outputRow),st,t_st);
            if (unary.all_outputs_end_token_dequeued) $fatal(1,"TOPK completed before End ack");
            if (cycle % 7 == 0) begin
                unary.send.ack;
                outputRow <= outputRow + 1;
            end
        end else if (message.body matches tagged Tag_EndToken) begin
            if (outputRow != 2) $fatal(1,"TOPK End overtook output");
            if (cycle % 7 == 0) begin
                unary.send.ack;
                endAcked <= True;
            end
        end else $fatal(1,"TOPK unexpected output");
    endrule
    rule nextCase (endAcked && unary.all_outputs_end_token_dequeued);
        if (testCase == 15) begin
            $display("TOPK_PACK_PASS 32 torch-oracle masks, backpressure, row tags, End, reconfiguration");
            $finish(0);
        end
        testCase <= testCase + 1;
        inputRow <= 0; outputRow <= 0; chunk <= 0;
        endAcked <= False; configured <= False;
    endrule
endmodule
endpackage
