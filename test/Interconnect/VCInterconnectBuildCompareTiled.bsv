// Tiled 4x4 interconnect (four 2x2 tiles) - pulls in VCInterconnectTiled.
// Use: make lightning TOPFILE=test/Interconnect/VCInterconnectBuildCompareTiled.bsv TOPMODULE=mkVCIC_Tiled_4x4 b_compile

import VCInterconnect::*;
import VCInterconnectTiled::*;
import InterconnectTypes::*;

(* synthesize *)
module mkVCIC_Tiled_4x4(VCInterconnectIfc#(4, 4, 4));
    let ic <- mkTiledVCInterconnect2x2(14);
    return ic;
endmodule
