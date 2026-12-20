import FIFOF::*;
import NeighborArbiter::*;
import RWire::*;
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
    interface SpillLane#(PMUReqDataBits)  req_data;
    interface SpillLane#(PMUAccumCompletionBits) accum_ack;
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

// Legal XY turns are structural so a single-entry queue's replacement-ready
// signal cannot depend on an impossible reverse/Y-to-X path.
function Bool legalNeighborTurn(Integer incoming, Integer outgoing);
    return incoming==4 || outgoing==4 ||
        (incoming==0 && outgoing==1) || (incoming==1 && outgoing==0) ||
        (incoming==2 && (outgoing==3 || outgoing==0 || outgoing==1)) ||
        (incoming==3 && (outgoing==2 || outgoing==0 || outgoing==1));
endfunction

function SpillLane#(PMUNocBits) neighborLane(FIFOF#(PMUNocBits) incoming,
                                            SendCommit#(PMUNocBits) outgoing);
    return interface SpillLane;
        interface out=outgoing;
        method ActionValue#(Bool) try_put(PMUNocBits value);
            if (incoming.notFull) incoming.enq(value);
            return incoming.notFull;
        endmethod
    endinterface;
endfunction

// Alternate normal 2-entry mkFIFOF and 1-entry mkPipelineFIFOF input queues in
// a checkerboard. mkFIFOF registers both forward data and backward readiness,
// breaking the combinational bypass path at every router while preserving 1
// flit/cycle throughput; mkPipelineFIFOF registers forward data with a single
// slot. The phase is an elaboration-time property, independent of runtime
// coordinate relocation. A 3-wide synthesis cell must flip phase in the next
// horizontal cell.
module mkNeighborMeshWithPhaseAndOrigin#(Integer phase, PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(width,height));
    Integer w=valueOf(width);
    Integer h=valueOf(height);
    Reg#(Bool) origin_overridden <- mkConfigReg(False);
    Reg#(PMUCoord) origin_x <- mkConfigReg(0);
    Reg#(PMUCoord) origin_y <- mkConfigReg(0);
    PMUCoord eff_origin_x = origin_overridden ? origin_x : init_x;
    PMUCoord eff_origin_y = origin_overridden ? origin_y : init_y;
    Vector#(height,Vector#(width,Vector#(5,FIFOF#(PMUNocBits)))) inputs = newVector;
    for (Integer y=0;y<h;y=y+1) begin
        inputs[y] = newVector;
        for (Integer x=0;x<w;x=x+1) begin
            inputs[y][x] = newVector;
            for (Integer d=0;d<5;d=d+1) begin
                if (d<4 && (x+y+phase)%2==0)
                    inputs[y][x][d] <- mkFIFOF;
                else
                    inputs[y][x][d] <- mkPipelineFIFOF;
            end
        end
    end
    Vector#(height,Vector#(width,FIFOF#(PMUNocBits))) arrivals <-
        replicateM(replicateM(mkPipelineFIFOF));
    Vector#(height,Vector#(width,Vector#(5,RWire#(PMUNocBits)))) heads <-
        replicateM(replicateM(replicateM(mkRWire)));
    Vector#(height,Vector#(width,Vector#(5,RWire#(UInt#(3))))) selected <-
        replicateM(replicateM(replicateM(mkRWire)));
    Vector#(height,Vector#(width,Vector#(5,RWire#(PMUNocBits)))) offers <-
        replicateM(replicateM(replicateM(mkRWire)));
    Vector#(height,Vector#(width,Vector#(5,PulseWire))) accepted <-
        replicateM(replicateM(replicateM(mkPulseWire)));
    Vector#(height,Vector#(width,Vector#(5,Reg#(UInt#(3))))) turn <-
        replicateM(replicateM(replicateM(mkConfigReg(0))));

    function UInt#(3) direction(Integer x,Integer y,PMUNocBits bits);
        PMUNocMsg msg=unpack(bits);
        PMUCoord rx=eff_origin_x+fromInteger(x);
        PMUCoord ry=eff_origin_y+fromInteger(y);
        return msg.hdr.target_x>rx ? 3 : msg.hdr.target_x<rx ? 2 :
               msg.hdr.target_y>ry ? 1 : msg.hdr.target_y<ry ? 0 : 4;
    endfunction

    Vector#(height,Vector#(width,Vector#(5,SendCommit#(PMUNocBits)))) outputs=newVector;
    Vector#(height,Vector#(width,Put#(PMUNocBits))) injected=newVector;
    for (Integer y=0;y<h;y=y+1) begin
        outputs[y]=newVector;
        injected[y]=newVector;
        for (Integer x=0;x<w;x=x+1) begin
            outputs[y][x]=newVector;
            injected[y][x]=toPut(inputs[y][x][4]);
            for (Integer i=0;i<5;i=i+1) begin
                rule snapshot;
                    heads[y][x][i].wset(inputs[y][x][i].first);
                endrule
                rule dequeue;
                    Bool take=False;
                    for (Integer o=0;o<5;o=o+1)
                        if (legalNeighborTurn(i,o))
                            take=take || (accepted[y][x][o] &&
                                selected[y][x][o].wget==tagged Valid fromInteger(i));
                    if (take) inputs[y][x][i].deq;
                endrule
            end
            rule arbitrate;
                Vector#(5,Maybe#(UInt#(3))) destinations=replicate(tagged Invalid);
                Vector#(5,UInt#(3)) pointers=newVector;
                for (Integer i=0;i<5;i=i+1) begin
                    pointers[i]=turn[y][x][i];
                    if (heads[y][x][i].wget matches tagged Valid .f) begin
                        let d=direction(x,y,f);
                        Bool legal=False;
                        for (Integer o=0;o<5;o=o+1)
                            if (legalNeighborTurn(i,o)) legal=legal || d==fromInteger(o);
                        if (!legal) begin
                            $display("FATAL PMU neighbor invalid XY turn x=%0d y=%0d in=%0d out=%0d",x,y,i,d);
                            $finish(1);
                        end else destinations[i]=tagged Valid d;
                    end
                end
                let grants=neighborGrants(destinations,pointers);
                for (Integer o=0;o<5;o=o+1)
                    if (grants[o] matches tagged Valid .i) selected[y][x][o].wset(i);
            endrule
            for (Integer o=0;o<5;o=o+1) begin
                rule select_payload (selected[y][x][o].wget matches tagged Valid .i);
                    Vector#(5,PMUNocBits) values=newVector;
                    for (Integer j=0;j<5;j=j+1) values[j]=fromMaybe(?,heads[y][x][j].wget);
                    offers[y][x][o].wset(values[i]);
                endrule
                rule rotate (accepted[y][x][o] &&& selected[y][x][o].wget matches tagged Valid .i);
                    turn[y][x][o]<=i==4 ? 0 : i+1;
                endrule
                outputs[y][x][o]=interface SendCommit;
                    method PMUNocBits dataout if (isValid(offers[y][x][o].wget));
                        return fromMaybe(?,offers[y][x][o].wget);
                    endmethod
                    method Action ack; accepted[y][x][o].send; endmethod
                endinterface;
            end
            rule eject_local;
                arrivals[y][x].enq(outputs[y][x][4].dataout);
                outputs[y][x][4].ack;
            endrule
            for (Integer d=0;d<4;d=d+1) begin
                Integer nx=x+(d==2 ? -1 : d==3 ? 1 : 0);
                Integer ny=y+(d==0 ? -1 : d==1 ? 1 : 0);
                Integer opposite=d%2==0 ? d+1 : d-1;
                if (nx>=0 && nx<w && ny>=0 && ny<h)
                    rule link;
                        inputs[ny][nx][opposite].enq(outputs[y][x][d].dataout);
                        outputs[y][x][d].ack;
                    endrule
            end
        end
    end
    Vector#(height,SpillLane#(PMUNocBits)) lefts=newVector, rights=newVector;
    Vector#(width,SpillLane#(PMUNocBits)) tops=newVector, bottoms=newVector;
    for (Integer y=0;y<h;y=y+1) begin
        lefts[y]=neighborLane(inputs[y][0][2],outputs[y][0][2]);
        rights[y]=neighborLane(inputs[y][w-1][3],outputs[y][w-1][3]);
    end
    for (Integer x=0;x<w;x=x+1) begin
        tops[x]=neighborLane(inputs[0][x][0],outputs[0][x][0]);
        bottoms[x]=neighborLane(inputs[h-1][x][1],outputs[h-1][x][1]);
    end
    interface inject=injected;
    interface eject=map(map(toGet),arrivals);
    interface edge_left=lefts;
    interface edge_right=rights;
    interface edge_top=tops;
    interface edge_bottom=bottoms;
    method Action set_origin(PMUCoord x,PMUCoord y); origin_overridden<=True; origin_x<=x; origin_y<=y; endmethod
endmodule

module mkNeighborMeshWithPhase#(Integer phase)(NeighborMeshIfc#(width,height));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(phase, 0, 0);
    return mesh;
endmodule

module mkNeighborMesh(NeighborMeshIfc#(width,height));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(0, 0, 0);
    return mesh;
endmodule
