package DirectBRAM2Port;

import BRAM::*;
import BRAMCore::*;
import ClientServer::*;
import GetPut::*;
import FIFOF::*;
import SpecialFIFOs::*;

// Area-reduced BRAM2Port wrapper.
//
// mkBRAM2Server wraps both ports with mkBRAMAdapter (default outFIFODepth=3),
// adding ~5K LUTs for the wide portB output FIFO on tile-sized data.
//
// This wrapper uses a 1-deep pipeline FIFO on portB responses instead,
// allowing 2 outstanding reads (one in BRAM pipeline + one buffered).
// PortA is write-only (no response tracking).
//
// Requires latency=1 (no BRAM output register).
module mkDirectBRAM2Port#(BRAM_Configure cfg)(BRAM2Port#(addr, data))
    provisos(Bits#(addr, addr_sz), Bits#(data, data_sz));

    Integer memSize = cfg.memorySize == 0 ? (2 ** valueOf(addr_sz)) : cfg.memorySize;
    if (memSize > (2 ** valueOf(addr_sz)))
        error("mkDirectBRAM2Port: memorySize exceeds address range");
    if (cfg.latency != 1)
        error("mkDirectBRAM2Port: only latency 1 is supported");

    Clock clk <- exposeCurrentClock;
    Reset rst <- exposeCurrentReset;
    BRAM_DUAL_PORT#(addr, data) memory <- mkSyncBRAMCore2(
        memSize, False, clk, rst, clk, rst);

    // Track whether a portB read is in the BRAM pipeline (issued but not yet captured)
    Array#(Reg#(Bool)) rg_b_inflight <- mkCReg(2, False);

    // 2-deep response FIFO: allows 3 outstanding reads (1 in BRAM + 2 buffered)
    FIFOF#(data) resp_fifo <- mkSizedFIFOF(2);

    rule capture_b_response if (rg_b_inflight[0]);
        resp_fifo.enq(memory.b.read);
        rg_b_inflight[0] <= False;
    endrule

    interface Server portA;
        interface Put request;
            method Action put(BRAMRequest#(addr, data) req);
                memory.a.put(req.write, req.address, req.datain);
            endmethod
        endinterface
        interface Get response;
            method ActionValue#(data) get = error("mkDirectBRAM2Port portA: no reads");
        endinterface
    endinterface

    interface Server portB;
        interface Put request;
            method Action put(BRAMRequest#(addr, data) req) if (!rg_b_inflight[1]);
                memory.b.put(req.write, req.address, req.datain);
                rg_b_inflight[1] <= True;
            endmethod
        endinterface
        interface Get response;
            method ActionValue#(data) get;
                resp_fifo.deq;
                return resp_fifo.first;
            endmethod
        endinterface
    endinterface

    method Action portAClear = noAction;
    method Action portBClear = (action
        rg_b_inflight[1] <= False;
        resp_fifo.clear;
    endaction);
endmodule

endpackage
