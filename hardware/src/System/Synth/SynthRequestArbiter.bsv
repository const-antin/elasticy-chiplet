package SynthRequestArbiter;

import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import FIFONto1::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkRequestArbiter_IO(FIFO_Nto1_IFC#(TMul#(NUM_IO, NUM_PORTS), Tuple2#(Location, RequestChannel)));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkRequestArbiter_CU(FIFO_Nto1_IFC#(TMul#(NUM_CU, NUM_PORTS), Tuple2#(Location, RequestChannel)));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkRequestArbiter_MU(FIFO_Nto1_IFC#(TMul#(NUM_MU, NUM_PORTS), Tuple2#(Location, RequestChannel)));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkRequestArbiter_MMU(FIFO_Nto1_IFC#(TMul#(NUM_MMU, NUM_PORTS), Tuple2#(Location, RequestChannel)));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkRequestArbiter_PMU(FIFO_Nto1_IFC#(TMul#(NUM_PMU, NUM_PORTS), Tuple2#(Location, RequestChannel)));
    let m <- mkFIFO_Nto1; return m;
endmodule

(* synthesize *)
module mkRequestArbiter_Top(FIFO_Nto1_IFC#(5, Tuple2#(Location, RequestChannel)));
    let m <- mkFIFO_Nto1; return m;
endmodule

endpackage
