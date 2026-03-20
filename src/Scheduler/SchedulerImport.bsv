package SchedulerImport;

import Scheduler::*;
import Configs::*;
import Reconfigurable_Any::*;
import Types::*;
import Parameters::*;
import Vector::*;
import BuildVector::*;

// IO: 12 units
//   top:    (1,0),(3,0),(5,0),(7,0)
//   left:   (0,1),(0,3),(0,5),(0,7)
//   bottom: (1,9),(3,9),(5,9),(7,9)
(* synthesize *)
module mkIOScheduler(Scheduler#(12, MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let s <- mkScheduler(
        vec(tuple2(1,0), tuple2(3,0), tuple2(5,0), tuple2(7,0),
            tuple2(0,1), tuple2(0,3), tuple2(0,5), tuple2(0,7),
            tuple2(1,9), tuple2(3,9), tuple2(5,9), tuple2(7,9)),
        ComputeType_IO
    );
    return s;
endmodule

// CU: 16 units at even-col, even-row in center
//   (2,2),(4,2),(6,2),(8,2),(2,4),(4,4),(6,4),(8,4),
//   (2,6),(4,6),(6,6),(8,6),(2,8),(4,8),(6,8),(8,8)
(* synthesize *)
module mkComputeDirectScheduler(Scheduler#(16, MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let s <- mkScheduler(
        vec(tuple2(2,2), tuple2(4,2), tuple2(6,2), tuple2(8,2),
            tuple2(2,4), tuple2(4,4), tuple2(6,4), tuple2(8,4),
            tuple2(2,6), tuple2(4,6), tuple2(6,6), tuple2(8,6),
            tuple2(2,8), tuple2(4,8), tuple2(6,8), tuple2(8,8)),
        ComputeType_CU
    );
    return s;
endmodule

// MU: 16 units at odd-col, even-row in center
//   (1,2),(3,2),(5,2),(7,2),(1,4),(3,4),(5,4),(7,4),
//   (1,6),(3,6),(5,6),(7,6),(1,8),(3,8),(5,8),(7,8)
(* synthesize *)
module mkMetaScheduler(Scheduler#(16, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMETA_CHAIN_3_Config));
    let s <- mkScheduler(
        vec(tuple2(1,2), tuple2(3,2), tuple2(5,2), tuple2(7,2),
            tuple2(1,4), tuple2(3,4), tuple2(5,4), tuple2(7,4),
            tuple2(1,6), tuple2(3,6), tuple2(5,6), tuple2(7,6),
            tuple2(1,8), tuple2(3,8), tuple2(5,8), tuple2(7,8)),
        ComputeType_MU
    );
    return s;
endmodule

// MMU: 16 units at odd-col, odd-row in center
//   (1,1),(3,1),(5,1),(7,1),(1,3),(3,3),(5,3),(7,3),
//   (1,5),(3,5),(5,5),(7,5),(1,7),(3,7),(5,7),(7,7)
(* synthesize *)
module mkMatmulScheduler(Scheduler#(16, MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let s <- mkScheduler(
        vec(tuple2(1,1), tuple2(3,1), tuple2(5,1), tuple2(7,1),
            tuple2(1,3), tuple2(3,3), tuple2(5,3), tuple2(7,3),
            tuple2(1,5), tuple2(3,5), tuple2(5,5), tuple2(7,5),
            tuple2(1,7), tuple2(3,7), tuple2(5,7), tuple2(7,7)),
        ComputeType_MMU
    );
    return s;
endmodule

// PMU: 20 units at even-col, odd-row in center + even-col at y=9
//   (2,1),(4,1),(6,1),(8,1),(2,3),(4,3),(6,3),(8,3),
//   (2,5),(4,5),(6,5),(8,5),(2,7),(4,7),(6,7),(8,7),
//   (2,9),(4,9),(6,9),(8,9)
(* synthesize *)
module mkPMUScheduler(Scheduler#(20, MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let s <- mkScheduler(
        vec(tuple2(2,1), tuple2(4,1), tuple2(6,1), tuple2(8,1),
            tuple2(2,3), tuple2(4,3), tuple2(6,3), tuple2(8,3),
            tuple2(2,5), tuple2(4,5), tuple2(6,5), tuple2(8,5),
            tuple2(2,7), tuple2(4,7), tuple2(6,7), tuple2(8,7),
            tuple2(2,9), tuple2(4,9), tuple2(6,9), tuple2(8,9)),
        ComputeType_PMU
    );
    return s;
endmodule

endpackage
