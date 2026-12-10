package SynthUnblockArbiter;

import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import FIFONto1::*;
import CommitToFIFO::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkUnblockArbiter_IO(Commit_Nto1_IFC#(TMul#(NUM_IO, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF; return m;
endmodule

(* synthesize *)
module mkUnblockArbiter_CU(Commit_Nto1_IFC#(TMul#(NUM_CU, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF; return m;
endmodule

(* synthesize *)
module mkUnblockArbiter_MU(Commit_Nto1_IFC#(TMul#(NUM_MU, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF; return m;
endmodule

(* synthesize *)
module mkUnblockArbiter_MMU(Commit_Nto1_IFC#(TMul#(NUM_MMU, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF; return m;
endmodule

(* synthesize *)
module mkUnblockArbiter_PMU(Commit_Nto1_IFC#(TMul#(NUM_PMU, NUM_PORTS), StreamID));
    let m <- mkCommit_Nto1_CommitToFIFOF; return m;
endmodule

(* synthesize *)
module mkUnblockArbiter_Top(FIFO_Nto1_IFC#(5, StreamID));
    let m <- mkFIFO_Nto1; return m;
endmodule

endpackage
