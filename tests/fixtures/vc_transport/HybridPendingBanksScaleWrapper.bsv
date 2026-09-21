package HybridPendingBanksScaleWrapper;
import HybridVCSetupPending::*;

`ifdef PENDING_BANKS_384
typedef 384 PendingBanksScaleCapacity;
`else
typedef 128 PendingBanksScaleCapacity;
`endif

// Runtime input/output methods force a real exposed-interface synthesis.
(* synthesize *)
module mkHybridPendingBanksScaleWrapper(HybridSetupPending#(PendingBanksScaleCapacity));
    let queue <- mkHybridSetupPending;
    return queue;
endmodule
endpackage
