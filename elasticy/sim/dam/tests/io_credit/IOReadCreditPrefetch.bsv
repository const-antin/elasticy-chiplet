package IOReadCreditPrefetch;
import AddressStream::*;
import AddressStreamFile::*;
import ReconfigurableIOUnit::*;
import OffChipCredit::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;
(* synthesize *) module mkIOReadCreditPrefetch(Empty);
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
 StreamID sid=StreamID{id:0,compute_type:ComputeType_IO};
 Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid GlobalPortID{sid:sid,pid:0});
 Reg#(Bool) started <- mkReg(False);
 let dut <- mkReconfigurableIOUnitRDA(ins,outs,id,0);
 let memory <- mkAddressStreamFile(dut.request,dut.response);
 Reg#(Bool) groupWant[2] <- mkCReg(2,False);
 Reg#(Bool) systemWant <- mkReg(False);
 function Bool want(UInt#(8) j)=systemWant;
 function Bool noWant(UInt#(8) j)=False;
 function UInt#(32) cost(UInt#(8) j)=1;
 let hub <- mkOffChipCreditMultiArbiter(1,2,1,2,1,want,cost,noWant,cost);
 Reg#(Bool) direct <- mkReg(False);
 rule sampleGroup (started);groupWant[1]<=dut.control.offchip_read_credit_wanted;endrule
 rule sampleSystem (started);systemWant<=groupWant[1];endrule
 rule grant (started);
  dut.control.offchip_read_credit_grant(direct || hub.read_granted(0));
  dut.control.offchip_write_credit_grant(False);
 endrule
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) count <- mkReg(0);
 Reg#(UInt#(32)) first <- mkReg(0);
 Reg#(UInt#(32)) last <- mkReg(0);
 rule tick;cycle<=cycle+1;if(cycle==10000)$fatal(1,"FAIL timeout");endrule
 rule configure (!started);
  Bool mode <- $test$plusargs("direct-grants");direct<=mode;
  AddressStreamCfg c=defaultAddressStreamCfg();
  c.direction=tagged Read{output_idx:0};c.shape[7]=1024;c.stride[7]=128;c.bits_per_beat=1024;c.file_path_id=-1;
  dut.control.set_new_config(tagged Valid (tagged Tag_AddressStream c),sid);
  memory.configure(tagged Valid c);started<=True;
 endrule
 rule drain (started && outs[0].notEmpty);
  ChannelMessage m=unpack(outs[0].first);outs[0].deq;
  if(m.body==tagged Tag_EndToken) begin
   if(count!=1024)$fatal(1,"FAIL count %0d",count);
   if(last-first!=1023)$fatal(1,"FAIL refill bubbles: 1024 tiles span=%0d expected=1023",last-first);
   $display("PASS direct=%0d count=%0d first=%0d last=%0d span=%0d end=%0d",direct,count,first,last,last-first,cycle);$finish(0);
  end else begin
   if(count==0)first<=cycle;
   if(count<20)$display("DATA cycle=%0d gap=%0d",cycle,cycle-last);
   last<=cycle;count<=count+1;
  end
 endrule
endmodule
endpackage
