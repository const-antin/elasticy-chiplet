package FoldBufferTest;
import Vector::*;
import FIFOF::*;
import Types::*;
import Parameters::*;
import Configs::*;
import ReconfigurableMemoryUnit::*;
module mkFoldBuffer#(UInt#(32) limit)(Empty);
 Vector#(4,FIFOF#(ChannelMessageBits)) inputs <- replicateM(mkFIFOF);
 Vector#(4,FIFOF#(ChannelMessageBits)) outputs <- replicateM(mkFIFOF);
 FIFOF#(ChannelMessageBits) ni <- mkFIFOF;
 FIFOF#(ChannelMessageBits) no <- mkFIFOF;
 GlobalPortID gid=GlobalPortID{sid:StreamID{id:1,compute_type:ComputeType_PMU},pid:0};
 Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid gid);
 let unit <- mkMemoryUnit(inputs,outputs,id,0,0,0,ni,no,replicate(False));
 Reg#(Bool) configured <- mkReg(False);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) sent <- mkReg(0);
 Reg#(UInt#(32)) received <- mkReg(0);
 rule tick;cycle<=cycle+1;endrule
 rule credits;unit.offchip_read_credit_grant(True);unit.offchip_write_credit_grant(True);endrule
 rule configure(!configured);
  unit.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig{
   size_hint:(limit==1?320:40),passthrough:False,rank:(limit==1?3:2),data_input_idx:0,token_input_idx:0,token_output_idx:0,data_output_idx:0,
   storage_limit:limit,accum_reduces_t_st_level:False,token_promotes_t_st_level:False,
   evict_priority:tagged Valid 4,accum_rank:tagged Invalid,
   repeat_cfg:RepeatConfig{count:4,rank:(limit==1?3:2),promotes:True},parallel:tagged Invalid});
  configured<=True;
 endrule
 rule feed(configured && sent<321);
  ChannelMessage cm=ChannelMessage{id:gid,body:tagged Tag_EndToken};
  if(sent<320) cm.body=tagged Tag_Data tuple3(tagged Tag_Tile 0,sent==319?3:((sent%40)==39?2:0),0);
  inputs[0].enq(pack(cm));sent<=sent+1;
 endrule
 // A folded successor cannot run until the predecessor has sent its whole stream.
 rule consume(sent==321);
  ChannelMessage cm=unpack(outputs[0].first);outputs[0].deq;
  case(cm.body) matches
   tagged Tag_Data {.d, .st, .tst}: begin
    if(d!=tagged Tag_Tile 0) begin $display("FAIL payload");$finish(1);end
    received<=received+1;
   end
   tagged Tag_EndToken: begin
    if(received!=1280) begin $display("FAIL count %0d",received);$finish(1);end
    $display("PASS materialized limit=%0d sent=%0d received=%0d cycles=%0d",limit,sent,received,cycle);$finish(0);
   end
   default:begin $display("FAIL unexpected");$finish(1);end
  endcase
 endrule
 rule timeout(cycle==10000);
  $display("BLOCKED materialization limit=%0d sent=%0d received=%0d",limit,sent,received);$finish(0);
 endrule
endmodule
(* synthesize *) module mkFoldBufferFive(Empty);let m<-mkFoldBuffer(5);endmodule
(* synthesize *) module mkFoldBufferEight(Empty);let m<-mkFoldBuffer(8);endmodule
(* synthesize *) module mkFoldBufferOne(Empty);let m<-mkFoldBuffer(1);endmodule
endpackage
