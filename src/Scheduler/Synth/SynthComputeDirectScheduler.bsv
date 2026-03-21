package SynthComputeDirectScheduler;

import Scheduler::*;
import Configs::*;
import Reconfigurable_Any::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import SchedulerImport::*;
import SynthSchedulerSubs_GRID::*;

(* synthesize *)
module mkComputeDirectScheduler(Scheduler#(NUM_CU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let s <- mkScheduler(
        cuCoordVec,
        ComputeType_CU,
        mkBankedSchedulerStacks_GRID, mkActivityTracker_GRID, mkAllocationTracker_GRID,
        mkAllocateFIFOs_CU
    );
    return s;
endmodule

endpackage
