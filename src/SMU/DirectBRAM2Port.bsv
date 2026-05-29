package DirectBRAM2Port;

import BRAM::*;
import BRAMCore::*;
import ClientServer::*;
import GetPut::*;

// mkBRAM2Server wraps both ports with mkBRAMAdapter (default outFIFODepth=3).
// PMU portB is read-only with explicit req/rsp rules and at most one
// outstanding read, so the adapter FIFO is redundant (~5K LUTs on wide tiles).
// PortA is write-only (responseOnWrite=False), so it needs no adapter either.
//
// Uses a CReg to match mkBRAM2Server's 1-cycle latency and same-cycle
// put/get overlap (PMU CReg pending flags rely on this).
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

    // Port [0]: response side (get clears it)
    // Port [1]: request side (put checks/sets it)
    // CReg ordering: get's clear at [0] is visible to put's check at [1] same cycle
    Array#(Reg#(Bool)) rg_b_pending <- mkCReg(2, False);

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
            method Action put(BRAMRequest#(addr, data) req) if (!rg_b_pending[1]);
                memory.b.put(req.write, req.address, req.datain);
                rg_b_pending[1] <= True;
            endmethod
        endinterface
        interface Get response;
            method ActionValue#(data) get if (rg_b_pending[0]);
                rg_b_pending[0] <= False;
                return memory.b.read;
            endmethod
        endinterface
    endinterface

    method Action portAClear = noAction;
    method Action portBClear = (action
        rg_b_pending[1] <= False;
    endaction);
endmodule

endpackage
