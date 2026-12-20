package SynthNeighborMesh;
import NeighborInterconnect::*;
import Parameters::*;
import PMUTypes::*;
import Vector::*;
import FIFOF::*;
import SpecialFIFOs::*;
import GetPut::*;
import CommitIfc::*;

// Compile the crossbar mesh in reusable synthesized tiles rather than a single
// monolithic grid module. Neighbor inputs alternate mkFIFOF/mkPipelineFIFOF in
// a checkerboard across the entire mesh, including tile seams, breaking
// forward bypass paths at every router and bounding backward readiness. The
// 3-wide cells alternate phase horizontally because their width is odd. Each
// tile receives its local reset origin as a port parameter so the grid routes
// accurately immediately after reset and still supports runtime relocation via
// set_origin.
(* synthesize *)
module mkFreezeNeighborCell#(PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(3,2));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(0, init_x, init_y);
    return mesh;
endmodule
(* synthesize *)
module mkFreezeNeighborBottom#(PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(3,1));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(0, init_x, init_y);
    return mesh;
endmodule
(* synthesize *)
module mkFreezeNeighborCellOdd#(PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(3,2));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(1, init_x, init_y);
    return mesh;
endmodule
(* synthesize *)
module mkFreezeNeighborBottomOdd#(PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(3,1));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(1, init_x, init_y);
    return mesh;
endmodule
// 1x1 fallback tiles for non-3x2-aligned neighbor slices (e.g. 1x1 PMU-less nodes).
(* synthesize *)
module mkNeighborTile1x1#(PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(1,1));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(0, init_x, init_y);
    return mesh;
endmodule
(* synthesize *)
module mkNeighborTile1x1Odd#(PMUCoord init_x, PMUCoord init_y)(NeighborMeshIfc#(1,1));
    let mesh <- mkNeighborMeshWithPhaseAndOrigin(1, init_x, init_y);
    return mesh;
endmodule

module mkFreezeNeighborLink#(SpillLane#(PMUNocBits) source, SpillLane#(PMUNocBits) target)(Empty);
    rule transfer;
        let accepted <- target.try_put(source.out.dataout);
        if (accepted) source.out.ack;
    endrule
endmodule

