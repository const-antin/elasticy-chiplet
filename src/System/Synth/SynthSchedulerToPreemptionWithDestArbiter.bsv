package SynthSchedulerToPreemptionWithDestArbiter;

import Types::*;
import InterconnectTypes::*;
import FIFONto1::*;
import CommitToFIFO::*;
import SchedulerToPreemptionTypes::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkSchedulerToPreemptionWithDestArbiter(Commit_Nto1_IFC#(5, SchedulerToPreemptionWithDest));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule

endpackage
