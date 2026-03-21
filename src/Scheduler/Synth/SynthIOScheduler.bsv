package SynthIOScheduler;

import Scheduler::*;
import Configs::*;
import Reconfigurable_Any::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import SchedulerImport::*;
import SynthSchedulerSubs_IO::*;

(* synthesize *)
module mkIOScheduler(Scheduler#(NUM_IO, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let s <- mkScheduler(
        ioCoordVec,
        ComputeType_IO,
        mkBankedSchedulerStacks_IO, mkActivityTracker_IO, mkAllocationTracker_IO,
        mkAllocateFIFOs_IO
    );
    return s;
endmodule

endpackage
