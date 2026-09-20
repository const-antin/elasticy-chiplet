package LongWireConfigs;
import Types::*;
import Parameters::*;
import ChipletCounterConfigs::*;
(* synthesize *)
module mkLongWireConfigs(Empty);
`ifdef LONG_WIRE_SHORT
    let encoder <- mkCounterConfigEncoder(Location{x:2,y:1},Location{x:0,y:1});
`else
    let encoder <- mkCounterConfigEncoder(Location{x:8,y:1},Location{x:0,y:1});
`endif
endmodule
endpackage
