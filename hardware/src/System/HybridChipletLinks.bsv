package HybridChipletLinks;
import Vector::*;
import FIFOF::*;
import GetPut::*;
import CommitIfc::*;
import HybridVCMesh::*;
import HybridVCBoundary::*;
import ChipletBandwidth::*;

// Each class retains independent queue readiness, including replies and release.
// Control has no payload staging and spends no data bandwidth budget.
module mkHybridControlLane#(HybridMeshEdge source, HybridMeshEdge receiver)(Empty);
    rule permissions;
        Bit#(3) ready = 0;
        for(Integer c=0; c<3; c=c+1) ready[c] = pack(receiver.control_in[c].notFull);
        source.control_permissions.put(ready);
    endrule
    for(Integer c=0; c<3; c=c+1) begin
        rule transfer;
            receiver.control_in[c].enq(source.control_out[c].dataout);
            source.control_out[c].ack;
        endrule
    end
endmodule

module mkHybridUnlimitedLane#(HybridMeshEdge source, HybridMeshEdge receiver)(Empty);
    let link <- mkHybridBoundaryLink(source.data_out, receiver.data_in);
    rule permissions;
        source.data_permissions.put(link.ready);
        link.bandwidth_permission(True);
    endrule
    mkHybridControlLane(source, receiver);
endmodule

module mkHybridBudgetedLane#(HybridMeshEdge source, HybridMeshEdge receiver,
    ChipletBandwidthPort egress, ChipletBandwidthPort ingress)(Empty);
    let link <- mkHybridBoundaryLink(source.data_out, receiver.data_in);
    rule permissions;
        source.data_permissions.put(link.ready);
        link.bandwidth_permission(egress.available && ingress.available);
    endrule
    rule request(link.wants_bandwidth);
        egress.request;
        ingress.request;
    endrule
    rule debit(link.transferred);
        egress.take;
        ingress.take;
    endrule
    mkHybridControlLane(source, receiver);
endmodule
endpackage
