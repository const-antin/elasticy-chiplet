import Vector::*;
import Types::*;
import Parameters::*;
import CommitIfc::*;
import MetaInstructions::*;
import UnifiedMeta::*;
function ChannelMessageBits datum(UInt#(16) v, StopToken st, TileSt ts);
 return pack(ChannelMessage {body: tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(v)),st,ts), id: GlobalPortID {sid: StreamID {id:v,compute_type:ComputeType_MU},pid:0}});
endfunction
function ChannelMessageBits ending(UInt#(16) v);
 return pack(ChannelMessage {body: tagged Tag_EndToken,id: GlobalPortID {sid: StreamID {id:v,compute_type:ComputeType_MU},pid:0}});
endfunction
function Action check(Bool b, String why);
 action if (!b) begin $display("FAIL %s",why); $finish(1); end endaction
endfunction
// Literal stop trace derived from standalone Reshape's count-of-stops rule.
module mkUnifiedMetaHigherReshapeTest(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0);
 Reg#(UInt#(16)) tx <- mkReg(0); Reg#(UInt#(16)) rx <- mkReg(0);
 rule tick; cycle<=cycle+1; endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaChunk; c.parameters[0]=3; c.parameters[1]=2;
  c.inputs[0]=tagged Valid 0; c.outputs[0]=tagged Valid 0;
  dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 rule feed(cycle>0 && tx<=9);
  StopToken st=case(tx) 0:0; 1:1; 2:2; 3:0; 4:3; 5:1; 6:2; 7:2; 8:3; default:0; endcase;
  dut.recv[0].datain(tx==9 ? ending(109) : datum(tx+100,st,truncate(tx%4)));
 endrule
 rule monitor(cycle>0); if(dut.recv[0].accept) tx<=tx+1; endrule
 rule drain(cycle>0);
  if(dut.send[0].dataout matches tagged Valid .bits) begin
   ChannelMessage m=unpack(bits);
   StopToken st=case(rx) 0:0; 1:1; 2:2; 3:0; 4:3; 5:1; 6:3; 7:2; 8:3; default:0; endcase;
   check(bits==(rx==9 ? ending(109) : datum(rx+100,st,truncate(rx%4))),"higher reshape payload/metadata/ID");
   if(rx<6) check(cycle==rx+1,"higher reshape II1");
   if(rx<6 || cycle%3==0) begin dut.send[0].ack; rx<=rx+1; end
  end
 endrule
 rule finish(cycle==60); check(tx==10 && rx==10 && dut.all_outputs_end_token_dequeued,"higher reshape completion"); $display("PASS UnifiedMetaHigherReshape split_dim2 chunk3 stops below/at/above rank II1 stalls End"); $finish(0); endrule
endmodule
// 2x2x2 grid: one real tile then End must generate seven pads. A second
// configuration exercises the inherited origin/high-stop shortcut followed
// by absent padding on two fully populated grids.
module mkGridCoverage#(Bool pad)(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0); Reg#(UInt#(16)) tx <- mkReg(0); Reg#(UInt#(16)) rx <- mkReg(0);
 Wire#(Bool) expected_accept <- mkDWire(False);
 rule tick; cycle<=cycle+1; endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaGridChunk; c.parameters[0]=2; c.parameters[1]=2; c.parameters[2]=2; c.fill=3; c.pad_enabled=pad;
  c.inputs[0]=tagged Valid 0; c.outputs[0]=tagged Valid 0; dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 rule feed(cycle>0 && tx<=(pad?1:17));
  UInt#(16) n=tx-1;
  StopToken st=tx==0?3:(n%4==3?2:(n%4==1?1:0));
  dut.recv[0].datain(tx==(pad?1:17)?ending(999):datum(tx+100,pad?0:st,3));
 endrule
 rule monitor(cycle>0); check(dut.recv[0].accept==expected_accept,"grid holds End through all pads and stalls"); if(dut.recv[0].accept) begin tx<=tx+1; end endrule
 rule drain(cycle>0);
  if(dut.send[0].dataout matches tagged Valid .bits) begin
   ChannelMessage m=unpack(bits);
   if(rx==(pad?8:17)) check(bits==ending(999),"grid End ID");
   else begin
    UInt#(16) n=pad?rx:rx-1;
    StopToken st=n%4==3?2:(n%4==1?1:0);
    if(n%8==7) st=pad?1:3;
    if(!pad && rx==0) st=4;
    Tile v=pad && rx>0 ? scalar_to_tile(3):zeroExtend(pack(rx+100));
    if(m.body!=tagged Tag_Data tuple3(tagged Tag_Tile v,st,0)) begin $display("FAIL grid rx=%d expected_st=%d actual=%h expected=%h",rx,st,pack(m.body),pack(tagged Tag_Data tuple3(tagged Tag_Tile v,st,0))); $finish(1); end
    check(m.id.sid.id==(pad && rx>0 ? 999:rx+100),"grid pad ID");
   end
   if(!pad && rx<8) check(cycle==rx+1,"grid no-padding II1");
   if((!pad && rx<8)||cycle%3==0) begin dut.send[0].ack; expected_accept<=!pad || rx==0 || rx==8; rx<=rx+1; end
  end
 endrule
 rule finish(cycle==100); check(tx==(pad?2:18) && rx==(pad?9:18) && dut.all_outputs_end_token_dequeued,"grid completion"); $display("PASS UnifiedMetaGridCoverage pad=%d End-triggered padding/no-padding stalls metadata II1",pad); $finish(0); endrule
endmodule
module mkUnifiedMetaGridEndCoverageTest(Empty); let t <- mkGridCoverage(True); endmodule
module mkUnifiedMetaGridNoPadCoverageTest(Empty); let t <- mkGridCoverage(False); endmodule
// Multi-hot selectors enumerate blocks in ascending bit order. Bit0 maps
// to a lane which ends mid-block; later selectors must skip that ended lane.
module mkUnifiedMetaGatherCoverageTest(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0); Reg#(UInt#(16)) rx <- mkReg(0);
 Vector#(NUM_PORTS,Reg#(UInt#(16))) tx <- replicateM(mkReg(0));
 rule tick; cycle<=cycle+1; endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaGather; c.rank=2;
  c.parameters[0]=0; c.parameters[1]=3; c.parameters[2]=2; c.parameters[3]=2;
  for(Integer p=0;p<3;p=p+1)c.inputs[p]=tagged Valid fromInteger(p);
  c.outputs[0]=tagged Valid 0; dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 rule sel(cycle>0 && tx[0]<3); dut.recv[0].datain(tx[0]==2?ending(999):datum(tx[0]==0?13:5,3,0)); endrule
 rule lane1(cycle>0 && tx[1]<2); dut.recv[1].datain(tx[1]==1?ending(199):datum(100,0,3)); endrule
 rule lane2(cycle>0 && tx[2]<7); dut.recv[2].datain(tx[2]==6?ending(299):datum(200+tx[2],tx[2]%2==1?2:1,3)); endrule
 for(Integer p=0;p<3;p=p+1)begin rule monitor(cycle>0); if(dut.recv[p].accept)tx[p]<=tx[p]+1; endrule end
 rule drain(cycle>0);
  if(dut.send[0].dataout matches tagged Valid .bits)begin
   UInt#(16) v=rx==0?100:199+rx; // The first lane-2 block still has another selected bit in its bucket.
   StopToken st=rx==0?0:(rx==2?2:(rx%2==0?4:1));
   check(bits==(rx==7?ending(999):datum(v,st,3)),"gather multibit early End trace");
   if(cycle%3==0)begin dut.send[0].ack; rx<=rx+1; end
  end
 endrule
 rule finish(cycle==80); check(rx==8 && tx[0]==3 && tx[1]==2 && tx[2]==7 && dut.all_outputs_end_token_dequeued,"gather coverage completion"); $display("PASS UnifiedMetaGatherCoverage multi-hot same/different bucket multitoken blocks early data End stalls"); $finish(0); endrule
endmodule
module mkUnifiedMetaMergeCoverageTest(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0);
 Vector#(NUM_PORTS,Reg#(UInt#(16))) tx <- replicateM(mkReg(0));
 Vector#(2,Reg#(UInt#(16))) rx <- replicateM(mkReg(0));
 rule tick; cycle<=cycle+1; endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaMerge; c.rank=2; c.parameters[2]=3;
  for(Integer p=0;p<4;p=p+1)c.inputs[p]=tagged Valid fromInteger(p);
  c.outputs[0]=tagged Valid 0; c.outputs[1]=tagged Valid 1; dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 for(Integer p=0;p<2;p=p+1)begin
  rule feed(cycle>0 && tx[p]<7); dut.recv[p].datain(tx[p]==6?ending(fromInteger(900+p)):datum(fromInteger(100+p*100)+tx[p],tx[p]%3==2?2:0,3)); endrule
  rule selector(cycle>=(p==0?4:1) && tx[p+2]<2); dut.recv[p+2].datain(datum(fromInteger(p==0?5:48)+tx[p+2],3,3)); endrule
 end
 for(Integer p=0;p<4;p=p+1)begin rule monitor(cycle>0); if(dut.recv[p].accept)tx[p]<=tx[p]+1; endrule end
 for(Integer p=0;p<2;p=p+1)begin
  rule drain(cycle>0);
   if(dut.send[p].dataout matches tagged Valid .bits)begin
    ChannelMessage m=unpack(bits);
    UInt#(16) block=p==0?rx[p]/3:rx[p];
    UInt#(16) v=(block%2==0?100:200)+(block/2)*3+(p==0?rx[p]%3:0);
    if(rx[p]==(p==0?12:4)) check(m.body==tagged Tag_EndToken,"merge terminal");
    else begin
     UInt#(16) payload=p==0?v:(block%2==0?5:48)+block/2;
     check(m.body==tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(payload)),p==0 && rx[p]%3==2?2:0,p==0?3:0),"merge external selectors and locked blocks");
     check(m.id.sid.id==v,"merge selector uses data ID");
    end
    if((p==0 && cycle%2==0)||(p==1 && cycle%5==0))begin dut.send[p].ack; rx[p]<=rx[p]+1; end
   end
  endrule
 end
 rule finish(cycle==150); check(rx[0]==13 && rx[1]==5 && tx[0]==7 && tx[1]==7 && tx[2]==2 && tx[3]==2 && dut.all_outputs_end_token_dequeued,"merge completion"); $display("PASS UnifiedMetaMergeCoverage external selectors delayed selector multitoken arbitration asymmetric stalls IDs End"); $finish(0); endrule
