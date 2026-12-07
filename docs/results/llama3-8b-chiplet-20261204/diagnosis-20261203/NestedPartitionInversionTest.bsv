import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import Types::*;
import Parameters::*;
import Configs::*;
import PMUTypes::*;
import ReconfigurableMetaUnit::*;
import ReconfigurableMemoryUnit::*;
module mkTwenty(FIFOF#(ChannelMessageBits));
 Vector#(20,FIFOF#(ChannelMessageBits)) slots <- replicateM(mkPipelineFIFOF);
 for(Integer i=0;i<19;i=i+1) begin
  rule advance;slots[i+1].enq(slots[i].first);slots[i].deq;endrule
 end
 method Action enq(ChannelMessageBits x);slots[0].enq(x);endmethod
 method Action deq();slots[19].deq;endmethod
 method ChannelMessageBits first=slots[19].first;
 method Bool notFull=slots[0].notFull;
 method Bool notEmpty=slots[19].notEmpty;
 method Action clear();for(Integer i=0;i<20;i=i+1) slots[i].clear;endmethod
endmodule
module mkNestedPartitionInversionTest(Empty);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) inputQ <- replicateM(mkPipelineFIFOF);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) splitQ <- replicateM(mkTwenty);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) aStage <- replicateM(mkTwenty);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) bufferQ <- replicateM(mkTwenty);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) innerQ <- replicateM(mkTwenty);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) caQ <- replicateM(mkTwenty);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) outputQ <- replicateM(mkPipelineFIFOF);
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) innerIn <- replicateM(mkPipelineFIFOF);
 innerIn[0]=splitQ[1];
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) caIn <- replicateM(mkPipelineFIFOF);
 caIn[0]=innerQ[1];caIn[1]=bufferQ[0];
 Vector#(NUM_PORTS,FIFOF#(ChannelMessageBits)) bcaIn <- replicateM(mkPipelineFIFOF);
 bcaIn[0]=innerQ[0];bcaIn[1]=caQ[0];
 let sid=StreamID {id:0,compute_type:ComputeType_PMU};
 let ident=GlobalPortID {sid:sid,pid:0};
 Reg#(Maybe#(GlobalPortID)) own <- mkReg(tagged Valid ident);
 let split <- mkReconfigurableMetaUnit(inputQ,splitQ,own,1);
 let nested <- mkReconfigurableMetaUnit(innerIn,innerQ,own,2);
 let ca <- mkReconfigurableMetaUnit(caIn,caQ,own,3);
 let bca <- mkReconfigurableMetaUnit(bcaIn,outputQ,own,4);
 rule forward_a; aStage[0].enq(splitQ[0].first);splitQ[0].deq;endrule
`ifdef INVERSION_BUFFERED
 let pmu <- mkMemoryUnit(aStage,bufferQ,own,0,0,0,replicate(False));
`else
 rule forward_a2;bufferQ[0].enq(aStage[0].first);aStage[0].deq;endrule
`endif
 Reg#(Bool) configured <- mkReg(False);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) sent <- mkReg(0);
 Reg#(UInt#(32)) received <- mkReg(0);
 rule configure(!configured);
  Vector#(NUM_PORTS,Maybe#(UInt#(TLog#(NUM_PORTS)))) lanes=replicate(tagged Invalid);
  lanes[0]=tagged Valid 0;lanes[1]=tagged Valid 1;
  Vector#(NUM_PORTS,UInt#(8)) holds=replicate(1);holds[1]=2;
  split.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:lanes,par_factor:2,rank:3,switch_cycles:holds},sid);
  nested.set_new_config(tagged Valid tagged Tag_StepParallelize StepParallelizeConfig {input_idx:0,output_idx:lanes,par_factor:2,rank:3,switch_cycles:replicate(1)},sid);
  ca.set_new_config(tagged Valid tagged Tag_StepDeparallelize StepDeparallelizeConfig {input_idx:lanes,output_idx:0,par_factor:2,rank:3,switch_cycles:replicate(1)},sid);
  bca.set_new_config(tagged Valid tagged Tag_StepDeparallelize StepDeparallelizeConfig {input_idx:lanes,output_idx:0,par_factor:2,rank:3,switch_cycles:holds},sid);
`ifdef INVERSION_BUFFERED
  pmu.set_new_config(tagged Valid tagged Tag_Bufferize BufferizeConfig {rank:1,data_input_idx:0,token_input_idx:tagged Invalid,token_output_idx:tagged Invalid,data_output_idx:0,storage_limit:2147483840,size_hint:192,evict_priority:tagged Invalid,accum_rank:tagged Invalid,repeat_cfg:RepeatConfig {count:0,rank:1,promotes:False},parallel:tagged Invalid,accum_reduces_t_st_level:False,token_promotes_t_st_level:False,passthrough:True});
`endif
  configured<=True;
 endrule
 rule tick;
  cycle<=cycle+1;
 endrule
 rule timeout(cycle==5000);
`ifdef INVERSION_BUFFERED
   $display("FAIL buffered nested inversion stalled sent=%0d received=%0d",sent,received);$finish(1);
`else
   if(sent<60 || sent>64 || received!=0) begin $display("FAIL negative control did not reproduce sent=%0d received=%0d",sent,received);$finish(1);end
   $display("PASS negative control nested inversion with three 20-tile channels sent=%0d received=%0d",sent,received);$finish(0);
`endif
 endrule
 rule feed(configured && sent<=192 && cycle>30 && cycle%7!=3);
  ChannelMessage m=ChannelMessage {id:ident,body:tagged Tag_EndToken};
  if(sent<192) m.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)),sent==191?4:((sent==63 || sent==127)?3:0),sent==191?1:0);
  inputQ[0].enq(pack(m));sent<=sent+1;
 endrule
 rule drain(configured && cycle%11<7);
  ChannelMessage m=unpack(outputQ[0].first);outputQ[0].deq;
  case(m.body) matches
   tagged Tag_Data {.payload,.st,.tst}: begin
    UInt#(32) expected=received<128?received+64:received-128;
    StopToken expectedSt=(received==63 || received==127 || received==191)?3:0;
    if(payload!=tagged Tag_Tile zeroExtend(pack(expected)) || st!=expectedSt) begin $display("FAIL order/tag i=%0d expected=%0d st=%0d payload=",received,expected,st,fshow(payload));$finish(1);end
    received<=received+1;
   end
   tagged Tag_EndToken: begin
    if(received!=192) begin $display("FAIL early End count=%0d",received);$finish(1);end
    $display("PASS nested bounded real-PMU:192 tiles,exact B-C-A order and stops,End;cycles=%0d",cycle);$finish(0);
   end
  endcase
 endrule
`ifdef INVERSION_BUFFERED
 for(Integer d=0;d<valueOf(NUM_DIRS);d=d+1) begin
  rule no_spill;let x<-pmu.pmu_out_req_space[d].get();$display("FAIL unexpected PMU spill");$finish(1);endrule
 end
 rule no_noc;let x<-pmu.pmu_noc_out.get();$display("FAIL unexpected PMU offchip");$finish(1);endrule
 rule credits;pmu.offchip_read_credit_grant(False);pmu.offchip_write_credit_grant(False);endrule
`endif
endmodule
