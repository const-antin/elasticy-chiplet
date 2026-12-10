package SynthInvalidationBroadcast;

import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import FIFONto1::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkInvalidationBroadcast_IO(Broadcast_1toN_IFC#(TMul#(NUM_IO, NUM_PORTS), GlobalPortID));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkInvalidationBroadcast_CU(Broadcast_1toN_IFC#(TMul#(NUM_CU, NUM_PORTS), GlobalPortID));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkInvalidationBroadcast_MU(Broadcast_1toN_IFC#(TMul#(NUM_MU, NUM_PORTS), GlobalPortID));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkInvalidationBroadcast_MMU(Broadcast_1toN_IFC#(TMul#(NUM_MMU, NUM_PORTS), GlobalPortID));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkInvalidationBroadcast_PMU(Broadcast_1toN_IFC#(TMul#(NUM_PMU, NUM_PORTS), GlobalPortID));
    let m <- mkBroadcast_1toN; return m;
endmodule

endpackage
