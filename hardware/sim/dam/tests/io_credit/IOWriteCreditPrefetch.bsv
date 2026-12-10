package IOWriteCreditPrefetch;
import AddressStream::*;
import ReconfigurableIOUnit::*;
import OffChipCredit::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
(* synthesize *) module mkIOWriteCreditPrefetch(Empty);
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
 StreamID sid=StreamID{id:0,compute_type:ComputeType_IO};
 Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid GlobalPortID{sid:sid,pid:0});
 let dut <- mkReconfigurableIOUnitRDA(ins,outs,id,0);
 Reg#(Bool) started <- mkReg(False);
 Reg#(Bool) groupWant[2] <- mkCReg(2,False);
 Reg#(Bool) systemWant <- mkReg(False);
 function Bool want(UInt#(8) j)=systemWant;
 function Bool noWant(UInt#(8) j)=False;
 function UInt#(32) cost(UInt#(8) j)=1;
 let hub <- mkOffChipCreditMultiArbiter(1,1,1,1,1,noWant,cost,want,cost);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) supplied <- mkReg(0);
 Reg#(UInt#(32)) count <- mkReg(0);
 Reg#(UInt#(32)) first <- mkReg(0);
 Reg#(UInt#(32)) last <- mkReg(0);
 rule tick;cycle<=cycle+1;if(cycle==15000)$fatal(1,"FAIL writer timeout");endrule
 rule configure (!started);
  AddressStreamCfg c=defaultAddressStreamCfg();
  c.direction=tagged Write{input_idx:0};c.shape[7]=1024;c.stride[7]=128;c.bits_per_beat=1024;c.file_path_id=-1;
  dut.control.set_new_config(tagged Valid (tagged Tag_AddressStream c),sid);started<=True;
 endrule
 rule sampleGroup (started);groupWant[1]<=dut.control.offchip_write_credit_wanted;endrule
 rule sampleSystem (started);systemWant<=groupWant[1];endrule
 rule grant (started);
  dut.control.offchip_read_credit_grant(False);
  dut.control.offchip_write_credit_grant(hub.write_granted(0));
 endrule
 rule supply (started && supplied<=1024);
  ChannelMessage m=ChannelMessage{id:GlobalPortID{sid:sid,pid:0},body:tagged Tag_EndToken};
  if(supplied<1024)m.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(supplied)),supplied==1023?1:0,0);
  ins[0].enq(pack(m));supplied<=supplied+1;
 endrule
 rule memory (started);
  let r <- dut.request.get;
  if(!r.write || r.address!=zeroExtend(count)*128 || r.data!=zeroExtend(pack(count)))$fatal(1,"FAIL writer payload/address");
  if(count==0)first<=cycle;last<=cycle;count<=count+1;
 endrule
 rule finish (started && dut.control.all_outputs_end_token_dequeued);
  if(count!=1024 || last-first!=1023)$fatal(1,"FAIL writer throughput count=%0d span=%0d expected=1023",count,last-first);
  $display("PASS writer count=%0d span=%0d",count,last-first);$finish(0);
 endrule
endmodule
endpackage
