package SynthSchedulerSubs_GRID;

import AllocationTracker::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Types::*;
import InterconnectTypes::*;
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
