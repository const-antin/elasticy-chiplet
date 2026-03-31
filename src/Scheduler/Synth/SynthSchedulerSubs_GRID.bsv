package SynthSchedulerSubs_GRID;

import AllocationTracker::*;
import Types::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import SchedulerReadyFIFOs::*;

(* synthesize *)
module mkAllocationTracker_GRID(AllocationTracker#(NUM_CU, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkSchedulerReadyFIFOs_CU(SchedulerReadyFIFOs#(NUM_CU));
    let m <- mkSchedulerReadyFIFOs; return m;
endmodule

(* synthesize *)
module mkSchedulerReadyFIFOs_MU(SchedulerReadyFIFOs#(NUM_MU));
    let m <- mkSchedulerReadyFIFOs; return m;
endmodule

(* synthesize *)
module mkSchedulerReadyFIFOs_MMU(SchedulerReadyFIFOs#(NUM_MMU));
    let m <- mkSchedulerReadyFIFOs; return m;
endmodule

endpackage
