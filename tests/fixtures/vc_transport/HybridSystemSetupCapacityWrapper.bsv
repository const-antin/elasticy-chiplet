package HybridSystemSetupCapacityWrapper;
import Parameters::*;
import HybridVCSetup::*;
import HybridSystemFabric::*;

(* synthesize *)
module mkHybridSystemSetupCapacityWrapper(HybridSetupNode#(HybridSystemSourceSlots));
    let node <- mkHybridSystemSetup(Location {x: 0, y: 0});
    return node;
endmodule
endpackage
