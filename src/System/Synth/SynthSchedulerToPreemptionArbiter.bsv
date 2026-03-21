package SynthSchedulerToPreemptionArbiter;

import Types::*;
import InterconnectTypes::*;
import FIFONto1::*;
import CommitToFIFO::*;
import SchedulerToPreemptionTypes::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkSchedulerToPreemptionArbiter(Commit_Nto1_IFC#(5, SchedulerToPreemption));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule

endpackage
