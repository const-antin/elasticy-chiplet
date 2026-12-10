import Reconfigurable_IO_3META_PMU::*;
import Reconfigurable_Any::*;
import AddressStream::*;
import Configs::*;
import Parameters::*;
import Types::*;
import Vector::*;
import GetPut::*;
import StmtFSM::*;
import FIFOF::*;
import HandshakeTypes::*;
import CommitIfc::*;
import InterconnectTypes::*;

// GPT-OSS packs a Self reader on lane 1 beside metadata on lane 0.
// The metadata request arrives AFTER all read requests have issued.
// Its input owner must survive even while the next Self reader prefetches.
(* synthesize *)
module mkIOPmuLateAuxiliaryTest(Empty);
 let dut<-mkReconfigurableIO_3META_PMU(Location{x:1,y:0},Location{x:0,y:2},0);
 Reg#(UInt#(32)) cycle<-mkReg(0);
 Reg#(Bool) connected<-mkReg(False);
 Reg#(UInt#(8)) sent<-mkReg(0);
 Reg#(UInt#(16)) reads<-mkReg(0);
 Reg#(Bool) remap<-mkReg(False);
 Reg#(Bool) passthrough<-mkReg(False);
 Reg#(Bool) early<-mkReg(False);
 Vector#(3,Reg#(UInt#(16))) received<-replicateM(mkReg(0));
 Vector#(3,Reg#(UInt#(2))) ends<-replicateM(mkReg(0));
 FIFOF#(AddressRequest) memory<-mkFIFOF;
 GlobalPortID owner=GlobalPortID{sid:StreamID{id:0,compute_type:ComputeType_IO},pid:0};
 function UInt#(16) outputCount(UInt#(2) k)=k==2 ? 1280 : (k==0 && passthrough ? 8 : 32);
 function ReconfigurableIO_3META_PMU_Config cfg(UInt#(16) k);
  AddressStreamCfg c=defaultAddressStreamCfg();
  c.direction=tagged Read{output_idx:k==0 ? 1 : 0};
  c.shape[7]=k==0 ? 32 : 1280;c.stride[7]=8;c.base=k==0 ? 1024 : 4096;c.bits_per_beat=64;
  BufferizeConfig b=unpack(0);b.data_input_idx=k==0 ? 1 : 0;b.data_output_idx=b.data_input_idx;
  b.token_input_idx=tagged Invalid;b.token_output_idx=tagged Invalid;b.rank=1;b.storage_limit=1024;b.passthrough=True;
  Vector#(NUM_PORTS,Maybe#(TargetLoc)) targets=replicate(tagged Invalid);
  targets[0]=tagged Valid TargetLoc{gpid:GlobalPortID{sid:StreamID{id:k==0 ? 40 : 42,compute_type:ComputeType_PMU},pid:0},location:Location{x:2,y:1}};
  if(k==0) targets[1]=tagged Valid TargetLoc{gpid:GlobalPortID{sid:StreamID{id:41,compute_type:ComputeType_PMU},pid:0},location:Location{x:2,y:1}};
  return ReconfigurableIO_3META_PMU_Config{
`ifdef DAM_PHASED_CONFIG
   io1:tagged Valid tagged Tag_PhasedAddressStream PhasedAddressStreamCfg{phase:truncate(k),stream:c},
`else
   io1:tagged Valid tagged Tag_AddressStream c,
`endif
   pmu1:tagged Valid tagged Tag_Bufferize b,
   mu1:k==0 && !passthrough ? tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig{input_idx:0,output_idx:remap ? 2 : 0,num_repeats:1} : tagged Invalid,
   mu2:k==0 && !passthrough ? tagged Valid tagged Tag_RepeatStatic RepeatStaticConfig{input_idx:remap ? 2 : 0,output_idx:0,num_repeats:4} : tagged Invalid,
   mu3:tagged Invalid,id:StreamID{id:k,compute_type:ComputeType_IO},ready:True,
   targets:targets,placement:tagged Valid Location{x:1,y:0},order_index:truncate(k)};
 endfunction
 rule tick;cycle<=cycle+1;endrule
 rule timeout(cycle==8000);
  $fatal(1,"late auxiliary timeout connected=%0d sent=%0d reads=%0d outputs=%0d,%0d,%0d ends=%0d,%0d,%0d",connected,sent,reads,received[0],received[1],received[2],ends[0],ends[1],ends[2]);
 endrule
 rule grants;
  dut.context_transport_idle(True,True);dut.offchip_read_credit_grant(True);dut.offchip_write_credit_grant(True);
`ifdef DAM_PHASED_READS
  dut.offchip_read_grant_phase(dut.offchip_read_phase);
`endif
 endrule
 rule read_request;
  let rq<-dut.memory_requests.get;
  UInt#(64) expected=reads<32 ? 1024+zeroExtend(reads)*8 : 4096+zeroExtend(reads-32)*8;
  if(rq.write || rq.address!=expected || reads>=1312)$fatal(1,"late auxiliary read address mismatch");
  reads<=reads+1;memory.enq(rq);
 endrule
 rule response;let rq=memory.first;memory.deq;dut.memory_responses.put(zeroExtend(pack(rq.address)));endrule
 rule connect;
  let rsp<-dut.get_port_responses[0].get_port_response;
  if(rsp matches tagged Tag_Response .r)begin
   if(r.request.request_id!=owner)$fatal(1,"wrong auxiliary owner");
   connected<=True;$display("AUX_CONNECT cycle=%0d",cycle);
  end else $fatal(1,"auxiliary handshake rejected");
 endrule
 rule offer(connected && cycle>=2000 && sent<9 && (sent<8 || cycle>=2500));
  ChannelMessage m=ChannelMessage{id:owner,body:tagged Tag_EndToken};
  if(sent<8)m.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent)),sent==7 ? 1 : 0,0);
  dut.recvs[0].datain(pack(m));
 endrule
 rule accept(connected && cycle>=2000 && sent<9 && (sent<8 || cycle>=2500) && dut.recvs[0].accept);sent<=sent+1;endrule
 for(Integer p=0;p<2;p=p+1)begin
  FIFOF#(RequestChannel) requests<-mkFIFOF;
  rule request;let rq<-dut.public_output_handshakes[p].get_next_request_to_scheduler;requests.enq(rq);endrule
  rule reply;
   let rq=requests.first;requests.deq;
   if(rq matches tagged Tag_Request .r)dut.public_output_handshakes[p].put_response(tagged Tag_Response Response{request:r,location:r.target_location});
  endrule
  rule consume;
   let out=dut.sends[p].dataout;ChannelMessage m=unpack(out.data);UInt#(2) k=truncate(m.id.sid.id-40);
   dut.sends[p].ack;
   case(m.body) matches
    tagged Tag_Data {.data,.st,.tst}:begin
     UInt#(64) expected=k==0 ? zeroExtend(passthrough ? received[k] : received[k]/4) : (k==1 ? 1024+zeroExtend(received[k])*8 : 4096+zeroExtend(received[k])*8);
     if(data!=tagged Tag_Tile zeroExtend(pack(expected)) || received[k]>=outputCount(k) || ends[k]!=0)$fatal(1,"late auxiliary payload mismatch k=%0d i=%0d",k,received[k]);
     received[k]<=received[k]+1;
    end
    tagged Tag_EndToken:begin
     if(received[k]!=outputCount(k) || ends[k]!=0)$fatal(1,"late auxiliary early/duplicate End");
     ends[k]<=ends[k]+1;$display("AUX_END cycle=%0d stream=%0d",cycle,k);
    end
   endcase
  endrule
 end
 mkAutoFSM(seq
  action
   let r<-$test$plusargs("remap");remap<=r;
   let p<-$test$plusargs("passthrough");passthrough<=p;
   let e<-$test$plusargs("early");early<=e;
  endaction
  dut.write_config(cfg(0),True);dut.write_config(cfg(1),True);dut.start;
  await(cycle>=(early ? 400 : 2000));
  action if(!early && reads<=32)$fatal(1,"successor prefetch did not overlap pending auxiliary input");endaction
  dut.scheduler_requests[0].put(tagged Tag_Request RequestType{request_id:owner,location:Location{x:0,y:0},ctr:0,requester_port:0,target_location:Location{x:1,y:0}});
  await(dut.is_finished);
  action
   if(reads!=1312 || sent!=9 || ends[0]!=1 || ends[1]!=1 || ends[2]!=1)$fatal(1,"incomplete late auxiliary test");
   $display("PASS IO_PMU_LATE_AUXILIARY reads=1312 auxiliary=8 outputs=%0d ends=3 remap=%0d passthrough=%0d early=%0d",received[0]+received[1]+received[2],remap,passthrough,early);$finish(0);
  endaction
 endseq);
endmodule
