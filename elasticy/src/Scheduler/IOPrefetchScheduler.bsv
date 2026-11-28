package IOPrefetchScheduler;

import RegFile::*;
import GetPut::*;

// The load side stores descriptors only. SRAM ownership and the output
// scheduler remain with the IO group. Order is the compiler's unique local
// order, not the graph phase ID. Write only descriptors owned by this group.
// The caller admits next_load only when its destination can begin a stream;
// input_done denotes input End accepted by SRAM, never output retirement.
interface IOPrefetchScheduler#(numeric type slots, type cfg);
    method Action write_config(UInt#(TLog#(slots)) order, cfg descriptor, Bool loads);
    method Action start();
    interface Get#(Tuple2#(UInt#(TLog#(slots)), cfg)) next_load;
    method Action input_done();
    method Bool has_pending();
    method Bool active();
    method Bool was_started(UInt#(TLog#(slots)) order);
    method Bool was_loaded(UInt#(TLog#(slots)) order);
endinterface

module mkIOPrefetchScheduler(IOPrefetchScheduler#(slots, cfg))
    provisos (Bits#(cfg, width), Add#(1, extra, slots));
    RegFile#(UInt#(TLog#(slots)), cfg) descriptors <- mkRegFileFull;
    Reg#(Bit#(slots)) present <- mkReg(0);
    Reg#(Bit#(slots)) pending <- mkReg(0);
    Reg#(Bit#(slots)) begun <- mkReg(0);
    Reg#(Bit#(slots)) loaded <- mkReg(0);
    Reg#(Bool) running <- mkReg(False);
    Reg#(Bool) busy <- mkReg(False);
    Reg#(UInt#(TLog#(slots))) current <- mkReg(0);

    function UInt#(TLog#(slots)) earliest(Bit#(slots) mask);
        UInt#(TLog#(slots)) selected = 0;
        for (Integer i = valueOf(slots)-1; i >= 0; i = i-1)
            if (mask[i] == 1) selected = fromInteger(i);
        return selected;
    endfunction

    method Action write_config(UInt#(TLog#(slots)) order, cfg descriptor, Bool loads) if (!running);
        if (zeroExtend(order) >= UInt#(TAdd#(1,TLog#(slots)))'(fromInteger(valueOf(slots))))
            $fatal(1, "IO prefetch order outside descriptor capacity: %0d", order);
        if (present[order] == 1)
            $fatal(1, "Duplicate IO prefetch order %0d", order);
        Bit#(slots) exists = present;
        exists[order] = 1;
        present <= exists;
        descriptors.upd(order, descriptor);
        Bit#(slots) next = pending;
        next[order] = pack(loads);
        pending <= next;
    endmethod

    method Action start() if (!running);
        running <= True;
    endmethod

    interface Get next_load;
        method ActionValue#(Tuple2#(UInt#(TLog#(slots)), cfg)) get()
            if (running && !busy && pending != 0);
            let order = earliest(pending);
            Bit#(slots) next = pending;
            next[order] = 0;
            pending <= next;
            Bit#(slots) started = begun;
            started[order] = 1;
            begun <= started;
            current <= order;
            busy <= True;
            return tuple2(order, descriptors.sub(order));
        endmethod
    endinterface

    method Action input_done() if (busy);
        Bit#(slots) finished = loaded;
        finished[current] = 1;
        loaded <= finished;
        busy <= False;
    endmethod

    method Bool has_pending = pending != 0 || busy;
    method Bool active = busy;
    method Bool was_started(UInt#(TLog#(slots)) order) = begun[order] == 1;
    method Bool was_loaded(UInt#(TLog#(slots)) order) = loaded[order] == 1;
endmodule
endpackage
