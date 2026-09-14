package SchedulerImport;

import Types::*;
import Parameters::*;
import Scheduler::*;
import Reconfigurable_Any::*;

(* synthesize *)
module mkIOScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableIO_3META_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkCUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableCOMPUTE_DIRECT_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkMMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurableMATMUL_0PRE_0POST_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

(* synthesize *)
module mkPMUScheduler#(Location location)(Scheduler#(MAX_STREAM_IDS_PER_TYPE, ReconfigurablePMU_3META_COMPUTE_Config));
    let sc <- mkSchedulerCore(location);
    return sc;
endmodule

endpackage
