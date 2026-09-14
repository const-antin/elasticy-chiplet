package SynthInterconnect;

import VCInterconnect::*;
import InterconnectTypes::*;
import Parameters::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkVCInterconnect_ModernHeteroSystem#(UInt#(32) x_off, UInt#(32) y_off)(VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS));
    // Reset coordinates remain static constructor parameters. The returned
    // set_location method performs the optional one-time runtime relocation.
    let i <- mkVCInterconnect(valueOf(INTERCONNECT_CREDIT_SLOTS), x_off, y_off);
    return i;
endmodule

endpackage
