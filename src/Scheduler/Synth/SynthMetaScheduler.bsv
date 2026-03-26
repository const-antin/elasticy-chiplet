package SynthMetaScheduler;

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
module mkMetaScheduler(Scheduler#(NUM_MU, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config));
    let s <- mkScheduler(
        muCoordVec,
        ComputeType_MU,
        mkBankedSchedulerStacks_GRID, mkActivityTracker_GRID, mkAllocationTracker_GRID,
        mkAllocateFIFOs_MU
    );
    return s;
endmodule

endpackage
