package SynthSchedulerSubs_IO;

import BankedSchedulerStacks::*;
import ActivityTracker::*;
import AllocationTracker::*;
import AllocateFIFOs::*;
import Configs::*;
import Reconfigurable_Any::*;
import Reconfigurable_IO_3META::*;
import Types::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkBankedSchedulerStacks_IO(BankedSchedulerStacks#(NUM_IO));
    let m <- mkBankedSchedulerStacks; return m;
endmodule

(* synthesize *)
module mkActivityTracker_IO(ActivityTracker#(NUM_IO));
    let m <- mkActivityTracker; return m;
endmodule

(* synthesize *)
module mkAllocationTracker_IO(AllocationTracker#(NUM_IO, MAX_STREAM_IDS_PER_TYPE));
    let m <- mkAllocationTracker; return m;
endmodule

(* synthesize *)
module mkAllocateFIFOs_IO(AllocateFIFOs#(NUM_IO, Tuple2#(ReconfigurableIO_3META_Config, Bit#(NUM_PORTS))));
    let m <- mkAllocateFIFOs; return m;
endmodule

endpackage
