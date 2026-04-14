package SynthVCInterconnectNode;

// Four standalone synthesis wrappers for the individual pieces of
// the VC interconnect mesh.  Compose area estimates as needed:
//   VC node  = data router + credit router + 4×input unit + 4×output unit
//   Neighbor node = data router + neighbor input + neighbor output  (no credits)

import FIFOF::*;
import Vector::*;
import SpecialFIFOs::*;
import GetPut::*;
import InterconnectTypes::*;
import Types::*;
import CommitIfc::*;
import Parameters::*;
import VCInterconnect::*;
import Interconnect::*;
import NeighborInterconnect::*;

// ============================================================
// 1. VC Input Unit
// ============================================================
(* synthesize *)
module mkSynthVCInputUnit(VCInputUnitIfc);
    let u <- mkVCInputUnit(1, 1, 1, 0, 0);
    return u;
endmodule

// ============================================================
// 2. VC Output Unit
// ============================================================
(* synthesize *)
module mkSynthVCOutputUnit(VCOutputUnitIfc);
    let u <- mkVCOutputUnit(1, 1, 1, 0, 0);
    return u;
endmodule

// ============================================================
// 3. VC Data Router (ChannelMessage)
//    Already (* synthesize *) in VCInterconnect.bsv, but this
//    gives a parameter-free top module for standalone synthesis.
// ============================================================
(* synthesize *)
module mkSynthVCDataRouter(VCRouterIfc#(ChannelMessageBits, 4));
    let r <- mkVCChannelMessageRouter(1, 1);
    return r;
endmodule

// ============================================================
// 4. VC Credit Router
//    Already (* synthesize *) in VCInterconnect.bsv; same idea.
// ============================================================
(* synthesize *)
module mkSynthVCCreditRouter(VCRouterIfc#(Credit, 4));
    let r <- mkVCCreditRouter(1, 1);
    return r;
endmodule

// ============================================================
// 5. Neighbor Input Unit (no credits)
// ============================================================
(* synthesize *)
module mkSynthNeighborInput(NeighborInputIfc);
    let u <- mkNeighborInput(1, 1);
    return u;
endmodule

// ============================================================
// 6. Neighbor Output Unit (no credits)
// ============================================================
(* synthesize *)
module mkSynthNeighborOutput(NeighborOutputIfc);
    let u <- mkNeighborOutput(1, 1);
    return u;
endmodule

// ============================================================
// 7. Original (non-VC) Data Router
//    Already (* synthesize *) in Interconnect.bsv; param-free wrapper.
// ============================================================
(* synthesize *)
module mkSynthDataRouter(Router#(ChannelMessageBits));
    let r <- mkChannelMessageRouter(1, 1);
    return r;
endmodule

endpackage
