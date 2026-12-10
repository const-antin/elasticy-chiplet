package HybridVCSetupPending;
import HybridVCTypes::*;
import HybridVCProtocol::*;
import HybridVCAllocation::*;

interface HybridSetupPending#(numeric type capacity);
    method Bool can_enq(HybridSourceID source);
    method Action enq(HybridPending request);
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available);
    method Bit#(HybridMeshPorts) armed_directions;
    method Action arm(HybridSourceID source, HybridAttempt setup_id);
    method Action remove(HybridSourceID source, HybridAttempt setup_id);
    method Action cancel(HybridSourceID source, HybridAttempt setup_id);
endinterface

// A single compact local pool replaces topology-sized banks of wide records.
module mkHybridSetupPending(HybridSetupPending#(capacity))
    provisos (Add#(1, spare, capacity));
    HybridPendingQueue#(capacity) queue <- mkHybridPendingQueue;
    method Bool can_enq(HybridSourceID source) = queue.can_enq(source);
    method Bit#(HybridMeshPorts) armed_directions = queue.armed_directions;
    method Action enq(HybridPending request) = queue.enq(request);
    method Maybe#(HybridPending) eligible(Bit#(HybridMeshPorts) available) = queue.eligible(available);
    method Action arm(HybridSourceID source, HybridAttempt setup_id) = queue.arm(source, setup_id);
    method Action remove(HybridSourceID source, HybridAttempt setup_id) = queue.remove(source, setup_id);
    method Action cancel(HybridSourceID source, HybridAttempt setup_id) = queue.cancel(source, setup_id);
endmodule
endpackage
