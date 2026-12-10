package SynthChipletBandwidth;

import ChipletBandwidth::*;
import ModernHeteroSystemImports::*;

// One physical lane per boundary router. Match ChipletSystem side ports.
typedef TMax#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT) CHIPLET_BW_PORTS;

interface ChipletSideBandwidth;
    (* always_ready, always_enabled *)
    method Action drive_settings(UInt#(32) credits,
                                 UInt#(32) period,
                                 Bool bypass);
    interface ChipletBandwidth#(CHIPLET_BW_PORTS) budget;
endinterface

(* synthesize *)
module mkChipletSideBandwidth(ChipletSideBandwidth);
    Wire#(UInt#(32)) credits_w <- mkDWire(0);
    Wire#(UInt#(32)) period_w <- mkDWire(1);
    Wire#(Bool) bypass_w <- mkDWire(False);
    let core <- mkChipletBandwidth(credits_w, period_w, bypass_w);

    method Action drive_settings(UInt#(32) credits,
                                 UInt#(32) period,
                                 Bool bypass);
        credits_w <= credits;
        period_w <= period;
        bypass_w <= bypass;
    endmethod
    interface budget = core;
endmodule

endpackage
