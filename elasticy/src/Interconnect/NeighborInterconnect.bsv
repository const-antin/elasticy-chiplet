import FIFOF::*;
import Vector::*;
import Connectable::*;
import GetPut::*;
import SpecialFIFOs::*;
import ConfigReg::*;
import CommitIfc::*;
import InterconnectTypes::*;
import Parameters::*;
import PMUTypes::*;

// PMU-to-PMU payloads (stores, load responses, accumulation traffic) cross the
// neighbor grid on an XY mesh of crossbar routers. Every slot has a router, holes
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
// behind them, so a stalled port never blocks the node's lane exchange. They
// bypass, so a crossing costs only the lane's own cycle, as an in-node link
// between the same two PMUs would: a seam is an ordinary on-chip wire.
module mkSpillLane#(Put#(t) inward, Get#(t) outward)(SpillLane#(t)) provisos (Bits#(t, tw));
    FIFOF#(t) arrivals <- mkSizedBypassFIFOF(2);
    FIFOF#(t) departures <- mkSizedBypassFIFOF(2);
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
    // Bluesim fires rules during reset with BDPI calls suppressed, so a node's
    // lane rules offer garbage from an unset frame; only arrivals after reset
    // are traffic.
    Reg#(Bool) live <- mkReg(False);
    rule arm (!live);
        live <= True;
    endrule
    interface SendCommit out;
        method t dataout() if (False) = ?;
        method Action ack() = noAction;
    endinterface
    method ActionValue#(Bool) try_put(t value);
        if (live) begin
            $display("FAIL: traffic on unused spill lane %s", name);
            $finish(1);
        end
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
    interface SpillLane#(PMUAccumCompletionBits)      accum_ack;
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

// Router ports: top (-y), bottom (+y), left (-x), right (+x), local.
typedef 5 NeighborPorts;

// Keep the priority expression behind a synthesis boundary. Inlining its
// nested comparisons into every queue guard in a full mesh makes elaboration
// grow far faster than the number of routers.
interface NeighborArbiter;
    method Tuple2#(Bool, UInt#(3)) choose(Vector#(NeighborPorts, Bool) requests, UInt#(3) start);
endinterface

(* synthesize *)
module mkNeighborArbiter(NeighborArbiter);
    method Tuple2#(Bool, UInt#(3)) choose(Vector#(NeighborPorts, Bool) requests, UInt#(3) start);
        UInt#(4) best = fromInteger(valueOf(NeighborPorts));
        UInt#(3) chosen = 0;
        for (Integer i = 0; i < valueOf(NeighborPorts); i = i + 1) begin
            UInt#(4) rank = (fromInteger(i) + fromInteger(valueOf(NeighborPorts)) - extend(start))
                % fromInteger(valueOf(NeighborPorts));
            if (requests[i] && rank < best) begin
                best = rank;
                chosen = fromInteger(i);
            end
        end
        return tuple2(best < fromInteger(valueOf(NeighborPorts)), chosen);
    endmethod
endmodule

// Two-entry queues whose SendCommit/try_put ends face a DAM lane; the mesh
// fills `departures` and drains `arrivals` directly, like any router input.
interface EdgeQueues;
    interface FIFOF#(PMUNocBits) arrivals;
    interface FIFOF#(PMUNocBits) departures;
    interface SpillLane#(PMUNocBits) lane;
endinterface

module mkEdgeQueues(EdgeQueues);
    // A bypass FIFO pushes before it pops, so a lane arrival is routed in the
    // cycle it lands and a crossing costs only the lane's own cycle, like any
    // mesh link. An ordinary FIFO orders try_put's space check against the
    // mesh's pop the other way round, stalling the whole mesh on arrivals.
    FIFOF#(PMUNocBits) in_q <- mkSizedBypassFIFOF(2);
    // Bypass: a flit the mesh routes out this cycle can leave on the lane.
    FIFOF#(PMUNocBits) out_q <- mkSizedBypassFIFOF(2);
    // CommitIfc's ack is always ready, so it only signals the dequeue.
    PulseWire acked <- mkPulseWire;
    rule depart (acked);
        out_q.deq;
    endrule
    interface arrivals = in_q;
    interface departures = out_q;
    interface SpillLane lane;
        interface SendCommit out;
            method PMUNocBits dataout() if (out_q.notEmpty) = out_q.first;
            method Action ack() = acked.send;
        endinterface
        method ActionValue#(Bool) try_put(PMUNocBits value);
            if (in_q.notFull) in_q.enq(value);
            return in_q.notFull;
        endmethod
    endinterface
endmodule

