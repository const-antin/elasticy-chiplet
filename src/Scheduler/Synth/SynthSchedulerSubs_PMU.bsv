package SynthSchedulerSubs_PMU;

import BankedSchedulerStacks::*;
import ActivityTracker::*;
import AllocationTracker::*;
import AllocateFIFOs::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkBankedSchedulerStacks_PMU(BankedSchedulerStacks#(NUM_PMU));
    let m <- mkBankedSchedulerStacks; return m;
endmodule

(* synthesize *)
module mkActivityTracker_PMU(ActivityTracker#(NUM_PMU));
    let m <- mkActivityTracker; return m;
endmodule

(* synthesize *)
module mkAllocationTracker_PMU(AllocationTracker#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_PMU(AllocateFIFOs#(NUM_PMU, Tuple2#(ReconfigurablePMU_3META_COMPUTE_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

endpackage
