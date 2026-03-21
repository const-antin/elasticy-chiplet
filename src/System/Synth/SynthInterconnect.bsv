package SynthInterconnect;

import VCInterconnect::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkVCInterconnect_ModernHeteroSystem(VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS));
    let i <- mkVCInterconnect(valueOf(INTERCONNECT_CREDIT_SLOTS));
    return i;
endmodule

endpackage
