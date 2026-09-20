package HybridPendingScaleWrapper;
import HybridVCAllocation::*;

`ifdef PENDING_CAPACITY_16
typedef 16 PendingProbeCapacity;
`elsif PENDING_CAPACITY_128
typedef 128 PendingProbeCapacity;
`elsif PENDING_CAPACITY_320
typedef 320 PendingProbeCapacity;
`else
typedef 16 PendingProbeCapacity;
`endif

// Runtime method inputs/outputs prevent the selector from constant-folding.
(* synthesize *)
module mkHybridPendingScaleWrapper(HybridPendingQueue#(PendingProbeCapacity));
    let queue <- mkHybridPendingQueue;
    return queue;
endmodule
endpackage