endmodule
module mkUnifiedMetaContextsCoverageTest(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0); Reg#(UInt#(16)) rx <- mkReg(0);
 Vector#(NUM_PORTS,Reg#(UInt#(16))) tx <- replicateM(mkReg(0));
 rule tick; cycle<=cycle+1; endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaContexts; c.parameters[0]=4; c.fill=3; c.initial_st=1; c.initial_tst=2;
  for(Integer p=0;p<3;p=p+1)c.inputs[p]=tagged Valid fromInteger(p);
  c.outputs[0]=tagged Valid 0; dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 for(Integer p=0;p<3;p=p+1)begin
  rule feed(cycle>0 && tx[p]<(p==1?21:5) && (p!=1 || cycle>=6)); dut.recv[p].datain(tx[p]==(p==1?20:4)?ending(999):datum(p==1?100+tx[p]:5,1,2)); endrule
  rule monitor(cycle>0); if(dut.recv[p].accept)tx[p]<=tx[p]+1; endrule
 end
 rule drain(cycle>0);
  check(!isValid(dut.send[1].dataout),"disabled Select index output remains inert");
  if(dut.send[0].dataout matches tagged Valid .bits)begin
   ChannelMessage m=unpack(bits);
   if(rx==20)check(m.body==tagged Tag_EndToken,"Select final End");
   else begin
    Tile v=rx<4?scalar_to_tile(3):zeroExtend(pack(rx+96));
    check(m.body==tagged Tag_Data tuple3(tagged Tag_Tile v,1,rx>=16?3:2),"Select four-context count-five trace");
    check(m.id.sid.id==(rx<4?7:rx+96),"Select generated/feedback ID");
   end
   if(rx<4)check(cycle==rx+1,"Select initial round II1");
   if(rx<4 || cycle%3==0)begin dut.send[0].ack; rx<=rx+1; end
  end
 endrule
 rule finish(cycle==150); check(rx==21 && tx[0]==5 && tx[1]==21 && tx[2]==5 && dut.all_outputs_end_token_dequeued,"Select completion"); $display("PASS UnifiedMetaContextsCoverage four contexts five trips no index output stalls II1 stale discard End"); $finish(0); endrule
