package TopKMockTest;
import UnaryMap::*;
import ALU::*;
import Types::*;
import Configs::*;
import Parameters::*;
import CommitIfc::*;
module mkTopKMockTest(Empty);
    let alu <- mkALU;
    let mockAlu <- mkALU;
    let realTopK <- mkUnaryMap(alu.compute_unary,0);
    let mockTopK <- mkUnaryMap(mockAlu.compute_unary,0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(UInt#(3)) row <- mkReg(0);
    Reg#(UInt#(16)) cycle <- mkReg(0);
    Reg#(UInt#(3)) results <- mkReg(0);
    GlobalPortID gid=GlobalPortID {sid:StreamID {id:2,compute_type:ComputeType_CU},pid:0};
    rule tick;
        cycle<=cycle+1;
        if(cycle==100) $fatal(1,"TopK mock timeout");
    endrule
    rule configure(!configured);
        realTopK.set_new_config(tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc:TOPK_MULTIHOT,input_idx:0,output_idx:0,constant:valueOf(SizeOf#(Tile))<4096 ? 32'h0fce0004 : 32'h00020004});
        mockTopK.set_new_config(tagged Valid tagged Tag_UnaryMap UnaryMapConfig {opc:TOPK_MULTIHOT,input_idx:0,output_idx:0,constant:32'h0fce0004});
        configured<=True;
    endrule
    rule offer(configured && row<3);
        Tile scores=0;
        for(Integer i=0;i<256;i=i+1) scores=scores | (zeroExtend(16'h3f80) << (16*i));
        ChannelMessage msg=ChannelMessage {id:gid,body:row<2 ? tagged Tag_Data tuple3(tagged Tag_Tile scores,zeroExtend(row),zeroExtend(row)) : tagged Tag_EndToken};
        realTopK.recv.datain(pack(msg)); mockTopK.recv.datain(pack(msg));
    endrule
    rule accepted(configured);
        if(realTopK.recv.accept != mockTopK.recv.accept) $fatal(1,"Mock changed input timing");
        if(realTopK.recv.accept) row<=row+1;
    endrule
    rule check(configured);
        let a=realTopK.send.dataout; let b=mockTopK.send.dataout;
        if(isValid(a)!=isValid(b)) $fatal(1,"Mock changed result timing");
        if(a matches tagged Valid .ar &&& b matches tagged Valid .br) begin
            ChannelMessage am=unpack(ar); ChannelMessage bm=unpack(br);
            if(am.body matches tagged Tag_Data {.ap,.ast,.at}
                &&& bm.body matches tagged Tag_Data {.bp,.bst,.bt}
                &&& ap matches tagged Tag_Tile .av &&& bp matches tagged Tag_Tile .bv) begin
                Bit#(256) expected=results==0 ? 256'h8000000000000000000000000000000200000000000000001800000000000000 : 256'hf000000000000000000000000000000000000000000000000000000000000000;
                if(av!=(valueOf(SizeOf#(Tile))<4096 ? zeroExtend(expected) : 15) || bv!=zeroExtend(expected) || ast!=bst || at!=bt || am.id!=bm.id) $fatal(1,"Mock mask/tags mismatch");
                if(results==0) $display("TOPK_MOCK_FIRST_MASK cycle=%0d",cycle);
                if(cycle%7==0) begin
                    realTopK.send.ack;mockTopK.send.ack;results<=results+1;
                end
            end else if(am.body matches tagged Tag_EndToken &&& bm.body matches tagged Tag_EndToken) begin
                if(results!=2) $fatal(1,"Mock End overtook selectors");
                realTopK.send.ack;mockTopK.send.ack;
            end else $fatal(1,"Mock output kind mismatch");
        end
    endrule
    rule done(configured && realTopK.all_outputs_end_token_dequeued && mockTopK.all_outputs_end_token_dequeued);
        $display("TOPK_MOCK_PASS equal cycle timing, backpressure, tags, End; file selectors replace real masks");$finish(0);
    endrule
endmodule
endpackage
