package SynthPMUScheduler;

import Scheduler::*;
import Configs::*;
import Reconfigurable_Any::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import SchedulerImport::*;
import SynthSchedulerSubs_PMU::*;

(* synthesize *)
module mkPMUScheduler(Scheduler#(NUM_PMU, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let s <- mkScheduler(
        pmuCoordVec,
        ComputeType_PMU,
        mkBankedSchedulerStacks_PMU, mkActivityTracker_PMU, mkAllocationTracker_PMU,
        mkAllocateFIFOs_PMU
    );
    return s;
endmodule

endpackage
