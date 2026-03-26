package SynthSchedulerSubs_GRID;

import BankedSchedulerStacks::*;
import ActivityTracker::*;
import AllocationTracker::*;
import AllocateFIFOs::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_META_CHAIN_3::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkBankedSchedulerStacks_GRID(BankedSchedulerStacks#(NUM_CU));
    let m <- mkBankedSchedulerStacks; return m;
endmodule

(* synthesize *)
module mkActivityTracker_GRID(ActivityTracker#(NUM_CU));
    let m <- mkActivityTracker; return m;
endmodule

(* synthesize *)
module mkAllocationTracker_GRID(AllocationTracker#(NUM_CU, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_CU(AllocateFIFOs#(NUM_CU, Tuple2#(ReconfigurableCOMPUTE_DIRECT_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_MU(AllocateFIFOs#(NUM_MU, Tuple2#(ReconfigurableMETA_CHAIN_3_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_MMU(AllocateFIFOs#(NUM_MMU, Tuple2#(ReconfigurableMATMUL_0PRE_0POST_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

endpackage
