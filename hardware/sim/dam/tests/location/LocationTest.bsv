package LocationTest;
import Scheduler::*;
import Configs::*;
import Parameters::*;
import Types::*;
import StmtFSM::*;
import FIFOF::*;
import HandshakeInput::*;
import HandshakeOutput::*;
import HandshakeTypes::*;
import GetPut::*;
import CommitIfc::*;
typedef struct {StreamID sid; Location loc;} TestConfig deriving(Bits, Eq, FShow);
instance HasStreamID#(TestConfig);
 function StreamID getStreamID(TestConfig c) = c.sid;
endinstance
instance HasPlacement#(TestConfig);
 function Maybe#(Location) getPlacement(TestConfig c) = tagged Valid c.loc;
endinstance
instance HasOrderIndex#(TestConfig);
 function OrderIndex getOrderIndex(TestConfig c) = 0;
endinstance
(* synthesize *)
module mkLocationTest(Empty);
 Location oldLoc = Location{x:0,y:0};
 Location newLoc = Location{x:3,y:5};
 StreamID sid=StreamID{id:0,compute_type:ComputeType_IO};
 GlobalPortID gp=GlobalPortID{sid:sid,pid:0};
 Scheduler#(10,TestConfig) moved <- mkSchedulerCore(oldLoc);
 Scheduler#(10,TestConfig) fixed <- mkSchedulerCore(oldLoc);
 FIFOF#(ChannelMessageBits) inputq <- mkFIFOF;
 FIFOF#(ChannelMessageBits) outputq <- mkFIFOF;
 InputHandshake_IFC ih <- mkInputHandshake(inputq,outputq,oldLoc);
 OutputHandshake_IFC oh <- mkOutputHandshake(oldLoc);
 Reg#(Bool) drive <- mkReg(False);
 Reg#(Bool) reject_relocation <- mkReg(False);
 Reg#(UInt#(32)) cycles <- mkReg(0);
 rule tick;
   cycles <= cycles+1;
   if(cycles>100) begin $display("FAIL timeout"); $finish(1); end
 endrule
 rule late_relocation(reject_relocation);
   moved.set_location(oldLoc);
   $display("FAIL late relocation accepted"); $finish(1);
 endrule
 rule output_drive(drive);
   oh.rcv.datain(pack(ChannelMessage{body:tagged Tag_Data tuple3(tagged Tag_Tile 7,0,0),id:gp}));
 endrule
 mkAutoFSM(seq
   action moved.set_location(newLoc); ih.set_location(newLoc); oh.set_location(newLoc); endaction
   action moved.write_config(TestConfig{sid:sid,loc:oldLoc},True); fixed.write_config(TestConfig{sid:sid,loc:newLoc},True); endaction
   action moved.write_config(TestConfig{sid:sid,loc:newLoc},True); fixed.write_config(TestConfig{sid:sid,loc:oldLoc},True); endaction
   action moved.start; fixed.start; reject_relocation<=True; ih.reconfigure(gp); oh.reconfigure(tagged Valid TargetLoc{gpid:gp,location:oldLoc}); endaction
   action
     let a <- moved.next_config.get; let b <- fixed.next_config.get;
     if(a.loc != newLoc || b.loc != oldLoc) begin $display("FAIL scheduler location filter"); $finish(1); end
     inputq.enq(pack(ChannelMessage{body:tagged Tag_Request ChannelMessageRequestType{location:oldLoc,ctr:0,requester_port:0,target_location:newLoc},id:gp}));
     drive<=True;
   endaction
   action
     let r <- ih.get_response; $display("TEST input response received");
     case(r) matches
       tagged Tag_Response .resp: if(resp.location != newLoc) begin $display("FAIL input response location"); $finish(1); end
       default: begin $display("FAIL unexpected response"); $finish(1); end
     endcase
   endaction
   action
     let r <- oh.get_next_request_to_scheduler; $display("TEST output request received");
     case(r) matches
       tagged Tag_Request .req: if(req.location != newLoc) begin $display("FAIL output request location"); $finish(1); end
       default: begin $display("FAIL unexpected request"); $finish(1); end
     endcase
     drive<=False;
     moved.put_done; fixed.put_done;
   endaction
   $display("TEST waiting scheduler done");
   await(moved.is_finished && fixed.is_finished);
   $display("PASS relocated and static schedulers; input/output handshake locations; late setter guarded");
   $finish(0);
 endseq);
endmodule
endpackage
