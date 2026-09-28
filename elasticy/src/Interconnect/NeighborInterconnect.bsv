import FIFOF::*;
import Vector::*;
import Connectable::*;
import GetPut::*;
import InterconnectTypes::*;
import Interconnect::*;
import Parameters::*;
import PMUTypes::*;

// PMU-to-PMU payloads (stores, load responses, accumulation traffic) cross the
// neighbor grid on an XY mesh of mkRouters. Every slot has a router, holes
// included, so every endpoint pair has a route; a hole's router only forwards.
// A pair always takes the same route through FIFOs, so its messages stay in
// order, which is the only ordering the shared bus this replaces provided.
interface NeighborMeshIfc#(numeric type width, numeric type height);
    interface Vector#(height, Vector#(width, Put#(PMUNocBits))) inject;
    interface Vector#(height, Vector#(width, Get#(PMUNocBits))) eject;
endinterface

(* synthesize *)
module mkPMUNocRouter#(UInt#(32) x, UInt#(32) y) (Router#(PMUNocBits));
    let r <- mkRouter(x, y);
    return r;
endmodule

module mkNeighborMesh(NeighborMeshIfc#(width, height));
    Vector#(height, Vector#(width, Router#(PMUNocBits))) routers = newVector;
    // As deep as the bus's destination queues: an endpoint that pauses briefly
    // does not back traffic into routers other pairs share.
    Vector#(height, Vector#(width, FIFOF#(PMUNocBits))) arrivals <- replicateM(replicateM(mkSizedFIFOF(8)));
    Vector#(height, Vector#(width, Put#(PMUNocBits))) injectors = newVector;

    for (Integer y = 0; y < valueOf(height); y = y + 1) begin
        for (Integer x = 0; x < valueOf(width); x = x + 1) begin
            routers[y][x] <- mkPMUNocRouter(fromInteger(x), fromInteger(y));
            rule eject_arrival;
                let flit <- routers[y][x].into_ext();
                arrivals[y][x].enq(flit.data);
            endrule
            injectors[y][x] = (interface Put;
                method Action put(PMUNocBits bits);
                    PMUNocMsg msg = unpack(bits);
                    routers[y][x].put_ext(Flit {
                        src_x: fromInteger(x), src_y: fromInteger(y),
                        x: extend(msg.hdr.target_x), y: extend(msg.hdr.target_y),
                        data: bits });
                endmethod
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

    interface inject = injectors;
    interface eject = map(map(toGet), arrivals);
endmodule

(* synthesize *)
module mkNeighborMesh_PMUGrid(NeighborMeshIfc#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT));
    let mesh <- mkNeighborMesh;
    return mesh;
endmodule
