package SynthSchedulerSubs_IO;

import AllocationTracker::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_IO_3META::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;
import SchedulerReadyFIFOs::*;

(* synthesize *)
module mkAllocationTracker_IO(AllocationTracker#(NUM_IO, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkSchedulerReadyFIFOs_IO(SchedulerReadyFIFOs#(NUM_IO));
    let m <- mkSchedulerReadyFIFOs; return m;
endmodule

endpackage
