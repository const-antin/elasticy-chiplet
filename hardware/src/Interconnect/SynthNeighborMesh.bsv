package SynthNeighborMesh;
import NeighborInterconnect::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import RWire::*;
import GetPut::*;
import CommitIfc::*;

`ifdef RTL_FREEZE
// Compile the real crossbar mesh in reusable 3x2 cells and a 3x1 bottom row.
// Receive-side readiness cuts alternate across the entire mesh, including
// cell seams. Neighbor inputs alternate BypassFIFO/PipelineFIFO without extra
// storage. The 3-wide cells alternate phase because their width is odd.
(* synthesize *)
module mkFreezeNeighborCell(NeighborMeshIfc#(3,2));
    let mesh <- mkNeighborMesh;
    return mesh;
endmodule
(* synthesize *)
module mkFreezeNeighborBottom(NeighborMeshIfc#(3,1));
    let mesh <- mkNeighborMesh;
    return mesh;
endmodule
(* synthesize *)
module mkFreezeNeighborCellOdd(NeighborMeshIfc#(3,2));
    let mesh <- mkNeighborMeshWithPhase(1);
    return mesh;
endmodule
(* synthesize *)
module mkFreezeNeighborBottomOdd(NeighborMeshIfc#(3,1));
    let mesh <- mkNeighborMeshWithPhase(1);
    return mesh;
endmodule
module mkFreezeNeighborLink#(SpillLane#(PMUNocBits) source, SpillLane#(PMUNocBits) target)(Empty);
    rule transfer;
        let accepted <- target.try_put(source.out.dataout);
        if (accepted) source.out.ack;
    endrule
endmodule
`endif

// Preserve a stable registered external transmit interface without tripling
// every internal cell seam's buffering.
module mkNeighborOuterEdge#(SpillLane#(PMUNocBits) raw)(SpillLane#(PMUNocBits));
    FIFOF#(PMUNocBits) tx <- mkPipelineFIFOF;
    PulseWire acked <- mkPulseWire;
    rule stage;
        tx.enq(raw.out.dataout);
        raw.out.ack;
    endrule
    rule retire (acked); tx.deq; endrule
    interface SendCommit out;
        method PMUNocBits dataout=tx.first;
        method Action ack; acked.send; endmethod
    endinterface
    method ActionValue#(Bool) try_put(PMUNocBits value);
        let accepted <- raw.try_put(value);
        return accepted;
    endmethod
endmodule

(* synthesize *)
module mkNeighborMesh_PMUGrid(NeighborMeshIfc#(NEIGHBOR_WIDTH,NEIGHBOR_HEIGHT));
`ifdef RTL_FREEZE
    Integer n = valueOf(GRID_N);
    Vector#(GRID_N,Vector#(GRID_N,NeighborMeshIfc#(3,2))) cells = newVector;
    Vector#(GRID_N,NeighborMeshIfc#(3,1)) bottom = newVector;
    for (Integer y=0;y<n;y=y+1) begin
        cells[y] = newVector;
        for (Integer x=0;x<n;x=x+1) begin
            if (x%2==0) cells[y][x] <- mkFreezeNeighborCell;
            else cells[y][x] <- mkFreezeNeighborCellOdd;
        end
    end
    for (Integer x=0;x<n;x=x+1) begin
        if (x%2==0) bottom[x] <- mkFreezeNeighborBottom;
        else bottom[x] <- mkFreezeNeighborBottomOdd;
    end
    for (Integer y=0;y<n;y=y+1) begin
        for (Integer x=0;x<n-1;x=x+1) begin
            for (Integer r=0;r<2;r=r+1) begin
                mkFreezeNeighborLink(cells[y][x].edge_right[r],cells[y][x+1].edge_left[r]);
                mkFreezeNeighborLink(cells[y][x+1].edge_left[r],cells[y][x].edge_right[r]);
            end
        end
    end
    for (Integer x=0;x<n;x=x+1) begin
        for (Integer y=0;y<n-1;y=y+1) begin
            for (Integer c=0;c<3;c=c+1) begin
                mkFreezeNeighborLink(cells[y][x].edge_bottom[c],cells[y+1][x].edge_top[c]);
                mkFreezeNeighborLink(cells[y+1][x].edge_top[c],cells[y][x].edge_bottom[c]);
            end
        end
        for (Integer c=0;c<3;c=c+1) begin
            mkFreezeNeighborLink(cells[n-1][x].edge_bottom[c],bottom[x].edge_top[c]);
            mkFreezeNeighborLink(bottom[x].edge_top[c],cells[n-1][x].edge_bottom[c]);
        end
        if (x<n-1) begin
            mkFreezeNeighborLink(bottom[x].edge_right[0],bottom[x+1].edge_left[0]);
            mkFreezeNeighborLink(bottom[x+1].edge_left[0],bottom[x].edge_right[0]);
        end
    end
    Vector#(NEIGHBOR_HEIGHT,Vector#(NEIGHBOR_WIDTH,Put#(PMUNocBits))) injected = newVector;
    Vector#(NEIGHBOR_HEIGHT,Vector#(NEIGHBOR_WIDTH,Get#(PMUNocBits))) arrived = newVector;
    Vector#(NEIGHBOR_HEIGHT,SpillLane#(PMUNocBits)) lefts = newVector;
    Vector#(NEIGHBOR_HEIGHT,SpillLane#(PMUNocBits)) rights = newVector;
    Vector#(NEIGHBOR_WIDTH,SpillLane#(PMUNocBits)) tops = newVector;
    Vector#(NEIGHBOR_WIDTH,SpillLane#(PMUNocBits)) bottoms = newVector;
    for (Integer y=0;y<valueOf(NEIGHBOR_HEIGHT);y=y+1) begin
        injected[y] = newVector;
        arrived[y] = newVector;
        for (Integer x=0;x<valueOf(NEIGHBOR_WIDTH);x=x+1) begin
            injected[y][x] = y<2*n ? cells[y/2][x/3].inject[y%2][x%3] : bottom[x/3].inject[0][x%3];
            arrived[y][x] = y<2*n ? cells[y/2][x/3].eject[y%2][x%3] : bottom[x/3].eject[0][x%3];
        end
        let l <- mkNeighborOuterEdge(y<2*n ? cells[y/2][0].edge_left[y%2] : bottom[0].edge_left[0]);
        let r <- mkNeighborOuterEdge(y<2*n ? cells[y/2][n-1].edge_right[y%2] : bottom[n-1].edge_right[0]);
        lefts[y]=l; rights[y]=r;
    end
    for (Integer x=0;x<valueOf(NEIGHBOR_WIDTH);x=x+1) begin
        let t <- mkNeighborOuterEdge(cells[0][x/3].edge_top[x%3]);
        let b <- mkNeighborOuterEdge(bottom[x/3].edge_bottom[x%3]);
        tops[x]=t; bottoms[x]=b;
    end
    interface inject = injected;
    interface eject = arrived;
    interface edge_left = lefts;
    interface edge_right = rights;
    interface edge_top = tops;
    interface edge_bottom = bottoms;
    method Action set_origin(PMUCoord x, PMUCoord y);
        for (Integer row=0;row<n;row=row+1)
            for (Integer col=0;col<n;col=col+1)
                cells[row][col].set_origin(x+fromInteger(3*col),y+fromInteger(2*row));
        for (Integer col=0;col<n;col=col+1)
            bottom[col].set_origin(x+fromInteger(3*col),y+fromInteger(2*n));
    endmethod
`else
    let mesh <- mkNeighborMesh;
    return mesh;
`endif
endmodule
endpackage
