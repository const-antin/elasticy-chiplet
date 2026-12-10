package AddressStreamCancel;
import AddressStream::*;
import Configs::*;
import Types::*;
import Parameters::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;
(* synthesize *) module mkAddressStreamCancel(Empty);
 let dut <- mkAddressStream;
 Vector#(5,FIFOF#(Tile)) memory <- replicateM(mkPipelineFIFOF);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) requests <- mkReg(0);
 Reg#(UInt#(32)) received <- mkReg(0);
 Reg#(UInt#(3)) phase <- mkReg(0);
 Reg#(Bool) earlyCancel <- mkReg(False);
 rule tick;cycle<=cycle+1;endrule
 rule watchdog (cycle==300);$fatal(1,"FAIL reconfiguration deadlocked with stalled output phase=%0d requests=%0d",phase,requests);endrule
 rule configure (phase==0 || phase==2);
  Bool early <- $test$plusargs("early-cancel");earlyCancel<=early;
  AddressStreamCfg c=defaultAddressStreamCfg();c.shape[7]=phase==0 ? 64 : 3;c.stride[7]=8;c.base=phase==0 ? 0 : 1024;c.bits_per_beat=64;
  dut.set_config(tagged Valid c,StreamID{id:phase==0 ? 7 : 8,compute_type:ComputeType_IO});phase<=phase+1;
 endrule
 rule issue ((phase==1 && cycle<80) || phase==3);
  let r <- dut.request.get;memory[0].enq(zeroExtend(pack(r.address)));requests<=requests+1;
 endrule
 for(Integer i=1;i<5;i=i+1) begin
  rule memoryStage;memory[i].enq(memory[i-1].first);memory[i-1].deq;endrule
 end
 rule reply (cycle>=30);dut.response.put(memory[4].first);memory[4].deq;endrule
 // Never acknowledge the first stream's output. Reconfiguration must still
 // drain its accepted memory responses and cancel its buffered output.
 rule cancel (phase==1 && cycle>=(earlyCancel ? 20 : 80));
  dut.set_config(tagged Invalid,StreamID{id:7,compute_type:ComputeType_IO});
  if(requests!=8)$fatal(1,"FAIL response capacity reservation requests=%0d",requests);
  phase<=2;requests<=0;
 endrule
 rule drain (phase==3 &&& dut.send_data.dataout matches tagged Valid .bits);
  ChannelMessage m=unpack(bits);
  if(m.id.sid.id!=8)$fatal(1,"FAIL stale response survived reconfiguration");
  if(m.body==tagged Tag_EndToken)begin
   if(received!=3 || requests!=3)$fatal(1,"FAIL replacement stream counts");
   phase<=4;
  end else if(m.body matches tagged Tag_Data {.d,.st,.lt} &&& d matches tagged Tag_Tile .t)begin
   if(t!=zeroExtend(pack(1024+received*8)))$fatal(1,"FAIL replacement payload");received<=received+1;
  end else $fatal(1,"FAIL response type");
  dut.send_data.ack;
 endrule
 rule finish (phase==4 && dut.done);$display("PASS cancellation with full output, delayed responses, replacement stream");$finish(0);endrule
endmodule
endpackage
