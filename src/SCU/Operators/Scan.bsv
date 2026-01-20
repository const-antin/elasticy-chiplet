
import Types::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import CommitIfc::*;
import Configs::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_SCAN
`define DEBUG_SCAN_DISPLAY(args) $display args
`else
`define DEBUG_SCAN_DISPLAY(args) if (False) $display args
`endif

interface Scan_IFC;
    interface Vector#(2, RecvCommit#(ChannelMessage)) recv;
    interface SendCommit#(ChannelMessage) send;

    method ActionValue#(Maybe#(ReconfigurableComputeUnitState)) set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
    method Action set_state(ReconfigurableComputeUnitState state);
    method Action set_default_config();
    method Bool active();
endinterface

// TODO: Implement Scan
module mkScan#(
    Bit#(4) stage_position
) (Scan_IFC);
endmodule

module mkScanSmokeTest (Empty);
    let s <- mkScan(0);

    rule fin;
        `DEBUG_SCAN_DISPLAY(("SUCCESS"));
        $finish(0);
    endrule 
endmodule