endmodule
// Malformed dynamic trip counts have an explicit Rust contract: positive,
// equal within an interleaved round. The runner must match the DUT ERROR;
// reaching the timer is failure (Bluesim's finish status alone is unreliable).
module mkInvalidSelectCount#(Bool mismatch)(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0);
 Vector#(3,Reg#(UInt#(16))) tx <- replicateM(mkReg(0));
 rule tick;
  cycle<=cycle+1;
  if(cycle==20)begin $display("FAIL Select accepted malformed trip count"); $finish(1); end
 endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaContexts; c.parameters[0]=mismatch?2:1;
  for(Integer p=0;p<3;p=p+1)c.inputs[p]=tagged Valid fromInteger(p);
  c.outputs[0]=tagged Valid 0; dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 for(Integer p=0;p<3;p=p+1)begin
  rule feed(cycle>0);
   dut.recv[p].datain(datum(p==2?(mismatch?(tx[p]==0?3:2):0):100,0,0));
  endrule
  rule monitor(cycle>0); if(dut.recv[p].accept)tx[p]<=tx[p]+1; endrule
 end
 rule drain(cycle>0); if(isValid(dut.send[0].dataout))dut.send[0].ack; endrule
endmodule
module mkUnifiedMetaSelectZeroTripTest(Empty); let t <- mkInvalidSelectCount(False); endmodule
module mkUnifiedMetaSelectUnequalTripTest(Empty); let t <- mkInvalidSelectCount(True); endmodule

