package SchedulerImport;

import Scheduler::*;
import BankedSchedulerStacks::*;
import ActivityTracker::*;
import AllocationTracker::*;
import AllocateFIFOs::*;
import Configs::*;
import Reconfigurable_Any::*;
import Types::*;
import Parameters::*;
import Vector::*;
import BuildVector::*;
import FIFOF::*;

// ================================================================
// Concrete (* synthesize *) wrappers for sub-modules.
// These are the ONLY place where resource counts are hardcoded.
// To add a new resource count, add one-liner wrappers here.
// ================================================================

// --- 12 resources (IO) ---
(* synthesize *)
module mkBankedSchedulerStacks_12(BankedSchedulerStacks#(12));
    let m <- mkBankedSchedulerStacks; return m;
endmodule

(* synthesize *)
module mkActivityTracker_12(ActivityTracker#(12));
    let m <- mkActivityTracker; return m;
endmodule

(* synthesize *)
module mkAllocationTracker_12(AllocationTracker#(12, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_IO_12(AllocateFIFOs#(12, Tuple2#(ReconfigurableIO_3META_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

// --- 16 resources (CU, MU, MMU) ---
(* synthesize *)
module mkBankedSchedulerStacks_16(BankedSchedulerStacks#(16));
    let m <- mkBankedSchedulerStacks; return m;
endmodule

(* synthesize *)
module mkActivityTracker_16(ActivityTracker#(16));
    let m <- mkActivityTracker; return m;
endmodule

(* synthesize *)
module mkAllocationTracker_16(AllocationTracker#(16, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_CU_16(AllocateFIFOs#(16, Tuple2#(ReconfigurableCOMPUTE_DIRECT_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_MU_16(AllocateFIFOs#(16, Tuple2#(ReconfigurableMETA_CHAIN_3_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_MMU_16(AllocateFIFOs#(16, Tuple2#(ReconfigurableMATMUL_0PRE_0POST_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

// --- 20 resources (PMU) ---
(* synthesize *)
module mkBankedSchedulerStacks_20(BankedSchedulerStacks#(20));
    let m <- mkBankedSchedulerStacks; return m;
endmodule

(* synthesize *)
module mkActivityTracker_20(ActivityTracker#(20));
    let m <- mkActivityTracker; return m;
endmodule

(* synthesize *)
module mkAllocationTracker_20(AllocationTracker#(20, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_PMU_20(AllocateFIFOs#(20, Tuple2#(ReconfigurablePMU_3META_COMPUTE_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

// ================================================================
// Scheduler instantiations
// ================================================================

// IO: 12 units
(* synthesize *)
module mkIOScheduler(Scheduler#(12, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let s <- mkScheduler(
        vec(tuple2(1,0), tuple2(3,0), tuple2(5,0), tuple2(7,0),
            tuple2(0,1), tuple2(0,3), tuple2(0,5), tuple2(0,7),
            tuple2(1,9), tuple2(3,9), tuple2(5,9), tuple2(7,9)),
        ComputeType_IO,
        mkBankedSchedulerStacks_12, mkActivityTracker_12, mkAllocationTracker_12,
        mkAllocateFIFOs_IO_12
    );
    return s;
endmodule

// CU: 16 units
(* synthesize *)
module mkComputeDirectScheduler(Scheduler#(16, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let s <- mkScheduler(
        vec(tuple2(2,2), tuple2(4,2), tuple2(6,2), tuple2(8,2),
            tuple2(2,4), tuple2(4,4), tuple2(6,4), tuple2(8,4),
            tuple2(2,6), tuple2(4,6), tuple2(6,6), tuple2(8,6),
            tuple2(2,8), tuple2(4,8), tuple2(6,8), tuple2(8,8)),
        ComputeType_CU,
        mkBankedSchedulerStacks_16, mkActivityTracker_16, mkAllocationTracker_16,
        mkAllocateFIFOs_CU_16
    );
    return s;
endmodule

// MU: 16 units
(* synthesize *)
module mkMetaScheduler(Scheduler#(16, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config));
    let s <- mkScheduler(
        vec(tuple2(1,2), tuple2(3,2), tuple2(5,2), tuple2(7,2),
            tuple2(1,4), tuple2(3,4), tuple2(5,4), tuple2(7,4),
            tuple2(1,6), tuple2(3,6), tuple2(5,6), tuple2(7,6),
            tuple2(1,8), tuple2(3,8), tuple2(5,8), tuple2(7,8)),
        ComputeType_MU,
        mkBankedSchedulerStacks_16, mkActivityTracker_16, mkAllocationTracker_16,
        mkAllocateFIFOs_MU_16
    );
    return s;
endmodule

// MMU: 16 units
(* synthesize *)
module mkMatmulScheduler(Scheduler#(16, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let s <- mkScheduler(
        vec(tuple2(1,1), tuple2(3,1), tuple2(5,1), tuple2(7,1),
            tuple2(1,3), tuple2(3,3), tuple2(5,3), tuple2(7,3),
            tuple2(1,5), tuple2(3,5), tuple2(5,5), tuple2(7,5),
            tuple2(1,7), tuple2(3,7), tuple2(5,7), tuple2(7,7)),
        ComputeType_MMU,
        mkBankedSchedulerStacks_16, mkActivityTracker_16, mkAllocationTracker_16,
        mkAllocateFIFOs_MMU_16
    );
    return s;
endmodule

// PMU: 20 units
(* synthesize *)
module mkPMUScheduler(Scheduler#(20, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let s <- mkScheduler(
        vec(tuple2(2,1), tuple2(4,1), tuple2(6,1), tuple2(8,1),
            tuple2(2,3), tuple2(4,3), tuple2(6,3), tuple2(8,3),
            tuple2(2,5), tuple2(4,5), tuple2(6,5), tuple2(8,5),
            tuple2(2,7), tuple2(4,7), tuple2(6,7), tuple2(8,7),
            tuple2(2,9), tuple2(4,9), tuple2(6,9), tuple2(8,9)),
        ComputeType_PMU,
        mkBankedSchedulerStacks_20, mkActivityTracker_20, mkAllocationTracker_20,
        mkAllocateFIFOs_PMU_20
    );
    return s;
endmodule

endpackage
