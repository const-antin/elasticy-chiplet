package IOReadPhase;
import AddressStream::*;
import ReconfigurableIOUnit::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;
function Bool isData(ChannelMessageBits bits);
 ChannelMessage m=unpack(bits);
 return case(m.body) matches
  tagged Tag_Data .*: True;
  default: False;
 endcase;
endfunction
function Bool isEnd(ChannelMessageBits bits);
 ChannelMessage m=unpack(bits);
 return m.body == tagged Tag_EndToken;
endfunction
(* synthesize *) module mkIOReadPhase(Empty);
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins <- replicateM(mkPipelineFIFOF);
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs <- replicateM(mkPipelineFIFOF);
 Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Invalid);
 let dut <- mkReconfigurableIOUnitRDA(ins,outs,id,0);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(2)) which <- mkReg(0);
 Reg#(Bool) configured <- mkReg(False);
 Reg#(UInt#(16)) issued <- mkReg(0);
 Reg#(UInt#(16)) received <- mkReg(0);
 Reg#(UInt#(32)) first <- mkReg(0);
 Reg#(UInt#(32)) last <- mkReg(0);
 FIFOF#(Tile) responses <- mkPipelineFIFOF;
 rule tick;
  cycle<=cycle+1;
  if(cycle==2000)$fatal(1,"FAIL phase-tagged request timeout");
 endrule
 rule configure (!configured);
  AddressStreamCfg c=defaultAddressStreamCfg();
  c.shape[7]=64;c.stride[7]=128;c.base=which==0?128:16384;c.bits_per_beat=1024;
  c.file_path_id=which==0?11:22;
  StreamID sid=StreamID{id:zeroExtend(which),compute_type:ComputeType_IO};
  dut.control.set_new_config(tagged Valid tagged Tag_PhasedAddressStream PhasedAddressStreamCfg{
   phase:which==0?1:9,stream:c},sid);
  id<=tagged Valid GlobalPortID{sid:sid,pid:0};configured<=True;
 endrule
 rule grant;
  dut.control.offchip_read_credit_grant(True);
  // A late grant for phase1 must NOT authorize a new phase9 request.
  dut.control.read_credit_grant_phase(cycle<300?1:9);
  dut.control.offchip_write_credit_grant(False);
 endrule
 rule request (configured);
  let r<-dut.request.get;
  UInt#(64) expected=(which==0?128:16384)+zeroExtend(issued)*128;
  if(r.write || r.address!=expected || issued>=64 || (which==1 && cycle<300))
   $fatal(1,"FAIL wrong address or stale-phase grant which=%0d cc=%0d address=%0d",which,cycle,r.address);
  responses.enq(zeroExtend(pack(r.address)));issued<=issued+1;
 endrule
 rule respond;
  dut.response.put(responses.first);responses.deq;
 endrule
 rule drain_data (configured && outs[0].notEmpty && isData(outs[0].first));
  ChannelMessage m=unpack(outs[0].first);outs[0].deq;
  if(m.body matches tagged Tag_Data {.data,.st,.tst}) begin
  UInt#(64) expected=(which==0?128:16384)+zeroExtend(received)*128;
  if(data!=tagged Tag_Tile zeroExtend(pack(expected)) || st!=(received==63?1:0) || tst!=0)
   $fatal(1,"FAIL phase payload/stop mismatch");
  $display("PHASE_DATA which=%0d index=%0d cc=%0d",which,received,cycle);
  if(received==0)first<=cycle;
  else if(cycle!=last+1)$fatal(1,"FAIL granted stream does not sustain II1 last=%0d now=%0d",last,cycle);
  last<=cycle;received<=received+1;
  end
 endrule
 rule drain_end (configured && outs[0].notEmpty && isEnd(outs[0].first));
  outs[0].deq;
  if(received!=64 || issued!=64 || last-first!=63)$fatal(1,"FAIL phase End/count");
  $display("PHASE_PASS phase=%0d count=%0d first=%0d last=%0d end=%0d",which==0?1:9,received,first,last,cycle);
  if(which==1)begin $display("PASS IO_READ_PHASE stale grants rejected; both phases II1");$finish(0);end
  which<=1;configured<=False;issued<=0;received<=0;
 endrule

endmodule
endpackage
