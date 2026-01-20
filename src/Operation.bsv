package Operation;

import FIFOF::*;
import FIFO::*;
import Vector::*;
import Assert::*;
import Types::*;
import FileReader::*;
import RamulatorArbiter::*;
import StmtFSM::*;
import Parameters::*;
import GetPut::*;

`include "DebugFlags.bsv"
`ifdef DEBUG_OPERATION
    `define DEBUG_OPERATION_DISPLAY(args) $display args
`else
    `define DEBUG_OPERATION_DISPLAY(args) if (False) $display args
`endif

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
    FileReader_IFC#(TaggedTile) reader <- mkFileReader(num_entries, filename, port_id, arbiter);
endmodule

module mkPrinter#(UInt#(32) id, parameter String name, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(0, Put#(ChannelMessage)) output_fifo) (Empty);
    Reg#(Bool) allocated <- mkReg(False);
    Reg#(Int#(32)) input_idx <- mkReg(0);
    Reg#(Int#(32)) output_idx <- mkReg(0);

    Reg#(UInt#(64)) cc <- mkReg(0);

    rule print if (allocated);
        print_debug(cc, "mkPrinter", id);

        let cur = input_fifo[0].first;
        input_fifo[0].deq;
        
        `DEBUG_OPERATION_DISPLAY(("[cycle %d] %s (ID %d): ", cc, name, id, fshow(cur)));

        if (tpl_2(cur.body.Tag_Data) == 5) begin // Hardcoded for Ginas application.
            `DEBUG_OPERATION_DISPLAY(("Finished at cycle %d", cc));
            $finish;
        end
    endrule

    rule cc_rule;
        cc <= cc + 1;
    endrule

endmodule

module mkSelectGen#(UInt#(32) id, parameter String name, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule 

module mkDynOffChipLoad#(UInt#(32) id, parameter String addr, Bool pred, Vector#(1, GetS#(ChannelMessage)) input_fifo, Vector#(1, Put#(ChannelMessage)) output_fifo) (Empty);

endmodule

endpackage