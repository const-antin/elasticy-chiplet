package FixedSynthWrappers;

import Types::*;
import Parameters::*;
import Interconnect::*;
import FIFONto1::*;
import SerDesInstruction::*;
import Reconfigurable_Any::*;

(* synthesize *)
module mkInterconnect_3x3_5(InterconnectIfc#(3, 3));
    let ic <- mkInterconnect(1);
    return ic;
endmodule

(* synthesize *)
module mkInterconnect_5x4_5(InterconnectIfc#(5, 4));
    let ic <- mkInterconnect(1);
    return ic;
endmodule

// (* synthesize *)
// module mkReconfigurableCOMPUTE_DIRECT_synth(ReconfigurableCOMPUTE_DIRECT);
//     let g <- mkReconfigurableCOMPUTE_DIRECT;
//     return g;
// endmodule
// 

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
endpackage

