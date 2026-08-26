package Operation;

import FIFOF::*;
import FIFO::*;
import Vector::*;
import Assert::*;
import Types::*;
import PMUTypes::*;
import FileReader::*;
import RamulatorArbiter::*;
import StmtFSM::*;
import Parameters::*;
import GetPut::*;

// Debug flag(s) for this file, declared locally so flipping one rebuilds
// only this module and its importers. See CHECKLIST [T12].
`define DEBUG_OPERATION 0
`define DEBUG_OPERATION_DISPLAY(args) (`DEBUG_OPERATION != 0 ? $display args : noAction)

interface Operation_IFC;
    method Action put(Int#(32) input_port, ChannelMessage msg);
    method ActionValue#(ChannelMessage) get(Int#(32) output_port);
endinterface

function Action print_debug(UInt#(64) cycle_count, String module_name, UInt#(32) id);
    return action 
        if (valueOf(PRINT_DEBUG_OPERATION) == 1) begin 
            `DEBUG_OPERATION_DISPLAY(("[Cycle %d, id: %d] Module %s active", cycle_count, id, module_name));
        end 
    endaction;
endfunction

function Bit#(m) resize(Bit#(n) x);
    // TMax#(m,n) is a type‐level max(m,n)
    Bit#(TMax#(m,n)) x_ext = zeroExtend(x);
    Bit#(m)            y   = truncate(x_ext);
    return y;
endfunction

function Action enq(Put#(ChannelMessage) x, ChannelMessage d, String m, UInt#(32) id, UInt#(64) cc, UInt#(32) port_);
    return action if (valueOf(PRINT_ENQUEUE) == 1) begin
        if (d.body matches tagged Tag_Data .current) begin 
            `DEBUG_OPERATION_DISPLAY(("[Cycle %d, ID %d] Module %s enqueued to port %d, Tag_Data st: ", cc, id, m, port_, tpl_2(current)));
        end else begin
            `DEBUG_OPERATION_DISPLAY(("[Cycle %d, ID %d] Module %s enqueued to port %d, Data: ", cc, id, m, port_, fshow(d)));
        end
    end
    x.put(d);
    endaction;
endfunction

module mkTileReader#(UInt#(32) id, Integer num_entries, String filename, Bit#(8) port_id, RamulatorArbiterIO arbiter) (Empty);
    FileReader_IFC#(PMUTaggedTile) reader <- mkFileReader(num_entries, filename, port_id, arbiter);
endmodule

endpackage