module mkUnifiedMetaZeroContextsTest(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0); Reg#(UInt#(16)) rx <- mkReg(0);
 Vector#(NUM_PORTS,Reg#(UInt#(16))) tx <- replicateM(mkReg(0));
 rule tick; cycle<=cycle+1; endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=MetaContexts; c.parameters[0]=0; c.fill=3; c.initial_st=1; c.initial_tst=2;
  for(Integer p=0;p<3;p=p+1)c.inputs[p]=tagged Valid fromInteger(p);
  c.outputs[0]=tagged Valid 0; dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 for(Integer p=0;p<3;p=p+1)begin
  rule feed(cycle>0 && tx[p]<(p==1?6:2) && (p!=1 || cycle>=6)); dut.recv[p].datain(tx[p]==(p==1?5:1)?ending(999):datum(p==1?100+tx[p]:5,1,2)); endrule
  rule monitor(cycle>0); if(dut.recv[p].accept)tx[p]<=tx[p]+1; endrule
 end
 rule drain(cycle>0);
  check(!isValid(dut.send[1].dataout),"disabled Select index output remains inert");
  if(dut.send[0].dataout matches tagged Valid .bits)begin
   ChannelMessage m=unpack(bits);
   if(rx==5)check(m.body==tagged Tag_EndToken,"Select final End");
   else begin
    Tile v=rx<1?scalar_to_tile(3):zeroExtend(pack(rx+99));
    check(m.body==tagged Tag_Data tuple3(tagged Tag_Tile v,1,rx>=4?3:2),"Select zero-context normalized count-five trace");
    check(m.id.sid.id==(rx<1?7:rx+99),"Select generated/feedback ID");
   end
   if(rx<1)check(cycle==rx+1,"Select initial round II1");
   if(rx<1 || cycle%3==0)begin dut.send[0].ack; rx<=rx+1; end
  end
 endrule
 rule finish(cycle==150); check(rx==6 && tx[0]==2 && tx[1]==6 && tx[2]==2 && dut.all_outputs_end_token_dequeued,"Select completion"); $display("PASS UnifiedMetaZeroContexts zero contexts normalized to one five trips no index output stalls II1 stale discard End"); $finish(0); endrule
endmodule
// Absent fill values cannot complete a partial chunk/grid. Reject the
// unsupported runtime shape explicitly instead of silently hanging.
module mkInvalidNoPad#(Bool chunk, Bool endClose)(Empty);
 let dut <- mkUnifiedMeta(0);
 Reg#(UInt#(16)) cycle <- mkReg(0); Reg#(UInt#(16)) tx <- mkReg(0);
 rule tick; cycle<=cycle+1; if(cycle==20)begin $display("FAIL incomplete no-padding shape did not report an error"); $finish(1); end endrule
 rule cfg(cycle==0);
  MetaInstruction c=defaultMetaInstruction; c.flow=chunk?MetaChunk:MetaGridChunk;
  c.parameters[0]=2; c.parameters[1]=chunk?0:2; c.parameters[2]=2; c.pad_enabled=False;
  c.inputs[0]=tagged Valid 0; c.outputs[0]=tagged Valid 0;
  dut.set_instruction(tagged Valid c,StreamID{id:7,compute_type:ComputeType_MU});
 endrule
 rule feed(cycle>0 && tx<2);
  dut.recv[0].datain(chunk?datum(100,1,0):(tx==0?datum(100,0,0):(endClose?ending(999):datum(101,3,0))));
 endrule
 rule monitor(cycle>0); if(dut.recv[0].accept)tx<=tx+1; endrule
 rule drain(cycle>0); if(isValid(dut.send[0].dataout))dut.send[0].ack; endrule
endmodule
module mkUnifiedMetaChunkMissingPadTest(Empty); let t <- mkInvalidNoPad(True,False); endmodule
module mkUnifiedMetaGridEndMissingPadTest(Empty); let t <- mkInvalidNoPad(False,True); endmodule
module mkUnifiedMetaGridDataMissingPadTest(Empty); let t <- mkInvalidNoPad(False,False); endmodule
