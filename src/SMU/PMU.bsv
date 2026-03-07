// TODO: Make everything work in fifo order. I think this should immediately work as long as I emit the token earlier. 
    // I already have the logic necessary to make sure i don't read data that hasn't been stored (untested)
// TODO: Replace loops with find
// TODO: Remove memory size dependency on tile size, should just have banks be as large as possible
// TODO: rank shouldnt be a parameter, should be stored in a reg and parsed from a config input
// TODO: Fair arbitration between directions data is sent, currently prioritizes north, then south, then west, then east.
// TODO: Tag pmus as bufferizes and dont store to neighbors if theyre also a bufferize -> not sure if this optimization is the best but suspect it would be helpful
// TODO: pipeline reads more correctly, im definitely going slower than necessary

package PMU;

import FIFOF::*;
import FIFO::*;
import Types::*;
import Operation::*;
import Vector::*;
import RegFile::*;
import ConfigReg::*;
import BankedMemory::*;
import BankedMemoryIfc::*;
import Parameters::*;
import SetFreeList::*;
import SetUsageTracker::*;
import Unwrap::*;
import HelperFunctions::*;
import Operation::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_SMU_PMU
`define DEBUG_SMU_PMU_DISPLAY(args) $display args
`else
`define DEBUG_SMU_PMU_DISPLAY(args) if (False) $display args
`endif

// Interface that just exposes the modules existence
interface PMU_IFC;
    interface Operation_IFC operation;
    method Action put_data(ChannelMessage msg);
    method ActionValue#(ChannelMessage) get_token();
    method Action put_token(ChannelMessage msg);
    method ActionValue#(ChannelMessage) get_data();
    method Int#(32) get_cycle_count();
endinterface

endpackage
