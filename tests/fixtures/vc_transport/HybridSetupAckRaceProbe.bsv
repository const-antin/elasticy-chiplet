package HybridSetupAckRaceProbe;
import Vector::*;
import FIFOF::*;
import StmtFSM::*;
import CommitIfc::*;
import Types::*;
import Parameters::*;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCSetup::*;

function HybridControl req(Integer sx, Integer tx, HybridControlTag tag);
    return HybridControl {tag:tag,key:HybridConnectionKey {
        source:Location{x:fromInteger(sx),y:0},source_port:0,
        target:Location{x:fromInteger(tx),y:0},
        target_port:GlobalPortID{sid:unpack(1),pid:0},generation:1},
        setup_id:1,mode_epoch:0,count:0,age:1,allocation_epoch:7,vc:2,
        target:Location{x:1,y:0},waiter:Location{x:fromInteger(sx),y:0},
        request_ctr:0,private_possible:False,upgrade:False,reverse_path:False};
endfunction

(* synthesize *)
module mkAckRaceSetup(HybridSetupNode#(8));
    let node <- mkHybridSetupNode(Location{x:1,y:0});
    return node;
endmodule

// Hold a committed reverse continuation behind a full output, then arrange
// for its departure to coincide with a forward cleanup ACK. A later commit
// must still install its own binding, and the cleanup must be ACKed once.
// Before the fix this reports ACK_UNBIND twice (cycles 38 and 40).
module mkHybridSetupAckRaceProbe(Empty);
    HybridSetupNode#(8) node <- mkAckRaceSetup;
    Reg#(UInt#(32)) cycle <- mkReg(0);
    Reg#(Bool) hold_reverse <- mkReg(False);
    Reg#(Bool) release_reverse <- mkReg(False);
    Reg#(Bit#(4)) bound <- mkReg(0);
    Reg#(Bit#(4)) returned <- mkReg(0);
    Reg#(UInt#(8)) unbound <- mkReg(0);
    rule tick;
        cycle<=cycle+1;
        if(cycle==300) begin $display("FAIL setup ACK overlap timeout"); $finish(1); end
    endrule
    rule drain_forward; node.network_out[0].deq; endrule
    rule acknowledge (isValid(node.binding_update.dataout.binding) ||
                      (release_reverse && node.network_out[1].notFull));
        let b=node.binding_update.dataout;
        if(b.binding matches tagged Valid .binding) begin
            UInt#(2) index=truncate(binding.owner.source.x);
            Bit#(4) bitmask=1<<index;
            if((bound & bitmask)!=0) begin $display("FAIL duplicate binding"); $finish(1); end
            bound<=bound|bitmask;
            $display("ACK_BIND cycle=%0d source=%0d",cycle,binding.owner.source.x);
        end else begin
            unbound<=unbound+1;
            $display("ACK_UNBIND cycle=%0d count=%0d",cycle,unbound+1);
            if(unbound!=0) begin $display("FAIL duplicate cleanup acknowledgment during reverse completion"); $finish(1); end
        end
        node.binding_update.ack;
    endrule
    rule receive_reverse (!hold_reverse || release_reverse);
        let c=node.network_out[1].first;
        if(c.tag==HCommit) begin
            UInt#(2) index=truncate(c.key.source.x);
            Bit#(4) bitmask=1<<index;
            if((bound & bitmask)==0 || (returned & bitmask)!=0) begin
                $display("FAIL commit without unique binding ACK source=%0d",c.key.source.x); $finish(1);
            end
            returned<=returned|bitmask;
        end
        node.network_out[1].deq;
    endrule
    mkAutoFSM(seq
        node.network_in[0].enq(req(0,2,HSetup));
        delay(5);
        node.network_in[1].enq(req(0,2,HCommit));
        await(returned[0]==1);
        hold_reverse<=True;
        node.network_out[1].enq(req(0,2,HCancelAck));
        node.network_out[1].enq(req(0,2,HCancelAck));
        node.network_in[0].enq(req(2,0,HSetup));
        node.network_in[0].enq(req(3,0,HSetup));
        delay(5);
        node.network_in[1].enq(req(2,0,HCommit));
        await(bound[2]==1);
        node.network_in[0].enq(req(0,2,HCancel));
        delay(8);
        release_reverse<=True;
        delay(8);
        node.network_in[1].enq(req(3,0,HCommit));
        await(returned[3]==1);
        action
            if(unbound!=1 || bound!=13 || returned!=13) begin $display("FAIL missing acknowledgments"); $finish(1); end
            $display("PASS hybrid setup overlapping cleanup and reverse completion");
            $finish(0);
        endaction
    endseq);
endmodule
endpackage
