import Types::*;
import Configs::*;
import Accum::*;

// Compatibility entry point for operator-level tests. Production CU uses its
// single mkAccum instance for both arithmetic and retile configurations.
typedef Accum_IFC AccumRetile_IFC;
module mkAccumRetile#(Bit#(4) stage_position)(AccumRetile_IFC);
    let accum <- mkAccum(addBF16, stage_position);
    return accum;
endmodule