// Every slot is a 5-port XY crossbar router. Each input's head flit wants
// exactly one output, and each output takes one of its requesters
// round-robin. One rule moves every router's flits for the cycle: all queue
// states are read before any move, as in synchronous hardware, so a router
// forwards on all five outputs at once. Per-link rules instead form
// scheduling cycles between neighbours that force some links to take turns.
module mkNeighborMesh(NeighborMeshIfc#(width, height));
    Integer w = valueOf(width);
    Integer h = valueOf(height);
    Integer ports = valueOf(NeighborPorts);
    Reg#(PMUCoord) origin_x <- mkConfigReg(0);
    Reg#(PMUCoord) origin_y <- mkConfigReg(0);
    // Local injection and arrival queues bypass, so a router takes a PMU's
    // flit and hands one over in the cycle it routes it; each hop is one
    // registered link queue. Arrivals are as deep as the bus's destination
    // queues.
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) injected <- replicateM(replicateM(mkSizedBypassFIFOF(2)));
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) arrivals <- replicateM(replicateM(mkSizedBypassFIFOF(8)));
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) from_top <- replicateM(replicateM(mkSizedFIFOF(2)));
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) from_bottom <- replicateM(replicateM(mkSizedFIFOF(2)));
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) from_left <- replicateM(replicateM(mkSizedFIFOF(2)));
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) from_right <- replicateM(replicateM(mkSizedFIFOF(2)));
    Vector#(height, EdgeQueues) lefts <- replicateM(mkEdgeQueues);
    Vector#(height, EdgeQueues) rights <- replicateM(mkEdgeQueues);
    Vector#(width, EdgeQueues) tops <- replicateM(mkEdgeQueues);
    Vector#(width, EdgeQueues) bottoms <- replicateM(mkEdgeQueues);
    Vector#(height, Vector#(width, Vector#(NeighborPorts, Reg#(UInt#(3))))) next <-
        replicateM(replicateM(replicateM(mkConfigReg(0))));
    Vector#(height, Vector#(width, Vector#(NeighborPorts, NeighborArbiter))) arbiters <-
        replicateM(replicateM(replicateM(mkNeighborArbiter)));

    // A router's inputs by port; a boundary router's outer side is its lane.
    function FIFOF#(PMUNocBits) inbound(Integer x, Integer y, Integer port) =
        port == 0 ? (y == 0 ? tops[x].arrivals : from_top[y][x]) :
        port == 1 ? (y == h-1 ? bottoms[x].arrivals : from_bottom[y][x]) :
        port == 2 ? (x == 0 ? lefts[y].arrivals : from_left[y][x]) :
        port == 3 ? (x == w-1 ? rights[y].arrivals : from_right[y][x]) :
        injected[y][x];
    // Where an output leads: the facing input of the next router, a lane, or
    // this slot's arrival queue.
    function FIFOF#(PMUNocBits) outbound(Integer x, Integer y, Integer port) =
        port == 0 ? (y == 0 ? tops[x].departures : from_bottom[y-1][x]) :
        port == 1 ? (y == h-1 ? bottoms[x].departures : from_top[y+1][x]) :
        port == 2 ? (x == 0 ? lefts[y].departures : from_right[y][x-1]) :
        port == 3 ? (x == w-1 ? rights[y].departures : from_left[y][x+1]) :
        arrivals[y][x];
    // X first, then Y, over chip-wide coordinates.
    function UInt#(3) direction(Integer x, Integer y, PMUNocBits bits);
        PMUNocMsg msg = unpack(bits);
        PMUCoord rx = origin_x + fromInteger(x);
        PMUCoord ry = origin_y + fromInteger(y);
        return msg.hdr.target_x > rx ? 3 : msg.hdr.target_x < rx ? 2 :
               msg.hdr.target_y > ry ? 1 : msg.hdr.target_y < ry ? 0 : 4;
    endfunction

    rule route;
        for (Integer y = 0; y < h; y = y + 1)
            for (Integer x = 0; x < w; x = x + 1) begin
                Vector#(NeighborPorts, Bool) taken = replicate(False);
                for (Integer o = 0; o < ports; o = o + 1) begin
                    // The requester nearest after the one this output last took.
                    Vector#(NeighborPorts, Bool) requests = replicate(False);
                    for (Integer i = 0; i < ports; i = i + 1) begin
                        requests[i] = inbound(x, y, i).notEmpty &&
                            direction(x, y, inbound(x, y, i).first) == fromInteger(o);
                    end
                    match {.valid, .chosen} = arbiters[y][x][o].choose(requests, next[y][x][o]);
                    if (valid && outbound(x, y, o).notFull) begin
                        PMUNocBits flit = ?;
                        for (Integer i = 0; i < ports; i = i + 1)
                            if (chosen == fromInteger(i)) begin
                                flit = inbound(x, y, i).first;
                                taken[i] = True;
                            end
                        outbound(x, y, o).enq(flit);
                        next[y][x][o] <= chosen == fromInteger(ports - 1) ? 0 : chosen + 1;
                    end
                end
                for (Integer i = 0; i < ports; i = i + 1)
                    if (taken[i]) inbound(x, y, i).deq;
            end
    endrule

    function SpillLane#(PMUNocBits) laneOf(EdgeQueues q) = q.lane;
    interface inject = map(map(toPut), injected);
    interface eject = map(map(toGet), arrivals);
    interface edge_left = map(laneOf, lefts);
    interface edge_right = map(laneOf, rights);
    interface edge_top = map(laneOf, tops);
    interface edge_bottom = map(laneOf, bottoms);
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