// Preserve a stable registered external transmit interface without tripling
// every internal tile seam's buffering.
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
    Integer w = valueOf(NEIGHBOR_WIDTH);
    Integer h = valueOf(NEIGHBOR_HEIGHT);
    Bool use_cells = (w % 3 == 0) && (h >= 2);
    Integer cols = w / 3;
    Integer rows = h / 2;
    Bool has_bottom = (h % 2 == 1);

    Vector#(TDiv#(NEIGHBOR_HEIGHT, 2), Vector#(TDiv#(NEIGHBOR_WIDTH, 3), NeighborMeshIfc#(3,2))) cells = newVector;
    Vector#(TDiv#(NEIGHBOR_WIDTH, 3), NeighborMeshIfc#(3,1)) bottom = newVector;
    Vector#(NEIGHBOR_HEIGHT, Vector#(NEIGHBOR_WIDTH, NeighborMeshIfc#(1,1))) tiles = newVector;

    Vector#(NEIGHBOR_HEIGHT, Vector#(NEIGHBOR_WIDTH, Put#(PMUNocBits))) injected = newVector;
    Vector#(NEIGHBOR_HEIGHT, Vector#(NEIGHBOR_WIDTH, Get#(PMUNocBits))) arrived = newVector;
    Vector#(NEIGHBOR_HEIGHT, SpillLane#(PMUNocBits)) lefts = newVector;
    Vector#(NEIGHBOR_HEIGHT, SpillLane#(PMUNocBits)) rights = newVector;
    Vector#(NEIGHBOR_WIDTH, SpillLane#(PMUNocBits)) tops = newVector;
    Vector#(NEIGHBOR_WIDTH, SpillLane#(PMUNocBits)) bottoms = newVector;

    if (use_cells) begin
        for (Integer y = 0; y < rows; y = y + 1) begin
            cells[y] = newVector;
            for (Integer x = 0; x < cols; x = x + 1) begin
                PMUCoord ox = fromInteger(3 * x);
                PMUCoord oy = fromInteger(2 * y);
                if (x % 2 == 0) cells[y][x] <- mkFreezeNeighborCell(ox, oy);
                else cells[y][x] <- mkFreezeNeighborCellOdd(ox, oy);
            end
        end
        if (has_bottom) begin
            for (Integer x = 0; x < cols; x = x + 1) begin
                PMUCoord ox = fromInteger(3 * x);
                PMUCoord oy = fromInteger(2 * rows);
                if (x % 2 == 0) bottom[x] <- mkFreezeNeighborBottom(ox, oy);
                else bottom[x] <- mkFreezeNeighborBottomOdd(ox, oy);
            end
        end
        for (Integer y = 0; y < rows; y = y + 1) begin
            for (Integer x = 0; x < cols - 1; x = x + 1) begin
                for (Integer r = 0; r < 2; r = r + 1) begin
                    mkFreezeNeighborLink(cells[y][x].edge_right[r], cells[y][x+1].edge_left[r]);
                    mkFreezeNeighborLink(cells[y][x+1].edge_left[r], cells[y][x].edge_right[r]);
                end
            end
        end
        for (Integer x = 0; x < cols; x = x + 1) begin
            for (Integer y = 0; y < rows - 1; y = y + 1) begin
                for (Integer c = 0; c < 3; c = c + 1) begin
                    mkFreezeNeighborLink(cells[y][x].edge_bottom[c], cells[y+1][x].edge_top[c]);
                    mkFreezeNeighborLink(cells[y+1][x].edge_top[c], cells[y][x].edge_bottom[c]);
                end
            end
            if (has_bottom) begin
                for (Integer c = 0; c < 3; c = c + 1) begin
                    mkFreezeNeighborLink(cells[rows-1][x].edge_bottom[c], bottom[x].edge_top[c]);
                    mkFreezeNeighborLink(bottom[x].edge_top[c], cells[rows-1][x].edge_bottom[c]);
                end
                if (x < cols - 1) begin
                    mkFreezeNeighborLink(bottom[x].edge_right[0], bottom[x+1].edge_left[0]);
                    mkFreezeNeighborLink(bottom[x+1].edge_left[0], bottom[x].edge_right[0]);
                end
            end
        end
        for (Integer y = 0; y < h; y = y + 1) begin
            injected[y] = newVector;
            arrived[y] = newVector;
            for (Integer x = 0; x < w; x = x + 1) begin
                injected[y][x] = y < 2 * rows ? cells[y/2][x/3].inject[y%2][x%3] : bottom[x/3].inject[0][x%3];
                arrived[y][x] = y < 2 * rows ? cells[y/2][x/3].eject[y%2][x%3] : bottom[x/3].eject[0][x%3];
            end
            let l <- mkNeighborOuterEdge(y < 2 * rows ? cells[y/2][0].edge_left[y%2] : bottom[0].edge_left[0]);
            let r <- mkNeighborOuterEdge(y < 2 * rows ? cells[y/2][cols-1].edge_right[y%2] : bottom[cols-1].edge_right[0]);
            lefts[y] = l;
            rights[y] = r;
        end
        for (Integer x = 0; x < w; x = x + 1) begin
            let t <- mkNeighborOuterEdge(cells[0][x/3].edge_top[x%3]);
            let b <- mkNeighborOuterEdge(has_bottom ? bottom[x/3].edge_bottom[x%3] : cells[rows-1][x/3].edge_bottom[x%3]);
            tops[x] = t;
            bottoms[x] = b;
        end
    end else begin
        for (Integer y = 0; y < h; y = y + 1) begin
            tiles[y] = newVector;
            for (Integer x = 0; x < w; x = x + 1) begin
                PMUCoord ox = fromInteger(x);
                PMUCoord oy = fromInteger(y);
                if ((x + y) % 2 == 0) tiles[y][x] <- mkNeighborTile1x1(ox, oy);
                else tiles[y][x] <- mkNeighborTile1x1Odd(ox, oy);
            end
        end
        for (Integer y = 0; y < h; y = y + 1) begin
            for (Integer x = 0; x < w - 1; x = x + 1) begin
                mkFreezeNeighborLink(tiles[y][x].edge_right[0], tiles[y][x+1].edge_left[0]);
                mkFreezeNeighborLink(tiles[y][x+1].edge_left[0], tiles[y][x].edge_right[0]);
            end
        end
        for (Integer x = 0; x < w; x = x + 1) begin
            for (Integer y = 0; y < h - 1; y = y + 1) begin
                mkFreezeNeighborLink(tiles[y][x].edge_bottom[0], tiles[y+1][x].edge_top[0]);
                mkFreezeNeighborLink(tiles[y+1][x].edge_top[0], tiles[y][x].edge_bottom[0]);
            end
        end
        for (Integer y = 0; y < h; y = y + 1) begin
            injected[y] = newVector;
            arrived[y] = newVector;
            for (Integer x = 0; x < w; x = x + 1) begin
                injected[y][x] = tiles[y][x].inject[0][0];
                arrived[y][x] = tiles[y][x].eject[0][0];
            end
            let l <- mkNeighborOuterEdge(tiles[y][0].edge_left[0]);
            let r <- mkNeighborOuterEdge(tiles[y][w-1].edge_right[0]);
            lefts[y] = l;
            rights[y] = r;
        end
        for (Integer x = 0; x < w; x = x + 1) begin
            let t <- mkNeighborOuterEdge(tiles[0][x].edge_top[0]);
            let b <- mkNeighborOuterEdge(tiles[h-1][x].edge_bottom[0]);
            tops[x] = t;
            bottoms[x] = b;
        end
    end

    interface inject = injected;
    interface eject = arrived;
    interface edge_left = lefts;
    interface edge_right = rights;
    interface edge_top = tops;
    interface edge_bottom = bottoms;
    method Action set_origin(PMUCoord x, PMUCoord y);
        if (use_cells) begin
            for (Integer row = 0; row < rows; row = row + 1)
                for (Integer col = 0; col < cols; col = col + 1)
                    cells[row][col].set_origin(x + fromInteger(3 * col), y + fromInteger(2 * row));
            if (has_bottom)
                for (Integer col = 0; col < cols; col = col + 1)
                    bottom[col].set_origin(x + fromInteger(3 * col), y + fromInteger(2 * rows));
        end else begin
            for (Integer row = 0; row < h; row = row + 1)
                for (Integer col = 0; col < w; col = col + 1)
                    tiles[row][col].set_origin(x + fromInteger(col), y + fromInteger(row));
        end
    endmethod
endmodule
endpackage
