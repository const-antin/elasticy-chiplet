package TopKMultihotSynthesis;
import ALU::*;
import UnaryMap::*;
(* synthesize *)
module mkTopKMultihotSynthesis(UnaryMap_IFC);
    let alu <- mkALU;
    let unary <- mkUnaryMap(alu.compute_unary, 0);
    return unary;
endmodule
endpackage
