package HybridSetupCapacityWrapper;
import Parameters::*;
import HybridVCSetup::*;
import HybridVCSetupPending::*;
import HybridPendingBanksScaleWrapper::*;

(* synthesize *)
module mkHybridSetupCapacityWrapper(HybridSetupNode#(384));
    HybridSetupPending#(384) pending <- mkHybridPendingBanksScaleWrapper;
    let node <- mkHybridSetupNodeWithPending(Location {x: 0, y: 0}, pending);
    return node;
endmodule
endpackage
