package NeighborArbiter;
import Vector::*;
// Compile the existing five-output round-robin selection once. Each input
// requests exactly one output, so independent output grants cannot duplicate
// an input. Queues, readiness, and per-hop timing remain in NeighborInterconnect.
(* noinline *)
function Vector#(5,Maybe#(UInt#(3))) neighborGrants(
        Vector#(5,Maybe#(UInt#(3))) destinations, Vector#(5,UInt#(3)) next);
    Vector#(5,Maybe#(UInt#(3))) grants = replicate(tagged Invalid);
    for (Integer o=0;o<5;o=o+1) begin
        UInt#(4) best = 5;
        UInt#(3) chosen = 0;
        for (Integer i=0;i<5;i=i+1) begin
            UInt#(4) rank = (fromInteger(i)+5-extend(next[o])) % 5;
            if (destinations[i] matches tagged Valid .destination &&&
                    destination == fromInteger(o) && rank < best) begin
                best = rank;
                chosen = fromInteger(i);
            end
        end
        if (best < 5) grants[o] = tagged Valid chosen;
    end
    return grants;
endfunction
endpackage
