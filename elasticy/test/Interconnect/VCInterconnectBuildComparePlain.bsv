// Plain 4x4 interconnect (monolithic) - no tile code.
// Use: make lightning TOPFILE=test/Interconnect/VCInterconnectBuildComparePlain.bsv TOPMODULE=mkVCIC_Plain_4x4 b_compile

import VCInterconnect::*;
import InterconnectTypes::*;

(* synthesize *)
module mkVCIC_Plain_4x4(VCInterconnectIfc#(4, 4, 4));
    let ic <- mkVCInterconnect(14, 0, 0);
    return ic;
endmodule
