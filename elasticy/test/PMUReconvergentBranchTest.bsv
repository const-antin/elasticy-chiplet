import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;

// The long branch cannot emit its first result until all 96 input tiles arrive.
// The direct branch must therefore retain that entire prefix before the join.
module mkPMUReconvergentBranchCase#(Bool buffered)(Empty);
    Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
    Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
    FIFOF#(ChannelMessageBits) ni <- mkFIFOF;
    FIFOF#(ChannelMessageBits) no <- mkFIFOF;
    GlobalPortID gid=GlobalPortID {sid:StreamID{id:0,compute_type:ComputeType_PMU},pid:0};
    Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid gid);
    let unit <- mkMemoryUnit(ins,outs,id,0,0,0,ni,no,replicate(False));
    FIFOF#(ChannelMessageBits) direct <- mkSizedFIFOF(32);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(Bool) configured <- mkReg(False);
    Reg#(Bool) ended <- mkReg(False);
    rule tick;
        cycle<=cycle+1;
    endrule
    rule timeout_check (cycle==4000);
        begin
            if (!buffered && sent==32 && received==0) begin
                $display("PASS: unbuffered reconvergence stalls before whole input sent=%0d",sent);$finish(0);
            end
            $display("FAIL: reconvergence timeout buffered=%0d sent=%0d received=%0d",buffered,sent,received);$finish(1);
        end
    endrule
    rule configure (!configured);
        unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {
            size_hint:96,passthrough:True,rank:3,data_input_idx:0,token_input_idx:1,
            token_output_idx:0,data_output_idx:1,storage_limit:5,
            evict_priority:tagged Invalid,accum_rank:tagged Invalid,
            repeat_cfg:RepeatConfig {count:0,rank:3,promotes:False},
            parallel:tagged Invalid,accum_reduces_t_st_level:False,token_promotes_t_st_level:False});
        configured<=True;
    endrule
    rule broadcast_input (configured && cycle>8 && sent<=96);
        ChannelMessage cm=ChannelMessage{id:gid,body:tagged Tag_EndToken};
        if (sent<96) cm.body=tagged Tag_Data tuple3(tagged Tag_Tile unpack('1),sent==95?4:0,3);
        if (buffered) ins[0].enq(pack(cm)); else direct.enq(pack(cm));
        sent<=sent+1;
    endrule
    rule join_result (sent==97 && !ended);
        ChannelMessage cm=unpack(buffered?outs[1].first:direct.first);
        if (buffered) outs[1].deq; else direct.deq;
        if (cm.body matches tagged Tag_Data {.d,.st,.tst} &&& d matches tagged Tag_Tile .tile) begin
            if (received>=96 || tile!=unpack('1) || st!=(received==95?4:0) || tst!=3) begin
                $display("FAIL: changed data/markers");$finish(1);
            end
            received<=received+1;
        end else if (channel_message_inner_stream_end(cm)) begin
            if (received!=96) begin $display("FAIL: early End");$finish(1);end
            ended<=True;
        end else begin $display("FAIL: unexpected message");$finish(1);end
    endrule
    rule done (ended && unit.all_outputs_end_token_dequeued);
        $display("PASS: buffered reconvergence outputs=%0d preserves_stop=1",received);$finish(0);
    endrule
endmodule
module mkPMUReconvergenceUnbufferedTest(Empty);let m<-mkPMUReconvergentBranchCase(False);endmodule
module mkPMUReconvergenceBufferedTest(Empty);let m<-mkPMUReconvergentBranchCase(True);endmodule
