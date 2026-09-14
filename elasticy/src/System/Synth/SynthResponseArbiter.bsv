package SynthResponseArbiter;

import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import FIFONto1::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkResponseArbiter_IO(FIFO_Nto1_IFC#(TMul#(NUM_IO, NUM_PORTS), ResponseChannel));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkResponseArbiter_CU(FIFO_Nto1_IFC#(TMul#(NUM_CU, NUM_PORTS), ResponseChannel));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkResponseArbiter_MU(FIFO_Nto1_IFC#(TMul#(NUM_MU, NUM_PORTS), ResponseChannel));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkResponseArbiter_MMU(FIFO_Nto1_IFC#(TMul#(NUM_MMU, NUM_PORTS), ResponseChannel));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkResponseArbiter_PMU(FIFO_Nto1_IFC#(TMul#(NUM_PMU, NUM_PORTS), ResponseChannel));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkResponseArbiter_Top(FIFO_Nto1_IFC#(5, ResponseChannel));
    let m <- mkFIFO_Nto1; return m;
endmodule

endpackage
