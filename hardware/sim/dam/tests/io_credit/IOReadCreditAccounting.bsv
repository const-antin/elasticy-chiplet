package IOReadCreditAccounting;
import AddressStream::*; import ReconfigurableIOUnit::*; import OffChipCredit::*;
import Configs::*; import Types::*; import Parameters::*; import Vector::*;
import FIFOF::*; import GetPut::*; import CommitIfc::*;
(* synthesize *) module mkIOReadCreditAccounting(Empty);
 Vector#(NUM_INPUTS,FIFOF#(ChannelMessageBits)) ins <- replicateM(mkFIFOF);
 Vector#(NUM_OUTPUTS,FIFOF#(ChannelMessageBits)) outs <- replicateM(mkFIFOF);
 StreamID sid=StreamID{id:0,compute_type:ComputeType_IO};
 Reg#(Maybe#(GlobalPortID)) id <- mkReg(tagged Valid GlobalPortID{sid:sid,pid:0});
 let dut <- mkReconfigurableIOUnitRDA(ins,outs,id,0);
 Reg#(Bool) groupWant[2] <- mkCReg(2,False);
 Reg#(Bool) systemWant <- mkReg(False);
 function Bool want(UInt#(8) j)=systemWant;
 function Bool noWant(UInt#(8) j)=False;
 function UInt#(32) cost(UInt#(8) j)=1;
 let hub <- mkOffChipCreditMultiArbiter(1,1,1,1,1,want,cost,noWant,cost);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Reg#(UInt#(32)) grants <- mkReg(0);
 Reg#(UInt#(32)) requests <- mkReg(0);
 Reg#(UInt#(32)) responses <- mkReg(0);
 Reg#(UInt#(32)) received <- mkReg(0);
 Reg#(UInt#(32)) pausedGrants <- mkReg(0);
 Reg#(UInt#(32)) resumeAt <- mkReg(0);
 Reg#(UInt#(3)) phase <- mkReg(0);
 FIFOF#(Tuple2#(UInt#(64),UInt#(32))) pending <- mkFIFOF;
 function AddressStreamCfg readerConfig();
  AddressStreamCfg c=defaultAddressStreamCfg();c.direction=tagged Read{output_idx:0};
  c.shape[7]=64;c.stride[7]=128;c.bits_per_beat=1024;c.file_path_id=-1;return c;
 endfunction
 rule tick;
  cycle<=cycle+1;
  if(cycle==3000)$fatal(1,"FAIL timeout");
 endrule
 rule check_accounting;
  if(requests>grants)$fatal(1,"FAIL issued uncredited memory request");
  if(grants-requests>8)$fatal(1,"FAIL unbounded read-credit prefetch balance=%0d",grants-requests);
  if(cycle==80 && (grants<4 || requests!=2))$fatal(1,"FAIL did not prefetch during outstanding request grants=%0d requests=%0d",grants,requests);
  if(cycle==350)pausedGrants<=grants;
  if(cycle==399 && pausedGrants!=grants)$fatal(1,"FAIL kept taking grants under sustained output backpressure");
 endrule
 rule sampleGroup (phase!=0);groupWant[1]<=dut.control.offchip_read_credit_wanted;endrule
 rule sampleSystem (phase!=0);systemWant<=groupWant[1];endrule
 rule grant (phase!=0);
  let g=hub.read_granted(0);dut.control.offchip_read_credit_grant(g);dut.control.offchip_write_credit_grant(False);

 endrule
 rule count_grants (hub.read_granted(0));grants<=grants+1;endrule
 rule configure (phase==0 || (phase==2 && cycle>=resumeAt));
  dut.control.set_new_config(tagged Valid (tagged Tag_AddressStream readerConfig()),sid);
  phase<=phase==0?1:3;
 endrule
 rule issue (phase==1 || phase==3);
  let r <- dut.request.get;
  if(r.write || r.address!=zeroExtend((requests%64)*128))$fatal(1,"FAIL request type/address");
  pending.enq(tuple2(r.address,requests==0?128:cycle+3));requests<=requests+1;
 endrule
 rule reply (pending.notEmpty && cycle>=tpl_2(pending.first));
  dut.response.put(zeroExtend(pack(tpl_1(pending.first))));pending.deq;responses<=responses+1;
 endrule
 rule drain ((phase==1 || phase==3) && !(cycle>=200 && cycle<400));
  ChannelMessage m=unpack(outs[0].first);outs[0].deq;
  if(m.body==tagged Tag_EndToken)begin
   if(phase==1)begin
    if(received!=64 || requests!=64 || responses!=64)$fatal(1,"FAIL first stream counts");
    dut.control.set_new_config(tagged Invalid,sid);phase<=2;resumeAt<=cycle+32;
   end else begin
    if(received!=128 || requests!=128 || responses!=128)$fatal(1,"FAIL second stream counts");
    $display("PASS delayed response, output backpressure, bounded late grants and reconfiguration: requests=%0d responses=%0d tiles=%0d grants=%0d balance=%0d",requests,responses,received,grants,grants-requests);$finish(0);
   end
  end else if(m.body matches tagged Tag_Data {.d, .st, .lt} &&& d matches tagged Tag_Tile .t)begin
   if(t!=zeroExtend(pack((received%64)*128)))$fatal(1,"FAIL payload order");
   received<=received+1;
  end else $fatal(1,"FAIL unexpected output");
 endrule
endmodule
endpackage
