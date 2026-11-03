package SchedulerImport;

import Types::*;
import Vector::*;
import Parameters::*;
import Scheduler::*;
import Reconfigurable_Any::*;

(* synthesize *)
module mkIOScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkIOPMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_PMU_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkCUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkMMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_2BUF_1BUF_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkPMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

`ifdef HYBRID_HIERARCHICAL
(* synthesize *)
module mkCOMMScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMM_Config));
    Vector#(COMM_PORTS,Bool) shape=replicate(False);
    let sc <- mkSchedulerCoreForPorts(location,shape);
    return sc;
endmodule
`endif
endpackage
