package FixedSynthWrappers;

import Types::*;
import Parameters::*;
import Interconnect::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import FIFONto1::*;
import SerDesInstruction::*;
import Reconfigurable_Any::*;
import Reconfigurable_META_CHAIN_3::*;

(* synthesize *)
module mkInterconnect_3x3_5(InterconnectIfc#(3, 3));
    let ic <- mkInterconnect(5);
    return ic;
endmodule

(* synthesize *)
module mkInterconnect_5x4_5(InterconnectIfc#(5, 4));
    let ic <- mkInterconnect(5);
    return ic;
endmodule

// (* synthesize *)
// module mkReconfigurableCOMPUTE_DIRECT_synth(ReconfigurableCOMPUTE_DIRECT);
//     let g <- mkReconfigurableCOMPUTE_DIRECT;
//     return g;
// endmodule
// 
(* synthesize *)
module mkReconfigurableMETA_CHAIN_3_synth(ReconfigurableMETA_CHAIN_3);
    let g <- mkReconfigurableMETA_CHAIN_3;
    return g;
endmodule

(* synthesize *)
module mkFIFONto1_2_GlobalPortID(FIFONto1_IFC#(2, GlobalPortID));
    let f <- mkFIFONto1;
    return f;
endmodule

(* synthesize *)
module mkFIFONto1_6_GlobalPortID(FIFONto1_IFC#(6, GlobalPortID));
    let f <- mkFIFONto1;
    return f;
endmodule

(* synthesize *)
module mkFIFONto1_3_GlobalPortID(FIFONto1_IFC#(3, GlobalPortID));
    let f <- mkFIFONto1;
    return f;
endmodule

(* synthesize *)
module mkFIFONto1_4_GlobalPortID(FIFONto1_IFC#(4, GlobalPortID));
    let f <- mkFIFONto1;
    return f;
endmodule

(* synthesize *)
module mkFIFONto1_TMul_6_NUM_PORTS_GlobalPortID(FIFONto1_IFC#(TMul#(6, NUM_PORTS), GlobalPortID));
    let f <- mkFIFONto1;
    return f;
endmodule

(* synthesize *)
module mkInstructionDecoder_AnyGroupConfig_32(InstructionDecoder#(AnyGroupConfig, 32));
    let d <- mkInstructionDecoder;
    return d;
endmodule

endpackage

