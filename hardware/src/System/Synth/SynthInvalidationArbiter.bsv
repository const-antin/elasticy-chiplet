package SynthInvalidationArbiter;

import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import FIFONto1::*;
import CommitToFIFO::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkInvalidationArbiter(Commit_Nto1_IFC#(5, GlobalPortID));
    let m <- mkCommit_Nto1_CommitToFIFOF;
    return m;
endmodule

endpackage
