interface SynchronizedInterface#(numeric type t);
    method ActionValue#(Bit#(t)) get(UInt#(32) idx, UInt#(64) cycle);
    method Action put(UInt#(32) idx, Bit#(t) data, UInt#(64) cycle);
endinterface

