package NeighborMeshTest;
// Build with -D CHIPLET_GRID_N=2 (or wider): the seam test's chip-wide
// coordinates reach x = 5, beyond a GRID_N=1 PMU coordinate.
import Vector::*;
import BuildVector::*;
import GetPut::*;
import CommitIfc::*;
import FIFOF::*;
import PMUTypes::*;
import NeighborInterconnect::*;

// Four simultaneous 64-flit flows on a 3x3 neighbor mesh, all through the
// centre router: two cross there, one runs against the first, and one leaves
// the centre upward. No two flows share an input or an output at any router,
// so each must keep one flit per cycle; a router that serialises its outputs
// cannot. Every flit must also arrive once and in order.
typedef 4 Flows;
typedef 64 FlitsPerFlow;

(* synthesize *)
module mkNeighborMeshTest(Empty);
    NeighborMeshIfc#(3, 3) mesh <- mkNeighborMesh;
    Integer n = valueOf(FlitsPerFlow);
    // (source x, source y, destination x, destination y)
    function Vector#(4, Integer) flow(Integer f) = case (f)
        0: vec(0, 1, 2, 1);   // west to east through the centre
        1: vec(1, 0, 1, 2);   // top to bottom through the centre
        2: vec(2, 1, 0, 1);   // east to west, against flow 0
        default: vec(1, 1, 1, 0);  // centre upward, beside flow 1's descent
    endcase;

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(Flows, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Vector#(Flows, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(Flows, Reg#(UInt#(32))) first <- replicateM(mkReg(0));
    Vector#(Flows, Reg#(UInt#(32))) last <- replicateM(mkReg(0));

    rule tick;
        cycle <= cycle + 1;
        if (cycle > 2000) begin
            $display("FAIL neighbor mesh timeout");
            $finish(1);
        end
    endrule

    for (Integer f = 0; f < valueOf(Flows); f = f + 1) begin
        let path = flow(f);
        rule inject (sent[f] < fromInteger(n));
            // The payload tile carries the sequence number; unused Maybe
            // fields would not survive packing.
            PMUNocMsg msg = unpack(0);
            msg.body.data.t = unpack(zeroExtend(pack(sent[f])));
            msg.hdr = mkHdr(fromInteger(path[0]), fromInteger(path[1]),
                            fromInteger(path[2]), fromInteger(path[3]));
            mesh.inject[path[1]][path[0]].put(pack(msg));
            sent[f] <= sent[f] + 1;
        endrule
        rule arrive;
            let bits <- mesh.eject[path[3]][path[2]].get;
            PMUNocMsg msg = unpack(bits);
            UInt#(16) index = unpack(truncate(pack(msg.body.data.t)));
            if (msg.hdr.origin_x != fromInteger(path[0]) || msg.hdr.origin_y != fromInteger(path[1])
                    || index != received[f]) begin
                $display("FAIL flow %0d: flit %0d from (%0d,%0d) arrived as #%0d",
                         f, index, msg.hdr.origin_x, msg.hdr.origin_y, received[f]);
                $finish(1);
            end
            if (received[f] == 0) first[f] <= cycle;
            last[f] <= cycle;
            received[f] <= received[f] + 1;
        endrule
    end

    function Bool finished(Integer f) = received[f] == fromInteger(n);
    Vector#(Flows, Integer) flows = genVector;
    rule report (all(finished, flows));
        Bool ok = True;
        for (Integer f = 0; f < valueOf(Flows); f = f + 1) begin
            UInt#(32) span = last[f] - first[f] + 1;
            $display("flow %0d: %0d flits in %0d cycles", f, n, span);
            // Every flow here has its own inputs and outputs at each router.
            if (span > fromInteger(n + 2)) ok = False;
        end
        if (ok) $display("PASS neighbor mesh: all flows complete, ordered, one flit per cycle");
        else $display("FAIL neighbor mesh: a flow lost throughput");
        $finish(ok ? 0 : 1);
    endrule
endmodule
// Two 3x2 meshes side by side, B at chip-wide origin (3,0), joined by their
// facing edge lanes the way DAM lanes join nodes. Three flows cross the seam
// on separate directed links; each must arrive in order at one flit per cycle.
(* synthesize *)
module mkNeighborMeshSeamTest(Empty);
    NeighborMeshIfc#(3, 2) a <- mkNeighborMesh;
    NeighborMeshIfc#(3, 2) b <- mkNeighborMesh;
    Integer n = valueOf(FlitsPerFlow);
    Reg#(Bool) located <- mkReg(False);
    rule locate (!located);
        b.set_origin(3, 0);
        located <= True;
    endrule
    // Each direction of a lane buffers flits between the two sides, as the
    // DAM driver does between node processes: a node sends in one rule and
    // receives in another, never both halves of a link in one action.
    for (Integer y = 0; y < 2; y = y + 1) begin
        FIFOF#(PMUNocBits) east <- mkSizedFIFOF(2);
        FIFOF#(PMUNocBits) west <- mkSizedFIFOF(2);
        rule a_send (located);
            east.enq(a.edge_right[y].out.dataout);
            a.edge_right[y].out.ack;
        endrule
        rule b_receive;
            let accepted <- b.edge_left[y].try_put(east.first);
            if (accepted) east.deq;
        endrule
        rule b_send (located);
            west.enq(b.edge_left[y].out.dataout);
            b.edge_left[y].out.ack;
        endrule
        rule a_receive;
            let accepted <- a.edge_right[y].try_put(west.first);
            if (accepted) west.deq;
        endrule
    end
    // (source mesh, x, y, destination mesh, x, y), chip-wide coordinates.
    function Vector#(6, Integer) flow(Integer f) = case (f)
        0: vec(0, 0, 0, 1, 5, 1);   // east along row 0, then down in B
        1: vec(1, 4, 0, 0, 1, 1);   // west along row 0, then down in A
        default: vec(0, 2, 1, 1, 3, 1);  // straight across on row 1
    endcase;
    function NeighborMeshIfc#(3, 2) mesh(Integer m) = m == 0 ? a : b;
    function Integer slot(Integer m, Integer x) = m == 0 ? x : x - 3;

    Reg#(UInt#(32)) cycle <- mkReg(0);
    Vector#(3, Reg#(UInt#(16))) sent <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(16))) received <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) first <- replicateM(mkReg(0));
    Vector#(3, Reg#(UInt#(32))) last <- replicateM(mkReg(0));
    rule tick;
        cycle <= cycle + 1;
        if (cycle > 2000) begin
            $display("FAIL neighbor mesh seam timeout");
            $finish(1);
        end
    endrule
    for (Integer f = 0; f < 3; f = f + 1) begin
        let path = flow(f);
        rule inject (located && sent[f] < fromInteger(n));
            PMUNocMsg msg = unpack(0);
            msg.body.data.t = unpack(zeroExtend(pack(sent[f])));
            msg.hdr = mkHdr(fromInteger(path[1]), fromInteger(path[2]),
                            fromInteger(path[4]), fromInteger(path[5]));
            mesh(path[0]).inject[path[2]][slot(path[0], path[1])].put(pack(msg));
            sent[f] <= sent[f] + 1;
        endrule
        rule arrive;
            let bits <- mesh(path[3]).eject[path[5]][slot(path[3], path[4])].get;
            PMUNocMsg msg = unpack(bits);
            UInt#(16) index = unpack(truncate(pack(msg.body.data.t)));
            if (msg.hdr.origin_x != fromInteger(path[1]) || index != received[f]) begin
                $display("FAIL seam flow %0d: flit %0d from x=%0d arrived as #%0d",
                         f, index, msg.hdr.origin_x, received[f]);
                $finish(1);
            end
            if (received[f] == 0) first[f] <= cycle;
            last[f] <= cycle;
            received[f] <= received[f] + 1;
        endrule
    end
    function Bool finished(Integer f) = received[f] == fromInteger(n);
    Vector#(3, Integer) flows = genVector;
    rule report (all(finished, flows));
        Bool ok = True;
        for (Integer f = 0; f < 3; f = f + 1) begin
            UInt#(32) span = last[f] - first[f] + 1;
            $display("seam flow %0d: %0d flits in %0d cycles", f, n, span);
            if (span > fromInteger(n + 2)) ok = False;
        end
        if (ok) $display("PASS neighbor mesh seam: all flows complete, ordered, one flit per cycle");
        else $display("FAIL neighbor mesh seam: a flow lost throughput");
        $finish(ok ? 0 : 1);
    endrule
endmodule
endpackage
