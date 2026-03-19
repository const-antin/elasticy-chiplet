package SchedulerStack;

import Types::*;
import Parameters::*;
import Stack::*;

typedef Tuple4#(GlobalPortID, Bool, Maybe#(Location), UInt#(16)) SchedulerStackEntry;

(* synthesize *)
module mkSchedulerStack(Stack#(MAX_STREAM_IDS_PER_TYPE, SchedulerStackEntry));
    let _m <- mkStack(valueOf(MAX_STREAM_IDS_PER_TYPE));
    return _m;
endmodule

endpackage
