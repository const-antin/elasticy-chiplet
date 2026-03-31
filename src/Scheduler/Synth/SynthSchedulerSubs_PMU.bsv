package SynthSchedulerSubs_PMU;

import AllocationTracker::*;
import Types::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import SchedulerReadyFIFOs::*;

(* synthesize *)
module mkAllocationTracker_PMU(AllocationTracker#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkSchedulerReadyFIFOs_PMU(SchedulerReadyFIFOs#(NUM_PMU));
    let m <- mkSchedulerReadyFIFOs; return m;
endmodule

endpackage
