
import Types::*;
import Vector::*;
import Parameters::*;
import GetPut::*;
import CommitIfc::*;
import Configs::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_SCAN 0
`define DEBUG_SCAN_DISPLAY(args) (`DEBUG_SCAN != 0 ? $display args : noAction)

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