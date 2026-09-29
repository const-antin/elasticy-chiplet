import FIFOF::*;
import Vector::*;
import Connectable::*;
import GetPut::*;
import ConfigReg::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Interconnect::*;
import Parameters::*;
import PMUTypes::*;

// PMU-to-PMU payloads (stores, load responses, accumulation traffic) cross the
// neighbor grid on an XY mesh of mkRouters. Every slot has a router, holes
// included, so every endpoint pair has a route; a hole's router only forwards.
// A pair always takes the same route through FIFOs, so its messages stay in
// order, which is the only ordering the shared bus this replaced provided.
//
// Routers use chip-wide coordinates: the origin arrives once, at relocation,
// because one model serves every DAM node of a class. Flits bound outside
// this node leave through the edge ports, which DAM lanes join to the
// adjacent node's facing edge.

// One DAM lane endpoint: flits leave through `out`; arrivals are offered to
// `try_put` and stay queued in the lane while it returns False.
interface SpillLane#(type t);
    interface SendCommit#(t) out;
    method ActionValue#(Bool) try_put(t value);
endinterface

// Two-entry queues decouple the lane handshakes from the guarded ports
// behind them, so a stalled port never blocks the node's lane exchange.
module mkSpillLane#(Put#(t) inward, Get#(t) outward)(SpillLane#(t)) provisos (Bits#(t, tw));
    FIFOF#(t) arrivals <- mkSizedFIFOF(2);
    FIFOF#(t) departures <- mkSizedFIFOF(2);
    // CommitIfc's ack is always ready, so it only signals the dequeue.
    PulseWire acked <- mkPulseWire;
    mkConnection(toGet(arrivals), inward);
    mkConnection(outward, toPut(departures));
    rule depart (acked);
        departures.deq;
    endrule
    interface SendCommit out;
        method t dataout() if (departures.notEmpty) = departures.first;
        method Action ack() = acked.send;
    endinterface
    method ActionValue#(Bool) try_put(t value);
        if (arrivals.notFull) arrivals.enq(value);
        return arrivals.notFull;
    endmethod
endmodule

// A lane that must stay silent: nothing leaves, and an arrival means the
// driver's lane map disagrees with this node's layout.
module mkUnusedSpillLane#(String name)(SpillLane#(t)) provisos (Bits#(t, tw));
    interface SendCommit out;
        method t dataout() if (False) = ?;
        method Action ack() = noAction;
    endinterface
    method ActionValue#(Bool) try_put(t value);
        $display("FAIL: traffic on unused spill lane %s", name);
        $finish(1);
        return True;
    endmethod
endmodule

// Everything one neighbor-grid edge port exchanges with the adjacent node:
// the NoC mesh link and the five BFS control channels of the endpoint (if any)
// in that edge slot. DAM lane planes follow this field order.
interface SpillEdge;
    interface SpillLane#(PMUNocBits)      noc;
    interface SpillLane#(PMUReqSpaceBits) req_space;
    interface SpillLane#(PMURspSpaceBits) rsp_space;
    interface SpillLane#(PMUDeallocBits)  dealloc;
    interface SpillLane#(PMUUpdBits)      upd;
    interface SpillLane#(PMUReqDataBits)  req_data;
endinterface

interface NeighborMeshIfc#(numeric type width, numeric type height);
    interface Vector#(height, Vector#(width, Put#(PMUNocBits))) inject;
    interface Vector#(height, Vector#(width, Get#(PMUNocBits))) eject;
    interface Vector#(height, SpillLane#(PMUNocBits)) edge_left;
    interface Vector#(height, SpillLane#(PMUNocBits)) edge_right;
    interface Vector#(width, SpillLane#(PMUNocBits)) edge_top;
    interface Vector#(width, SpillLane#(PMUNocBits)) edge_bottom;
    method Action set_origin(PMUCoord x, PMUCoord y);
endinterface

