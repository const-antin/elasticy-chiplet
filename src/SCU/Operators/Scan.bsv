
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

    method Action set_new_config(Maybe#(ReconfigurableComputeUnitConfig) new_config);
endinterface

// TODO: Implement Scan
module mkScan#(
    Bit#(4) stage_position
) (Scan_IFC);
endmodule