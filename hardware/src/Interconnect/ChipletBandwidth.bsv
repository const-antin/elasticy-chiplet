package ChipletBandwidth;

import Vector::*;
import RWire::*;

// Bandwidth permission is distinct from the fabric's flow-control credits.
// A port requests only with data waiting and takes only on an actual transfer.
interface ChipletBandwidthPort;
    method Action request();
    method Bool available();
    method Action take();
endinterface

interface ChipletBandwidth#(numeric type n);
    interface Vector#(n, ChipletBandwidthPort) ports;
endinterface

// Runtime inputs are stable for a simulation run. Each side shares a bounded
// credit pool; unassigned credits survive between refills. Requesting channels
// receive round-robin grants, so one active channel can use the full side rate.
// A used credit can be replenished in the same cycle, sustaining C transfers
// per cycle when period=1 without an artificial every-other-cycle bubble.
module mkChipletBandwidth#(UInt#(32) credits, UInt#(32) period, Bool bypass)
    (ChipletBandwidth#(n)) provisos (Add#(1, a__, n));
    Vector#(n, Reg#(Bool)) held <- replicateM(mkReg(False));
    Vector#(n, PulseWire) wants <- replicateM(mkPulseWire);
    Vector#(n, PulseWire) used <- replicateM(mkPulseWire);
    Reg#(UInt#(32)) phase <- mkReg(0);
    Reg#(UInt#(32)) pool <- mkReg(0);
    Reg#(UInt#(32)) next_port <- mkReg(0);

    rule allocate;
        if (!bypass && period == 0) begin
            $display("FAIL: chiplet bandwidth period must be positive");
            $finish(1);
        end
        // Bucket capacity equals one refill batch. At a refill the bucket
        // fills to capacity, avoiding overflow even for maxBound credits.
        UInt#(32) remaining = (phase == 0) ? credits : pool;
        UInt#(32) cursor = next_port;
        Vector#(n, Bool) new_held = replicate(False);
        for (Integer i = 0; i < valueOf(n); i = i + 1)
            new_held[i] = held[i] && !used[i];
        for (Integer k = 0; k < valueOf(n); k = k + 1) begin
            UInt#(32) candidate = (next_port + fromInteger(k)) % fromInteger(valueOf(n));
            for (Integer i = 0; i < valueOf(n); i = i + 1)
                if (candidate == fromInteger(i) && wants[i] && !new_held[i] && remaining > 0) begin
                    new_held[i] = True;
                    remaining = remaining - 1;
                    cursor = (candidate + 1) % fromInteger(valueOf(n));
                end
        end
        for (Integer i = 0; i < valueOf(n); i = i + 1)
            held[i] <= new_held[i];
        pool <= remaining;
        next_port <= cursor;
        phase <= (phase + 1 >= period) ? 0 : phase + 1;
    endrule

    Vector#(n, ChipletBandwidthPort) ps = newVector;
    for (Integer i = 0; i < valueOf(n); i = i + 1)
        ps[i] = interface ChipletBandwidthPort;
            method Action request(); wants[i].send(); endmethod
            method Bool available = bypass || held[i];
            method Action take() if (bypass || held[i]); used[i].send(); endmethod
        endinterface;
    interface ports = ps;
endmodule
endpackage
