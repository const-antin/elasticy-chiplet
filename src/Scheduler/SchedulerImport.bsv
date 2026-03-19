package SchedulerImport;

import Scheduler::*;
import Configs::*;
import Reconfigurable_Any::*;
import Types::*;
import Parameters::*;
import Vector::*;
import BuildVector::*;

// IO: 6 units at (1,0),(3,0),(0,1),(0,3),(1,5),(3,5)
(* synthesize *)
module mkIOScheduler(Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let s <- mkScheduler(
        vec(tuple2(1,0), tuple2(3,0), tuple2(0,1),
            tuple2(0,3), tuple2(1,5), tuple2(3,5)),
        ComputeType_IO
    );
    return s;
endmodule

// CU: 4 units at (2,2),(4,2),(2,4),(4,4)
(* synthesize *)
module mkComputeDirectScheduler(Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let s <- mkScheduler(
        vec(tuple2(2,2), tuple2(4,2), tuple2(2,4), tuple2(4,4)),
        ComputeType_CU
    );
    return s;
endmodule

// MU: 4 units at (1,2),(3,2),(1,4),(3,4)
(* synthesize *)
module mkMetaScheduler(Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config));
    let s <- mkScheduler(
        vec(tuple2(1,2), tuple2(3,2), tuple2(1,4), tuple2(3,4)),
        ComputeType_MU
    );
    return s;
endmodule

// MMU: 4 units at (1,1),(3,1),(1,3),(3,3)
(* synthesize *)
module mkMatmulScheduler(Scheduler#(4, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let s <- mkScheduler(
        vec(tuple2(1,1), tuple2(3,1), tuple2(1,3), tuple2(3,3)),
        ComputeType_MMU
    );
    return s;
endmodule

// PMU: 6 units at (2,1),(4,1),(2,3),(4,3),(2,5),(4,5)
(* synthesize *)
module mkPMUScheduler(Scheduler#(6, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let s <- mkScheduler(
        vec(tuple2(2,1), tuple2(4,1), tuple2(2,3),
            tuple2(4,3), tuple2(2,5), tuple2(4,5)),
        ComputeType_PMU
    );
    return s;
endmodule

endpackage
