package HybridSystemCounterConfigs;
import Parameters::*;
import ChipletCounterConfigs::*;

module mkHybridSystemLocalCounterConfigs(Empty);
    let encoder <- mkCounterConfigEncoder(Location{x:2,y:1},Location{x:0,y:1});
endmodule

module mkHybridSystemCrossCounterConfigs(Empty);
    // GRID_N=1, 2x2 topology: top-left PMU to bottom-right IO.
    let encoder <- mkCounterConfigEncoder(Location{x:2,y:1},Location{x:3,y:5});
endmodule
endpackage
