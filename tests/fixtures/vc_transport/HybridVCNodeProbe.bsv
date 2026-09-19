package HybridVCNodeProbe;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import CommitIfc::*;
import StmtFSM::*;
import Types::*;
import Parameters::*;
import HybridVCProtocol::*;
import HybridVCTypes::*;
import HybridVCRouter::*;
import HybridVCControl::*;
import HybridVCSetup::*;
import HybridVCNode::*;
import HybridVCMesh::*;
import InterconnectTypes::*;

`ifndef HYBRID_PROBE_PENDING_SLOTS
`define HYBRID_PROBE_PENDING_SLOTS 8
`endif
typedef `HYBRID_PROBE_PENDING_SLOTS ProbePendingSlots;

// Real routers/control planes/setup nodes, including an XY turn and YX return.
// Compile local management once, reuse it at each location. The data core's
// separate physical permission ports preserve simultaneous directions here.
(* synthesize *)
module mkProbeHybridSetup#(Location here)(HybridSetupNode#(ProbePendingSlots));
    let setup <- mkHybridSetupNode(here);
    return setup;
endmodule

module mkHybridVCNodeProbe(Empty);
    Vector#(4, HybridVCNode#(ProbePendingSlots)) nodes = newVector;
    let setup_a <- mkProbeHybridSetup(Location {x:1,y:1});
    let setup_b <- mkProbeHybridSetup(Location {x:2,y:1});
    let setup_c <- mkProbeHybridSetup(Location {x:2,y:2});
    let setup_d <- mkProbeHybridSetup(Location {x:1,y:2});
    nodes[0] <- mkHybridVCNodeWithSetup(Location {x:1,y:1},setup_a);
    nodes[1] <- mkHybridVCNodeWithSetup(Location {x:2,y:1},setup_b);
    nodes[2] <- mkHybridVCNodeWithSetup(Location {x:2,y:2},setup_c);
    nodes[3] <- mkHybridVCNodeWithSetup(Location {x:1,y:2},setup_d);
    Vector#(2,Vector#(2,HybridVCNode#(ProbePendingSlots))) mesh=newVector;
    mesh[0][0]=nodes[0]; mesh[0][1]=nodes[1];
    mesh[1][0]=nodes[3]; mesh[1][1]=nodes[2];
    let edges <- mkHybridVCMeshConnections(mesh);
    HybridConnectionKey key = HybridConnectionKey {source:Location{x:1,y:1},source_port:3,
        target:Location{x:2,y:2},target_port:GlobalPortID{sid:unpack(1),pid:2},generation:1};
    HybridControl setup = HybridControl {tag:HSetup,key:key,setup_id:1,mode_epoch:0,count:0,age:1,
        allocation_epoch:0,vc:0,target:key.source,waiter:key.source,request_ctr:3,
        private_possible:False,upgrade:False,reverse_path:False};
    Reg#(Maybe#(HybridControl)) mapping <- mkReg(tagged Invalid);
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(UInt#(32)) sent <- mkReg(0);
    Reg#(UInt#(32)) received <- mkReg(0);
    Reg#(UInt#(32)) first <- mkReg(0);
    rule tick; cycle <= cycle + 1; endrule
    rule timeout(cycle == 1000); $display("FAIL node topology timeout sent=%0d received=%0d",sent,received); $finish(1); endrule
    rule permissions;
        nodes[2].data.destination_ready(4'b0100);
    endrule
    rule inject(isValid(mapping) && sent<33);
        let m=fromMaybe(?,mapping);
        ChannelMessage cm=ChannelMessage{id:key.target_port,body:tagged Tag_Data tuple3(tagged Tag_Scalar unpack(truncate(pack(sent))),?,?)};
        if(sent==32) cm.body=tagged Tag_EndToken;
        nodes[0].data.local_in[3].enq(HybridDataFlit{key:key,mode_epoch:0,sequence_number:zeroExtend(sent),
            allocation_epoch:m.allocation_epoch,vc:m.vc,private_mode:True,payload:pack(cm)});
        sent<=sent+1;
    endrule
    rule consume(received<33);
        let f=nodes[2].data.local_out[2].dataout; nodes[2].data.local_out[2].ack;
        if(f.key!=key || f.sequence_number!=zeroExtend(received)) begin $display("FAIL node ordered private route"); $finish(1); end
        ChannelMessage cm=unpack(f.payload);
        if(received==32) begin
            if(cm.body!=tagged Tag_EndToken) begin $display("FAIL node ordered end payload"); $finish(1); end
        end else if(cm.body matches tagged Tag_Data {.d,.a,.b}) begin
            if(d matches tagged Tag_Scalar .value) begin
                if(pack(value)!=truncate(pack(received))) begin $display("FAIL node scalar payload"); $finish(1); end
            end else begin $display("FAIL node non-scalar payload"); $finish(1); end
        end else begin $display("FAIL node early end payload"); $finish(1); end
        if(received==0) first<=cycle;
        if(received==32 && cycle-first!=32) begin $display("FAIL node throughput span=%0d",cycle-first); $finish(1); end
        received<=received+1;
    endrule
    mkAutoFSM(seq
        action
            $display("NODE_ROUTER_STORAGE directional=%0d local_injection=8",4*valueOf(HybridDirectionSlots));
            $display("FLIT_BITS payload=%0d baseline=%0d hybrid=%0d control=%0d",
                valueOf(SizeOf#(ChannelMessageBits)),valueOf(SizeOf#(VCDataFlit)),
                valueOf(SizeOf#(HybridDataFlit)),valueOf(SizeOf#(HybridControl)));
        endaction
        nodes[0].source_commands[3].enq(setup);
        action
            let c=nodes[0].source_events[3].first; nodes[0].source_events[3].deq;
            if(c.tag!=HCommit || c.key!=key) begin $display("FAIL node setup result"); $finish(1); end
            mapping<=tagged Valid c;
        endaction
        await(received==33);
        action let c=setup; c.tag=HCancel; nodes[0].source_commands[3].enq(c); endaction
        action
            let c=nodes[0].source_events[3].first; nodes[0].source_events[3].deq;
            if(c.tag!=HCancelAck) begin $display("FAIL node cleanup ack"); $finish(1); end
        endaction
        action $display("PASS hybrid node routed setup data cleanup"); $display("NODE turn private count=33 span=32"); $finish(0); endaction
    endseq);
endmodule
endpackage
