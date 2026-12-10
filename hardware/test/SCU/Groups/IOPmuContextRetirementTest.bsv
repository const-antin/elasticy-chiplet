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

// A's input closes before its outgoing fabric connection. B already requests
// the same lane. Opening B before A's output retires must not make A wait for
// B's transport close while B's data waits for its output context.
(* synthesize *)
module mkIOPmuContextRetirementTest(Empty);
 let dut <- mkReconfigurableIO_3META_PMU(Location{x:1,y:0},Location{x:0,y:2},0);
 Reg#(UInt#(32)) cycle <- mkReg(0);
 Vector#(2,Reg#(Bool)) connected <- replicateM(mkReg(False));
 Vector#(2,Reg#(UInt#(4))) sent <- replicateM(mkReg(0));
 Vector#(2,Reg#(UInt#(4))) received <- replicateM(mkReg(0));
 Vector#(2,Reg#(UInt#(2))) ends <- replicateM(mkReg(0));
 Reg#(UInt#(3)) configs <- mkReg(0);
 function GlobalPortID owner(UInt#(16) k)=GlobalPortID{sid:StreamID{id:k,compute_type:ComputeType_IO},pid:0};
 function ReconfigurableIO_3META_PMU_Config cfg(UInt#(16) k);
  Vector#(NUM_PORTS,Maybe#(TargetLoc)) targets=replicate(tagged Invalid);
  targets[0]=tagged Valid TargetLoc{gpid:GlobalPortID{sid:StreamID{id:40+k,compute_type:ComputeType_PMU},pid:0},location:Location{x:2,y:1}};
  return ReconfigurableIO_3META_PMU_Config{io1:tagged Invalid,pmu1:tagged Invalid,
   mu1:tagged Valid tagged Tag_Flatten FlattenConfig{input_idx:0,output_idx:0,rank:1},mu2:tagged Invalid,mu3:tagged Invalid,
   id:owner(k).sid,ready:False,targets:targets,placement:tagged Valid Location{x:1,y:0},order_index:truncate(k)};
 endfunction
 rule tick;
  cycle<=cycle+1;
 endrule
 rule timeout_check(cycle==5000);
  $fatal(1,"retirement timeout configs=%0d sent=%0d,%0d received=%0d,%0d ends=%0d,%0d",configs,sent[0],sent[1],received[0],received[1],ends[0],ends[1]);
 endrule
 Reg#(Bool) input_idle_snapshot <- mkReg(True);
 rule snapshot_transport;
  input_idle_snapshot<=(!connected[0] || sent[0]==3) && (!connected[1] || sent[1]==3);
 endrule
 rule transport;
  // B's admitted connection stays live until its complete payload is accepted.
  Bool input_idle=(!connected[0] || sent[0]==3) && (!connected[1] || sent[1]==3);
  dut.context_transport_idle(input_idle_snapshot,cycle<400 || cycle>=1200);
  dut.offchip_read_credit_grant(True);dut.offchip_write_credit_grant(True);
`ifdef DAM_PHASED_READS
  dut.offchip_read_grant_phase(dut.offchip_read_phase);
`endif
 endrule
 rule config_event(dut.reconfig_applied);configs<=configs+1;endrule
 rule connect;
  let rsp<-dut.get_port_responses[0].get_port_response;
  if(rsp matches tagged Tag_Response .r) begin
   UInt#(1) k=truncate(r.request.request_id.sid.id);
   connected[k]<=True;
   $display("RETIRE_CONNECT cycle=%0d sid=%0d",cycle,k);
  end else $fatal(1,"unexpected handshake response");
 endrule
 for(Integer k=0;k<2;k=k+1) begin
  rule send(connected[k] && sent[k]<3 && (k==0 || sent[0]==3) && (sent[k]<2 || cycle>=600));
   ChannelMessage m=ChannelMessage{id:owner(fromInteger(k)),body:tagged Tag_EndToken};
   if(sent[k]<2)m.body=tagged Tag_Data tuple3(tagged Tag_Tile zeroExtend(pack(sent[k])),sent[k]==1 ? 2 : 0,0);
   dut.recvs[0].datain(pack(m));
  endrule
  rule accepted(connected[k] && sent[k]<3 && (k==0 || sent[0]==3) && (sent[k]<2 || cycle>=600) && dut.recvs[0].accept);
   sent[k]<=sent[k]+1;
  endrule
 end
 FIFOF#(RequestChannel) requests<-mkFIFOF;
 rule capture;let rq<-dut.public_output_handshakes[0].get_next_request_to_scheduler;requests.enq(rq);endrule
 rule reply;
  let rq=requests.first;requests.deq;
  if(rq matches tagged Tag_Request .r)dut.public_output_handshakes[0].put_response(tagged Tag_Response Response{request:r,location:r.target_location});
 endrule
 rule receive;
  let out=dut.sends[0].dataout;ChannelMessage m=unpack(out.data);
  UInt#(1) k=truncate(m.id.sid.id-40);
  dut.sends[0].ack;
  case(m.body) matches
   tagged Tag_Data {.data,.st,.tst}:begin
    if(received[k]>=2 || data!=tagged Tag_Tile zeroExtend(pack(received[k])) || st!=(received[k]==1 ? 1 : 0))$fatal(1,"payload mismatch");
    received[k]<=received[k]+1;
   end
   tagged Tag_EndToken:begin
    if(received[k]!=2 || ends[k]!=0)$fatal(1,"bad End");
    ends[k]<=ends[k]+1;$display("RETIRE_END cycle=%0d sid=%0d",cycle,k);
   end
  endcase
 endrule
 mkAutoFSM(seq
  dut.write_config(cfg(0),False);dut.write_config(cfg(1),False);dut.start;
  await(cycle>=200);
  dut.scheduler_requests[0].put(tagged Tag_Request RequestType{request_id:owner(0),location:Location{x:0,y:0},ctr:0,requester_port:0,target_location:Location{x:1,y:0}});
  await(cycle>=400);
  dut.scheduler_requests[0].put(tagged Tag_Request RequestType{request_id:owner(1),location:Location{x:0,y:0},ctr:0,requester_port:0,target_location:Location{x:1,y:0}});
  await(dut.is_finished);
  action
   if(configs!=2 || ends[0]!=1 || ends[1]!=1 || sent[0]!=3 || sent[1]!=3)$fatal(1,"incomplete contexts");
   $display("PASS IO_PMU_CONTEXT_RETIREMENT configs=2 tiles=4 ends=2");$finish(0);
  endaction
 endseq);
endmodule
