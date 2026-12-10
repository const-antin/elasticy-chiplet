package SchedulerOrderRaceTest;
import Vector::*;
import StmtFSM::*;
import Parameters::*;
import Configs::*;
import Scheduler::*;
import Reconfigurable_Any::*;
import HandshakeTypes::*;
import GetPut::*;
(* synthesize *)
module mkSchedulerOrderRaceTest(Empty);
 Location loc = Location { x: 1, y: 0 };
 Scheduler#(8, ReconfigurableIO_3META_Config) sched <- mkSchedulerCore(loc);
 function ReconfigurableIO_3META_Config cfg(UInt#(16) sid);
  return ReconfigurableIO_3META_Config {io1: tagged Invalid, mu1: tagged Invalid, mu2: tagged Invalid, mu3: tagged Invalid,
   id: StreamID {id:sid, compute_type:ComputeType_IO},ready:False,targets:replicate(tagged Invalid),placement:tagged Valid loc,order_index:truncate(sid)};
 endfunction
 function RequestChannel rq(UInt#(16) sid);
  return tagged Tag_Request RequestType {request_id:GlobalPortID {sid:cfg(sid).id,pid:0},location:loc,target_location:loc,ctr:0,requester_port:0};
 endfunction
 Reg#(UInt#(32)) cycles <- mkReg(0);
 Reg#(Bool) dispatch <- mkReg(False);
 Reg#(UInt#(4)) count <- mkReg(0);
 rule watchdog;
  cycles <= cycles+1;
  if(cycles>200) begin $display("FAIL stalled dispatched=%0d",count); $finish(1); end
 endrule
 rule drain;
  let d <- sched.get_delivery();
 endrule
 rule getcfg(dispatch);
  let c <- sched.next_config.get();
  $display("DISPATCH sid=%0d",c.id.id);
  if(c.id.id != zeroExtend(count)) begin
   $display("FAIL out-of-order dispatch expected=%0d actual=%0d",count,c.id.id); $finish(1);
  end
  count <= count+1;
  dispatch<=False;
 endrule
 rule finishcfg(!dispatch && count>0);
  sched.put_done();dispatch<=True;
  if(count==4) begin $display("PASS all four dispatched"); $finish(0); end
 endrule
 mkAutoFSM(seq
  sched.write_config(cfg(0),False);
  sched.write_config(cfg(1),False);
  sched.write_config(cfg(2),False);
  sched.write_config(cfg(3),False);
  sched.start();
  sched.put_request(rq(1));
  sched.put_request(rq(2));
  sched.put_request(rq(3));
  repeat(5) noAction;
  sched.put_request(rq(0));
  dispatch<=True;
  repeat(210) noAction;
 endseq);
endmodule
endpackage
