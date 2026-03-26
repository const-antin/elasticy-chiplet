package SynthResponseBroadcast;

import Types::*;
import Parameters::*;
import InterconnectTypes::*;
import HandshakeTypes::*;
import FIFONto1::*;
import ModernHeteroSystemImports::*;

(* synthesize *)
module mkResponseBroadcast_IO(Broadcast_1toN_IFC#(TMul#(NUM_IO, NUM_PORTS), ResponseChannel));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkResponseBroadcast_CU(Broadcast_1toN_IFC#(TMul#(NUM_CU, NUM_PORTS), ResponseChannel));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkResponseBroadcast_MU(Broadcast_1toN_IFC#(TMul#(NUM_MU, NUM_PORTS), ResponseChannel));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkResponseBroadcast_MMU(Broadcast_1toN_IFC#(TMul#(NUM_MMU, NUM_PORTS), ResponseChannel));
    let m <- mkBroadcast_1toN; return m;
endmodule

(* synthesize *)
module mkResponseBroadcast_PMU(Broadcast_1toN_IFC#(TMul#(NUM_PMU, NUM_PORTS), ResponseChannel));
    let m <- mkBroadcast_1toN; return m;
endmodule

endpackage