function Flit#(PMUNocBits) nocFlit(PMUNocBits bits);
    PMUNocMsg msg = unpack(bits);
    // Routers read only the target; the source fields are informational.
    return Flit { src_x: extend(msg.hdr.origin_x), src_y: extend(msg.hdr.origin_y),
                  x: extend(msg.hdr.target_x), y: extend(msg.hdr.target_y), data: bits };
endfunction

module mkNeighborMesh(NeighborMeshIfc#(width, height));
    Reg#(PMUCoord) origin_x <- mkConfigReg(0);
    Reg#(PMUCoord) origin_y <- mkConfigReg(0);
    Vector#(height, Vector#(width, Router#(PMUNocBits))) routers = newVector;
    // As deep as the bus's destination queues: an endpoint that pauses briefly
    // does not back traffic into routers other pairs share.
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) arrivals <- replicateM(replicateM(mkSizedFIFOF(8)));
    Vector#(height, Vector#(width, Put#(PMUNocBits))) injectors = newVector;

    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            routers[y][x] <- mkRouter(extend(origin_x) + fromInteger(x), extend(origin_y) + fromInteger(y));
            rule eject_arrival;
                let flit <- routers[y][x].into_ext();
                arrivals[y][x].enq(flit.data);
            endrule
            injectors[y][x] = (interface Put;
                method Action put(PMUNocBits bits) = routers[y][x].put_ext(nocFlit(bits));
            endinterface);
        end
    end

    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width)-1; x = x + 1) begin
            mkConnection(routers[y][x].into_right(), routers[y][x+1].put_left());
            mkConnection(routers[y][x+1].into_left(), routers[y][x].put_right());
        end
    end
    for (Integer y = 0; y < valueOf(height)-1; y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            mkConnection(routers[y][x].into_bottom(), routers[y+1][x].put_top());
            mkConnection(routers[y+1][x].into_top(), routers[y][x].put_bottom());
        end
    end

    function Put#(PMUNocBits) routerIn(function Action enter(Flit#(PMUNocBits) f)) =
        (interface Put; method Action put(PMUNocBits bits) = enter(nocFlit(bits)); endinterface);
    function Get#(PMUNocBits) routerOut(ActionValue#(Flit#(PMUNocBits)) leave) =
        (interface Get; method ActionValue#(PMUNocBits) get(); let f <- leave; return f.data; endmethod endinterface);
    Integer w = valueOf(width);
    Integer h = valueOf(height);
    Vector#(height, SpillLane#(PMUNocBits)) lefts = newVector;
    Vector#(height, SpillLane#(PMUNocBits)) rights = newVector;
    Vector#(width, SpillLane#(PMUNocBits)) tops = newVector;
    Vector#(width, SpillLane#(PMUNocBits)) bottoms = newVector;
    for (Integer y = 0; y < h; y = y + 1) begin
        lefts[y] <- mkSpillLane(routerIn(routers[y][0].put_left), routerOut(routers[y][0].into_left));
        rights[y] <- mkSpillLane(routerIn(routers[y][w-1].put_right), routerOut(routers[y][w-1].into_right));
    end
    for (Integer x = 0; x < w; x = x + 1) begin
        tops[x] <- mkSpillLane(routerIn(routers[0][x].put_top), routerOut(routers[0][x].into_top));
        bottoms[x] <- mkSpillLane(routerIn(routers[h-1][x].put_bottom), routerOut(routers[h-1][x].into_bottom));
    end

    interface inject = injectors;
    interface eject = map(map(toGet), arrivals);
    interface edge_left = lefts;
    interface edge_right = rights;
    interface edge_top = tops;
    interface edge_bottom = bottoms;
    method Action set_origin(PMUCoord x, PMUCoord y);
        origin_x <= x;
        origin_y <= y;
    endmethod
endmodule

(* synthesize *)
module mkNeighborMesh_PMUGrid(NeighborMeshIfc#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT));
    let mesh <- mkNeighborMesh;
    return mesh;
endmodule
