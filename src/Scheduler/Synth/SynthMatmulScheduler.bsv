package SynthMatmulScheduler;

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
module mkMatmulScheduler(Scheduler#(NUM_MMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let s <- mkScheduler(
        mmuCoordVec,
        ComputeType_MMU,
        mkBankedSchedulerStacks_GRID, mkActivityTracker_GRID, mkAllocationTracker_GRID,
        mkAllocateFIFOs_MMU
    );
    return s;
endmodule

endpackage
