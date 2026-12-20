`ifdef RTL_FREEZE
import Interconnect::*;
`ifndef HYBRID_VC
import VCInterconnect::*;
`endif
import NeighborInterconnect::*;
import SynthNeighborMesh::*;
import PMUSpillPort::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import BuildVector::*;
import FIFOF::*;
import Configs::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;
import Routing::*;
import SpecialFIFOs::*;
import FIFONto1::*;
import Connectable::*;
import StmtFSM::*;
import Reconfigurable_Any::*;
`ifndef RTL_FREEZE
import SerDesInstruction::*;
`else
import FreezeAXI::*;
import FreezeHostEndpoint::*;
import FreezeResourceCells::*;
`endif
import GetPut::*;
import DReg::*;
import ConfigReg::*;
import RWire::*;
import Parameters::*;
import CommitToFIFO::*;
import CommitIfc::*;
import HandshakeTypes::*;
`ifndef HYBRID_VC
import HandshakeFabricBridge::*;
`endif
import ModernHeteroSystemImports::*;
`ifdef NODE_LAYOUT
import NodeLayout::*;
`endif
`ifndef HYBRID_VC
import SynthInterconnect::*;
`endif
import SynthInvalidationArbiter::*;
import PMUTypes::*;
import OffChipCredit::*;
import AddressStream::*;
`ifdef HYBRID_VC
import HybridSystemFabric::*;
import HybridVCMesh::*;
import HybridVCTransportNode::*;
import HybridHandshakeFabricBridge::*;
`endif

// Includes the count header; keep DAM runtime instruction capacity in sync.
typedef 1024 NUM_MAX_INSTRUCTIONS;

interface ModernHeteroSystem;
    // One external memory connection per IO group, indexed like io_units.
    // Use SYNTHESIS or ADDRESS_STREAM_EXTERNAL_MEMORY to disable the file backend.
    interface Vector#(NUM_IO, Get#(AddressRequest)) memory_requests;
    interface Vector#(NUM_IO, Put#(Tile)) memory_responses;
    // A simulation node may be a slice of a chip. Its scheduler corner is
    // independent of its router origin. set_location retains whole-chip semantics.
`ifndef RTL_FREEZE
    method Action set_topology(UInt#(32) x, UInt#(32) y, UInt#(32) corner_x, UInt#(32) corner_y);
`endif
    method Action set_location(UInt#(32) x, UInt#(32) y);
`ifndef RTL_FREEZE
    method Location location;
`endif
`ifndef RTL_FREEZE
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
`else
    interface FreezeHostEndpoint host;
    interface Vector#(NUM_SPILL_ENDPOINTS, Vector#(4, FreezeAXIMaster)) pmu_memory;
    method Bool memory_pending;
    method Bool memory_error;
`endif
    method Action write_config(AnyGroupConfig cfg);
    method Action start();
    method Bool is_finished();
`ifndef RTL_FREEZE
    method Bool is_initialized;
    (* always_ready *)
    method Bool is_any_active;
    method Action print_all_pmu_stats();
`endif
`ifdef OFFCHIP_EXTERNAL_POOL
    // One chip cut into DAM nodes has ONE off-chip interface, but each node
    // instantiated its own token bucket, so aggregate bandwidth scaled with the
    // node count (GH #49). Here the node reports its clients' wants and consumes
    // grants arbitrated chip-wide. Client j is IO j for j < NUM_IO, else
    // PMU (j - NUM_IO), matching the local hub's numbering.
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_read_wants;
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_write_wants;
    method Action offchip_grants(Bit#(OFFCHIP_HUB_MAX_CLIENTS) reads,
                                 Bit#(OFFCHIP_HUB_MAX_CLIENTS) writes);
`endif
    // One chip cut into DAM nodes shares one PMU spill network. The node's
    // neighbor-grid origin and which sides have adjacent nodes (bit0 left,
    // bit1 right, bit2 top, bit3 bottom) arrive with the location.
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(4) peers);
`ifndef RTL_FREEZE
    interface Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_edge_left;
    interface Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_edge_right;
    interface Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_edge_top;
    interface Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_edge_bottom;
    // Cross-chip boundary edge ports (data + credit), re-exported from the interconnect
    // so mkMultiChipSystem can wire neighbor tiles through FIFOs.
`ifdef HYBRID_VC
    interface Vector#(HETERO_IC_HEIGHT, HybridMeshEdge) hybrid_edge_left;
    interface Vector#(HETERO_IC_HEIGHT, HybridMeshEdge) hybrid_edge_right;
    interface Vector#(HETERO_IC_WIDTH, HybridMeshEdge) hybrid_edge_top;
    interface Vector#(HETERO_IC_WIDTH, HybridMeshEdge) hybrid_edge_bottom;
`else
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(ChannelMessageBits)) data_edge_left;
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(ChannelMessageBits)) data_edge_right;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(ChannelMessageBits)) data_edge_top;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(ChannelMessageBits)) data_edge_bottom;
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(Credit)) credit_edge_left;
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(Credit)) credit_edge_right;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(Credit)) credit_edge_top;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(Credit)) credit_edge_bottom;
`endif
`endif
endinterface

Integer n_io  = valueOf(NUM_IO);
Integer n_cu  = valueOf(NUM_CU);
Integer n_mmu = valueOf(NUM_MMU);
Integer n_pmu = valueOf(NUM_PMU);
Integer n_ports = valueOf(NUM_PORTS);
Integer n_resources = valueOf(NUM_RESOURCES);

// x_off/y_off place this tile into the larger multi-chip absolute coordinate grid.
// Interconnect array indices stay local (0..width/height-1); unit identities, bridge
// locations, scheduler reconfig targets, and router coordinates are all absolute.
(* synthesize *)
module mkModernHeteroSystem #(UInt#(32) x_off, UInt#(32) y_off) (ModernHeteroSystem);

    Reg#(Bool) location_set <- mkReg(False);
    Reg#(Maybe#(Location)) runtime_location <- mkConfigReg(tagged Invalid);

`ifndef NODE_LAYOUT
    Integer n = valueOf(GRID_N);
`endif

    // Add the chip offset to a locally-computed coordinate to get its absolute coordinate.
    function XLoc abs_x(XLoc lx) = lx + truncate(x_off);
    function YLoc abs_y(YLoc ly) = ly + truncate(y_off);
    Integer n_io  = valueOf(NUM_IO);
    Integer n_cu  = valueOf(NUM_CU);
    Integer n_mu  = valueOf(NUM_MU);
    Integer n_mmu = valueOf(NUM_MMU);
    Integer n_pmu = valueOf(NUM_PMU);
    Integer n_ports = valueOf(NUM_PORTS);
    Integer n_resources = valueOf(NUM_RESOURCES);
    Integer n_oci = valueOf(OFFCHIP_CREDIT_CLIENTS);

`ifdef HYBRID_VC
`ifndef RTL_FREEZE
    HybridSystemFabric hybrid_interconnect <- mkHybridSystemFabric(Location{x:truncate(x_off),y:truncate(y_off)});
`endif
`else
    VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS) vc_interconnect <- mkVCInterconnect_ModernHeteroSystem(x_off, y_off);
`endif
    NeighborMeshIfc#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT) noc_mesh <- mkNeighborMesh_PMUGrid;
`ifndef RTL_FREEZE
    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;
`endif

`ifndef RTL_FREEZE
    Reg#(Bool) rg_act_inject <- mkDReg(False);
    Reg#(Bool) rg_act_egress_io <- mkDReg(False);
    Reg#(Bool) rg_act_egress_pmu <- mkDReg(False);
    Reg#(Bool) rg_act_egress_mmu <- mkDReg(False);
    Reg#(Bool) rg_act_egress_cu <- mkDReg(False);

`endif
`ifndef RTL_FREEZE
    // Shared off-chip credits: sample IO+PMU wants each cycle; arbiter debits pools and drives grants.
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) oc_rd_want <- replicateM(mkConfigReg(False));
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) oc_wr_want <- replicateM(mkConfigReg(False));

    function Bool fnOcReadWant(UInt#(8) j);
        Bool b = False;
        for (Integer x = 0; x < valueOf(OFFCHIP_HUB_MAX_CLIENTS); x = x + 1)
            if (j == fromInteger(x))
                b = readReg(oc_rd_want[x]);
        return b;
    endfunction
    function Bool fnOcWriteWant(UInt#(8) j);
        Bool wb = False;
        for (Integer x = 0; x < valueOf(OFFCHIP_HUB_MAX_CLIENTS); x = x + 1)
            if (j == fromInteger(x))
                wb = readReg(oc_wr_want[x]);
        return wb;
    endfunction
    function UInt#(32) fnOcReadCost(UInt#(8) j);
        return fromInteger(valueOf(OFFCHIP_READ_BURST_CREDITS));
    endfunction
    function UInt#(32) fnOcWriteCost(UInt#(8) j);
        return fromInteger(valueOf(OFFCHIP_WRITE_OC_TILE_CREDITS));
    endfunction

`ifdef OFFCHIP_EXTERNAL_POOL
    // Grants land one cycle after the wants that earned them, which is inside
    // the latency the local hub already had: it samples wants into ConfigRegs
    // and publishes grants through more ConfigRegs, so want->grant was never
    // same-cycle here either.
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) ext_rd_grant <- replicateM(mkConfigReg(False));
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) ext_wr_grant <- replicateM(mkConfigReg(False));
    function Bool ocReadGranted(Integer j) = readReg(ext_rd_grant[j]);
    function Bool ocWriteGranted(Integer j) = readReg(ext_wr_grant[j]);
`else
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiArbiter(
        n_oci,
        fromInteger(valueOf(OFFCHIP_READ_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_WRITE_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_READ_BUCKET_MAX)),
        fromInteger(valueOf(OFFCHIP_WRITE_BUCKET_MAX)),
        fnOcReadWant,
        fnOcReadCost,
        fnOcWriteWant,
        fnOcWriteCost
    );
    function Bool ocReadGranted(Integer j) = oc_hub.read_granted(fromInteger(j));
    function Bool ocWriteGranted(Integer j) = oc_hub.write_granted(fromInteger(j));
`endif

`endif
`ifdef NODE_LAYOUT
    // Grid positions read from the design's tile map (designs/emit_bsv.py).
    // These are local to the node; set_location adds the chip-wide offset, so
    // one compiled class serves every mesh position with the same local shape.
    function XLoc io_x(Integer i)   = fromInteger(layout_io_x(i));
    function YLoc io_y(Integer i)   = fromInteger(layout_io_y(i));
    function XLoc mmu_x(Integer i)  = fromInteger(layout_mmu_x(i));
    function YLoc mmu_y(Integer i)  = fromInteger(layout_mmu_y(i));
    function XLoc mu_x(Integer i)   = fromInteger(layout_mu_x(i));
    function YLoc mu_y(Integer i)   = fromInteger(layout_mu_y(i));
    function XLoc cu_x(Integer i)   = fromInteger(layout_cu_x(i));
    function YLoc cu_y(Integer i)   = fromInteger(layout_cu_y(i));
    // PMU index order follows the neighbour mesh row-major, so that the
    // (i % NUM_PMUS_X, i / NUM_PMUS_X) arithmetic below still names the right
    // mesh cell; designs/emit_bsv.py enforces that ordering.
    function XLoc pmu_gx(Integer i) = fromInteger(layout_pmu_x(i));
    function YLoc pmu_gy(Integer i) = fromInteger(layout_pmu_y(i));
`else
    // Grid position helpers (derived from GRID_N)
    function XLoc io_x(Integer i);
        if (i < n)       return fromInteger(2*i + 1);
        else if (i < 2*n) return 0;
        else              return fromInteger(2*(i - 2*n) + 1);
    endfunction
    function YLoc io_y(Integer i);
        if (i < n)        return 0;
        else if (i < 2*n) return fromInteger(2*(i - n) + 1);
        else              return fromInteger(2*n + 1);
    endfunction

    function XLoc mmu_x(Integer i);  return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mmu_y(Integer i);  return fromInteger(2*(i / n) + 1);  endfunction

    function XLoc mu_x(Integer i);   return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction

    function XLoc cu_x(Integer i);   return fromInteger(2*(i % n) + 2);  endfunction
    function YLoc cu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction
`endif

    // Memory-neighbor coordinates never change compiler placement coordinates.
`ifdef NODE_LAYOUT
    function Integer spill_x(Integer e) = layout_neighbor_endpoint_x(e);
    function Integer spill_y(Integer e) = layout_neighbor_endpoint_y(e);
    function Integer spill_slot(Integer x, Integer y) = layout_neighbor_slot_endpoint(y * valueOf(NEIGHBOR_WIDTH) + x);
    function Bit#(4) spill_flags(Integer e) = fromInteger(layout_neighbor_flags(e));
    function Bit#(4) spill_cross_flags(Integer e) = fromInteger(layout_neighbor_cross_flags(e));
`else
    // Each MMU and its PMUs form a 3x2 cell, A B P0 / C P1 . , mirroring the
    // tiles: P0 east of the MMU, P1 south of it, the MMU's buffers together.
    // The bottom row's extra PMU sits under P1. Same map as neighbor_topology.
    function Integer spill_x(Integer e);
        if (e < valueOf(NUM_PMU)) begin
            Integer y = e / valueOf(NUM_PMUS_X);
            return 3 * (e % valueOf(NUM_PMUS_X)) + ((y % 2 == 0 && y < 2 * n) ? 2 : 1);
        end else begin
            Integer m = (e - valueOf(NUM_PMU)) / 3;
            Integer b = (e - valueOf(NUM_PMU)) % 3;
            return 3 * (m % n) + (b == 1 ? 1 : 0);
        end
    endfunction
    function Integer spill_y(Integer e);
        if (e < valueOf(NUM_PMU)) return e / valueOf(NUM_PMUS_X);
        else begin
            Integer m = (e - valueOf(NUM_PMU)) / 3;
            Integer b = (e - valueOf(NUM_PMU)) % 3;
            return 2 * (m / n) + (b == 2 ? 1 : 0);
        end
    endfunction
    function Integer spill_slot(Integer x, Integer y);
        Integer found = -1;
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
            if (spill_x(e) == x && spill_y(e) == y) found = e;
        return found;
    endfunction
    function Bit#(4) spill_flags(Integer e);
        Integer x = spill_x(e); Integer y = spill_y(e);
        return {pack(x + 1 < valueOf(NEIGHBOR_WIDTH) && spill_slot(x+1,y) >= 0),
                pack(x > 0 && spill_slot(x-1,y) >= 0),
                pack(y > 0 && spill_slot(x,y-1) >= 0),
                pack(y + 1 < valueOf(NEIGHBOR_HEIGHT) && spill_slot(x,y+1) >= 0)};
    endfunction
    // Chiplets and GRID_N builds keep a node-local spill network.
    function Bit#(4) spill_cross_flags(Integer e) = 0;
`endif

`ifdef RTL_FREEZE
    Vector#(NUM_IO,FreezeIOCell) io_cells = newVector;
`endif
    // IO units (off-chip credit client ids 0 .. n_io-1)
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
`ifdef RTL_FREEZE
        if ((io_x(fromInteger(i))+io_y(fromInteger(i)))%2==0) begin
            io_cells[i] <- mkFreezeIOCell(Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) });
        end else begin
            io_cells[i] <- mkFreezeIOCellBypass(Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) });
        end
        io_units[i] = io_cells[i].unit;
`else
        io_units[i] <- mkReconfigurableIO_3META(Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) });
`endif
    end

`ifdef RTL_FREEZE
    Vector#(NUM_CU,FreezeCUCell) cu_cells = newVector;
`endif
    // CU (Compute) units
    Vector#(NUM_CU, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
`ifdef RTL_FREEZE
        if ((cu_x(fromInteger(i))+cu_y(fromInteger(i)))%2==0) begin
            cu_cells[i] <- mkFreezeCUCell(Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) });
        end else begin
            cu_cells[i] <- mkFreezeCUCellBypass(Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) });
        end
        compute_units[i] = cu_cells[i].unit;
`else
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) });
`endif
    end

`ifdef RTL_FREEZE
    Vector#(NUM_MMU,FreezeMMUCell) mmu_cells = newVector;
`endif
    // MMU (Matmul) units
    Vector#(NUM_MMU, ReconfigurableMATMUL_2BUF_1BUF) matmul_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) begin
        Vector#(3, Location) memory_locations = newVector;
        Vector#(3, Bit#(4)) memory_flags = newVector;
        for (Integer b = 0; b < 3; b = b + 1) begin
            Integer e = valueOf(NUM_PMU) + 3*i + b;
            memory_locations[b] = Location {x: fromInteger(spill_x(e)), y: fromInteger(spill_y(e))};
            memory_flags[b] = spill_flags(e);
        end
`ifdef RTL_FREEZE
        if ((mmu_x(fromInteger(i))+mmu_y(fromInteger(i)))%2==0) begin
            mmu_cells[i] <- mkFreezeMMUCell(
                Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) },
                memory_locations, memory_flags);
        end else begin
            mmu_cells[i] <- mkFreezeMMUCellBypass(
                Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) },
                memory_locations, memory_flags);
        end
        matmul_units[i] = mmu_cells[i].unit;
`else
        matmul_units[i] <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(
            Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) },
            memory_locations, memory_flags);
`endif
    end

`ifdef RTL_FREEZE
    Vector#(NUM_PMU,FreezePMUCell) pmu_cells = newVector;
`endif
    // PMU units
    Vector#(NUM_PMU, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
`ifdef RTL_FREEZE
        if ((pmu_gx(fromInteger(i))+pmu_gy(fromInteger(i)))%2==0) begin
            pmu_cells[i] <- mkFreezePMUCell(
                Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) },
                Location { x: fromInteger(spill_x(i)), y: fromInteger(spill_y(i)) },
                spill_flags(i));
        end else begin
            pmu_cells[i] <- mkFreezePMUCellBypass(
                Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) },
                Location { x: fromInteger(spill_x(i)), y: fromInteger(spill_y(i)) },
                spill_flags(i));
        end
        pmu_units[i] = pmu_cells[i].unit;
`else
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(
            Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) },
            Location { x: fromInteger(spill_x(i)), y: fromInteger(spill_y(i)) },
            spill_flags(i));
`endif
    end
`ifdef RTL_FREEZE
    let host_node <- mkHybridSystemTransportNode(Location{x:abs_x(0),y:abs_y(0)});
    FreezeHostEndpoint freeze_host <- mkFreezeHostEndpoint(host_node,location_set);
    Vector#(HETERO_IC_HEIGHT,Vector#(HETERO_IC_WIDTH,
        HybridSystemMeshNode)) freeze_nodes = newVector;
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        freeze_nodes[y]=newVector;
        for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1) begin
            Integer io=-1; Integer cu=-1; Integer mmu=-1; Integer pmu=-1;
            for(Integer i=0;i<valueOf(NUM_IO);i=i+1)
                if(io_x(i)==fromInteger(x) && io_y(i)==fromInteger(y)) io=i;
            for(Integer i=0;i<valueOf(NUM_CU);i=i+1)
                if(cu_x(i)==fromInteger(x) && cu_y(i)==fromInteger(y)) cu=i;
            for(Integer i=0;i<valueOf(NUM_MMU);i=i+1)
                if(mmu_x(i)==fromInteger(x) && mmu_y(i)==fromInteger(y)) mmu=i;
            for(Integer i=0;i<valueOf(NUM_PMU);i=i+1)
                if(pmu_gx(fromInteger(i))==fromInteger(x) && pmu_gy(fromInteger(i))==fromInteger(y)) pmu=i;
            if(io>=0) freeze_nodes[y][x]=io_cells[io].transport;
            else if(cu>=0) freeze_nodes[y][x]=cu_cells[cu].transport;
            else if(mmu>=0) freeze_nodes[y][x]=mmu_cells[mmu].transport;
            else if(pmu>=0) freeze_nodes[y][x]=pmu_cells[pmu].transport;
            else if(x==0 && y==0) freeze_nodes[y][x]=meshNode(host_node);
            else begin
                HybridTransportNode#(HybridSystemSourceSlots) empty_node;
                if ((x+y)%2==0) empty_node <- mkHybridSystemTransportNode(
                    Location{x:abs_x(fromInteger(x)),y:abs_y(fromInteger(y))});
                else empty_node <- mkHybridSystemTransportNodeBypass(
                    Location{x:abs_x(fromInteger(x)),y:abs_y(fromInteger(y))});
                freeze_nodes[y][x]=meshNode(empty_node);
            end
        end
    end
    HybridSystemMeshFabric hybrid_interconnect <- mkHybridSystemFabricWithNodes(freeze_nodes);
`endif
`ifdef RTL_FREEZE
    // Legacy always-enabled credit inputs remain in group interfaces. External
    // adapters ignore these in freeze mode; satisfy the pins without a hub.
    for(Integer i=0;i<valueOf(NUM_IO);i=i+1) begin
        rule freeze_io_credit_tieoff;
            io_units[i].offchip_read_credit_grant(False);
            io_units[i].offchip_write_credit_grant(False);
        endrule
    end
    for(Integer i=0;i<valueOf(NUM_PMU);i=i+1) begin
        rule freeze_pmu_credit_tieoff;
            pmu_units[i].offchip_read_credit_grant(False);
            pmu_units[i].offchip_write_credit_grant(False);
        endrule
    end
`endif
    Vector#(NUM_SPILL_ENDPOINTS, PMUSpillEndpoint) spill_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1)
        spill_units[i] = pmu_units[i].spill_port;
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1)
        for (Integer b = 0; b < 3; b = b + 1)
            spill_units[valueOf(NUM_PMU) + 3*i + b] = matmul_units[i].spill_ports[b];

`ifndef RTL_FREEZE
    // One rule per client: sampling all wants in a single rule makes BSC schedule/codegen a
    // cross-product across every PMU (huge VP muxes, multi-GB compile RAM).
    // No fire_when_enabled on samples: they write oc_*_want; offchip_credit_arb reads it —
    // fire_when_enabled on samples can starve the arb (grants stuck, IO/PMU credit-gated).
    for (Integer j = 0; j < n_io; j = j + 1) begin
        rule oc_sample_io_offchip_want;
            oc_rd_want[j] <= io_units[j].offchip_read_credit_wanted();
            oc_wr_want[j] <= io_units[j].offchip_write_credit_wanted();
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule oc_sample_pmu_offchip_want;
            oc_rd_want[n_io + i] <= pmu_units[i].offchip_read_credit_wanted();
            oc_wr_want[n_io + i] <= pmu_units[i].offchip_write_credit_wanted();
        endrule
    end
    // Three embedded PMUs share one external credit client per MMU. Fair
    // local selection preserves the existing eight-client DAM grant envelope.
    for (Integer m = 0; m < n_mmu; m = m + 1) begin
        Reg#(UInt#(2)) read_rr <- mkReg(0);
        Reg#(UInt#(2)) write_rr <- mkReg(0);
        rule oc_sample_mmu_offchip_want;
            Bool rd = False; Bool wr = False;
            for (Integer b = 0; b < 3; b = b + 1) begin
                rd = rd || matmul_units[m].spill_ports[b].offchip_read_credit_wanted();
                wr = wr || matmul_units[m].spill_ports[b].offchip_write_credit_wanted();
            end
            oc_rd_want[n_io+n_pmu+m] <= rd;
            oc_wr_want[n_io+n_pmu+m] <= wr;
        endrule
        rule oc_drive_mmu_grants;
            Bool rd_found = False; Bool wr_found = False;
            UInt#(2) rd_choice = 0; UInt#(2) wr_choice = 0;
            for (Integer offset = 0; offset < 3; offset = offset + 1) begin
                UInt#(3) ri = zeroExtend(read_rr) + fromInteger(offset);
                UInt#(3) wi = zeroExtend(write_rr) + fromInteger(offset);
                if (ri >= 3) ri = ri - 3;
                if (wi >= 3) wi = wi - 3;
                for (Integer b = 0; b < 3; b = b + 1) begin
                    if (!rd_found && ri == fromInteger(b) && matmul_units[m].spill_ports[b].offchip_read_credit_wanted()) begin
                        rd_found = True; rd_choice = fromInteger(b);
                    end
                    if (!wr_found && wi == fromInteger(b) && matmul_units[m].spill_ports[b].offchip_write_credit_wanted()) begin
                        wr_found = True; wr_choice = fromInteger(b);
                    end
                end
            end
            Bool rg = ocReadGranted(n_io+n_pmu+m) && rd_found;
            Bool wg = ocWriteGranted(n_io+n_pmu+m) && wr_found;
            for (Integer b = 0; b < 3; b = b + 1) begin
                matmul_units[m].spill_ports[b].offchip_read_credit_grant(rg && rd_choice == fromInteger(b));
                matmul_units[m].spill_ports[b].offchip_write_credit_grant(wg && wr_choice == fromInteger(b));
            end
            if (rg) read_rr <= rd_choice == 2 ? 0 : rd_choice + 1;
            if (wg) write_rr <= wr_choice == 2 ? 0 : wr_choice + 1;
        endrule
    end
    // Slots [n_oci .. OFFCHIP_HUB_MAX_CLIENTS) stay False (Reg reset). Do not add per-index
    // clear rules: each would write oc_*_want and conflict with offchip_credit_arb reading
    // the full vector — dozens of fire_when_enabled clears starve the arbiter (grants stuck
    // false; IO read path never opens in sim).

    for (Integer i = 0; i < n_io; i = i + 1) begin
        rule oc_drive_io_grants;
            io_units[i].offchip_read_credit_grant(ocReadGranted(i));
            io_units[i].offchip_write_credit_grant(ocWriteGranted(i));
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule oc_drive_pmu_grants;
            pmu_units[i].offchip_read_credit_grant(ocReadGranted(n_io + i));
            pmu_units[i].offchip_write_credit_grant(ocWriteGranted(n_io + i));
        endrule
    end

    Reg#(UInt#(64)) oc_cnt_rd_stall <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_wr_stall <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_rd_grant <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_wr_grant <- mkReg(0);
    Reg#(UInt#(32)) oc_mon_cc <- mkReg(0);
    rule oc_credit_monitor;
        oc_mon_cc <= oc_mon_cc + 1;
        UInt#(64) rd_s = 0; UInt#(64) wr_s = 0;
        UInt#(64) rd_g = 0; UInt#(64) wr_g = 0;
        for (Integer j = 0; j < n_oci; j = j + 1) begin
            Bool rw = readReg(oc_rd_want[j]);
            Bool ww = readReg(oc_wr_want[j]);
            Bool rg = ocReadGranted(j);
            Bool wg = ocWriteGranted(j);
            if (rw && !rg) rd_s = rd_s + 1;
            if (ww && !wg) wr_s = wr_s + 1;
            if (rg) rd_g = rd_g + 1;
            if (wg) wr_g = wr_g + 1;
        end
        oc_cnt_rd_stall <= oc_cnt_rd_stall + rd_s;
        oc_cnt_wr_stall <= oc_cnt_wr_stall + wr_s;
        oc_cnt_rd_grant <= oc_cnt_rd_grant + rd_g;
        oc_cnt_wr_grant <= oc_cnt_wr_grant + wr_g;
        if (oc_mon_cc % 1024 == 0)
            $display("[OC_CREDIT] cc=%0d rd_grants=%0d rd_stalls=%0d wr_grants=%0d wr_stalls=%0d",
                oc_mon_cc, oc_cnt_rd_grant, oc_cnt_rd_stall, oc_cnt_wr_grant, oc_cnt_wr_stall);
    endrule

    // Wire units into the VC interconnect through per-(unit,port) handshake bridges.
    // Each bridge carries data transparently and additionally injects/intercepts the
    // handshake request/response control packets over the fabric (see mkHandshakeFabricBridge).
`endif
`ifdef HYBRID_VC
`ifndef RTL_FREEZE
    Vector#(NUM_IO, Vector#(NUM_PORTS, HybridHandshakeBridge)) io_bridges = newVector;
    Vector#(NUM_CU, Vector#(NUM_PORTS, HybridHandshakeBridge)) cu_bridges = newVector;
    Vector#(NUM_MMU, Vector#(NUM_PORTS, HybridHandshakeBridge)) mmu_bridges = newVector;
    Vector#(NUM_PMU, Vector#(NUM_PORTS, HybridHandshakeBridge)) pmu_bridges = newVector;
    for(Integer i=0; i<valueOf(NUM_IO); i=i+1) begin
        Location loc=Location{x:abs_x(io_x(i)),y:abs_y(io_y(i))};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            io_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                io_units[i].sends[p],io_units[i].recvs[p],io_units[i].public_output_handshakes[p],
                io_units[i].get_port_responses[p],io_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[io_y(i)][io_x(i)].sources[p],
                hybrid_interconnect.nodes[io_y(i)][io_x(i)].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && io_bridges[i][p].idle;
            io_units[i].transport_idle(idle);
        endrule
    end
    for(Integer i=0; i<valueOf(NUM_CU); i=i+1) begin
        Location loc=Location{x:abs_x(cu_x(i)),y:abs_y(cu_y(i))};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            cu_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                compute_units[i].sends[p],compute_units[i].recvs[p],compute_units[i].public_output_handshakes[p],
                compute_units[i].get_port_responses[p],compute_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[cu_y(i)][cu_x(i)].sources[p],
                hybrid_interconnect.nodes[cu_y(i)][cu_x(i)].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && cu_bridges[i][p].idle;
            compute_units[i].transport_idle(idle);
        endrule
    end
    for(Integer i=0; i<valueOf(NUM_MMU); i=i+1) begin
        Location loc=Location{x:abs_x(mmu_x(i)),y:abs_y(mmu_y(i))};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            mmu_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                matmul_units[i].sends[p],matmul_units[i].recvs[p],matmul_units[i].public_output_handshakes[p],
                matmul_units[i].get_port_responses[p],matmul_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[mmu_y(i)][mmu_x(i)].sources[p],
                hybrid_interconnect.nodes[mmu_y(i)][mmu_x(i)].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && mmu_bridges[i][p].idle;
            matmul_units[i].transport_idle(idle);
        endrule
    end
    for(Integer i=0; i<valueOf(NUM_PMU); i=i+1) begin
        XLoc x=pmu_gx(fromInteger(i)); YLoc y=pmu_gy(fromInteger(i));
        Location loc=Location{x:abs_x(x),y:abs_y(y)};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            pmu_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                pmu_units[i].sends[p],pmu_units[i].recvs[p],pmu_units[i].public_output_handshakes[p],
                pmu_units[i].get_port_responses[p],pmu_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[y][x].sources[p],hybrid_interconnect.nodes[y][x].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && pmu_bridges[i][p].idle;
            pmu_units[i].transport_idle(idle);
        endrule
    end
`endif
`ifndef RTL_FREEZE
    // Metadata snapshots count committed arrivals, including identical payloads.
    // A stalled flit never changes these counters and cannot mask a deadlock.
    Vector#(HETERO_IC_HEIGHT,Vector#(HETERO_IC_WIDTH,PulseWire)) hybrid_progress <- replicateM(replicateM(mkPulseWire));
    for(Integer y=0; y<valueOf(HETERO_IC_HEIGHT); y=y+1)
        for(Integer x=0; x<valueOf(HETERO_IC_WIDTH); x=x+1) begin
            Vector#(NUM_PORTS,Reg#(HybridDeliveryStats)) previous <- replicateM(mkReg(unpack(0)));
            rule detect_hybrid_progress;
                Bool changed=False;
                for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
                    let now=hybrid_interconnect.nodes[y][x].delivered(fromInteger(p));
                    previous[p]<=now;
                    changed=changed || now!=previous[p];
                end
                if(changed) hybrid_progress[y][x].send;
            endrule
        end
    rule collect_hybrid_progress;
        Bool changed=False;
        for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1)
            for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1)
                changed=changed || hybrid_progress[y][x];
        if(changed) rg_act_inject<=True;
    endrule
`endif
`else
    Vector#(NUM_IO, Vector#(NUM_PORTS, HandshakeFabricBridge)) io_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1) begin
        io_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            io_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                io_units[i].sends[p], io_units[i].recvs[p],
                io_units[i].public_output_handshakes, io_units[i].get_port_responses[p],
                vc_interconnect.recv[io_y(fromInteger(i))][io_x(fromInteger(i))][p],
                vc_interconnect.get[io_y(fromInteger(i))][io_x(fromInteger(i))][p],
                vc_interconnect.get_ctrl[io_y(fromInteger(i))][io_x(fromInteger(i))][p]);
        end
    end
    Vector#(NUM_CU, Vector#(NUM_PORTS, HandshakeFabricBridge)) cu_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1) begin
        cu_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            cu_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                compute_units[i].sends[p], compute_units[i].recvs[p],
                compute_units[i].public_output_handshakes, compute_units[i].get_port_responses[p],
                vc_interconnect.recv[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p],
                vc_interconnect.get[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p],
                vc_interconnect.get_ctrl[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p]);
        end
    end
    Vector#(NUM_MMU, Vector#(NUM_PORTS, HandshakeFabricBridge)) mmu_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1) begin
        mmu_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mmu_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                matmul_units[i].sends[p], matmul_units[i].recvs[p],
                matmul_units[i].public_output_handshakes, matmul_units[i].get_port_responses[p],
                vc_interconnect.recv[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p],
                vc_interconnect.get[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p],
                vc_interconnect.get_ctrl[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p]);
        end
    end
    Vector#(NUM_PMU, Vector#(NUM_PORTS, HandshakeFabricBridge)) pmu_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
        pmu_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            pmu_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                pmu_units[i].sends[p], pmu_units[i].recvs[p],
                pmu_units[i].public_output_handshakes, pmu_units[i].get_port_responses[p],
                vc_interconnect.recv[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p],
                vc_interconnect.get[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p],
                vc_interconnect.get_ctrl[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p]);
        end
    end

    // IC activity probes for deadlock detection: activity = a port's observable
    // state CHANGED since the last cycle, not mere flit presence (a flit parked
    // at a blocked egress port -- GH #2's stuck MMU-bound data -- presents the
    // same value forever and would read as permanently "active", defeating the
    // watchdog). Every unit/port of every type is covered, not just index 0:
    // sampling only unit-index-0 previously let a placement that simply never
    // routes any live stream through that one tile go dark to the watchdog for
    // its whole steady-state run, even while the rest of the fabric was
    // genuinely still making progress (the tc=1024 false "DEADLOCK DETECTED").
    Vector#(NUM_IO,  Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_io  <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(NUM_PMU, Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_pmu <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(NUM_MMU, Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_mmu <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(NUM_CU,  Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_cu  <- replicateM(replicateM(mkReg(tagged Invalid)));
    rule detect_io_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[io_y(fromInteger(i))][io_x(fromInteger(i))][p].dataout();
                rg_prev_probe_io[i][p] <= cur;
                if (cur != rg_prev_probe_io[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_io <= True;
    endrule
    rule detect_pmu_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p].dataout();
                rg_prev_probe_pmu[i][p] <= cur;
                if (cur != rg_prev_probe_pmu[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_pmu <= True;
    endrule
    rule detect_mmu_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p].dataout();
                rg_prev_probe_mmu[i][p] <= cur;
                if (cur != rg_prev_probe_mmu[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_mmu <= True;
    endrule
    rule detect_cu_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p].dataout();
                rg_prev_probe_cu[i][p] <= cur;
                if (cur != rg_prev_probe_cu[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_cu <= True;
    endrule

`endif
    // Every occupied memory endpoint participates, including embedded MMU PMUs.
    for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1) begin
        mkConnection(spill_units[e].bfs_noc_out, noc_mesh.inject[spill_y(e)][spill_x(e)]);
        mkConnection(noc_mesh.eject[spill_y(e)][spill_x(e)], spill_units[e].bfs_noc_in);
    end
    for (Integer y = 0; y < valueOf(NEIGHBOR_HEIGHT); y = y + 1) begin
        for (Integer x = 0; x < valueOf(NEIGHBOR_WIDTH); x = x + 1) begin
            Integer e = spill_slot(x,y);
            for (Integer axis = 0; axis < 2; axis = axis + 1) begin
                Integer nx = x + (axis == 0 ? 1 : 0);
                Integer ny = y + (axis == 1 ? 1 : 0);
                Integer other = spill_slot(nx,ny);
                Integer dir = axis == 0 ? 3 : 0;
                Integer rev = axis == 0 ? 2 : 1;
                if (nx < valueOf(NEIGHBOR_WIDTH) && ny < valueOf(NEIGHBOR_HEIGHT) && e >= 0 && other >= 0) begin
                    mkConnection(spill_units[e].bfs_out_req_space[dir], spill_units[other].bfs_in_req_space[rev]);
                    mkConnection(spill_units[other].bfs_out_req_space[rev], spill_units[e].bfs_in_req_space[dir]);
                    mkConnection(spill_units[e].bfs_out_rsp_space[dir], spill_units[other].bfs_in_rsp_space[rev]);
                    mkConnection(spill_units[other].bfs_out_rsp_space[rev], spill_units[e].bfs_in_rsp_space[dir]);
                    mkConnection(spill_units[e].bfs_out_dealloc[dir], spill_units[other].bfs_in_dealloc[rev]);
                    mkConnection(spill_units[other].bfs_out_dealloc[rev], spill_units[e].bfs_in_dealloc[dir]);
                    mkConnection(spill_units[e].bfs_out_upd[dir], spill_units[other].bfs_in_upd[rev]);
                    mkConnection(spill_units[e].bfs_out_accum_ack[dir], spill_units[other].bfs_in_accum_ack[rev]);
                    mkConnection(spill_units[other].bfs_out_upd[rev], spill_units[e].bfs_in_upd[dir]);
                    mkConnection(spill_units[other].bfs_out_accum_ack[rev], spill_units[e].bfs_in_accum_ack[dir]);
                    mkConnection(spill_units[e].bfs_out_req_data[dir], spill_units[other].bfs_in_req_data[rev]);
                    mkConnection(spill_units[other].bfs_out_req_data[rev], spill_units[e].bfs_in_req_data[dir]);
                end
            end
        end
    end
`ifndef RTL_FREEZE
    // An endpoint in an edge slot talks to the adjacent node through that
    // side's direction; its in-node links never use it.
    module mkSpillEdge#(SpillLane#(PMUNocBits) noc_lane, Integer x, Integer y, Integer dir)(SpillEdge);
        Integer e = spill_slot(x, y);
        String name = "(" + integerToString(x) + "," + integerToString(y) + ") dir " + integerToString(dir);
        SpillLane#(PMUReqSpaceBits) req_space_lane;
        SpillLane#(PMURspSpaceBits) rsp_space_lane;
        SpillLane#(PMUDeallocBits) dealloc_lane;
        SpillLane#(PMUUpdBits) upd_lane;
        SpillLane#(PMUAccumCompletionBits) accum_ack_lane;
        SpillLane#(PMUReqDataBits) req_data_lane;
        if (e >= 0) begin
            req_space_lane <- mkSpillLane(spill_units[e].bfs_in_req_space[dir], spill_units[e].bfs_out_req_space[dir]);
            rsp_space_lane <- mkSpillLane(spill_units[e].bfs_in_rsp_space[dir], spill_units[e].bfs_out_rsp_space[dir]);
            dealloc_lane <- mkSpillLane(spill_units[e].bfs_in_dealloc[dir], spill_units[e].bfs_out_dealloc[dir]);
            upd_lane <- mkSpillLane(spill_units[e].bfs_in_upd[dir], spill_units[e].bfs_out_upd[dir]);
            accum_ack_lane <- mkSpillLane(spill_units[e].bfs_in_accum_ack[dir], spill_units[e].bfs_out_accum_ack[dir]);
            req_data_lane <- mkSpillLane(spill_units[e].bfs_in_req_data[dir], spill_units[e].bfs_out_req_data[dir]);
        end else begin
            req_space_lane <- mkUnusedSpillLane(name);
            rsp_space_lane <- mkUnusedSpillLane(name);
            dealloc_lane <- mkUnusedSpillLane(name);
            upd_lane <- mkUnusedSpillLane(name);
            accum_ack_lane <- mkUnusedSpillLane(name);
            req_data_lane <- mkUnusedSpillLane(name);
        end
        interface noc = noc_lane;
        interface req_space = req_space_lane;
        interface rsp_space = rsp_space_lane;
        interface dealloc = dealloc_lane;
        interface upd = upd_lane;
        interface accum_ack = accum_ack_lane;
        interface req_data = req_data_lane;
    endmodule
    Integer nw = valueOf(NEIGHBOR_WIDTH);
    Integer nh = valueOf(NEIGHBOR_HEIGHT);
    Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_lefts = newVector;
    Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_rights = newVector;
    Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_tops = newVector;
    Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_bottoms = newVector;
    // PMUDir: N is +y (towards the bottom node), S is -y.
    for (Integer y = 0; y < nh; y = y + 1) begin
        spill_lefts[y] <- mkSpillEdge(noc_mesh.edge_left[y], 0, y, 2);
        spill_rights[y] <- mkSpillEdge(noc_mesh.edge_right[y], nw - 1, y, 3);
    end
    for (Integer x = 0; x < nw; x = x + 1) begin
        spill_tops[x] <- mkSpillEdge(noc_mesh.edge_top[x], x, 0, 1);
        spill_bottoms[x] <- mkSpillEdge(noc_mesh.edge_bottom[x], x, nh - 1, 0);
    end

`endif
`ifdef RTL_FREEZE
    // Standalone chip boundaries advertise no receiving capacity, as in the
    // outer freeze wrapper. Keeping this local avoids unused boundary methods.
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        rule freeze_edges_y;
            hybrid_interconnect.edges.left[y].data_permissions.put(0);
            hybrid_interconnect.edges.right[y].data_permissions.put(0);
            hybrid_interconnect.edges.left[y].control_permissions.put(0);
            hybrid_interconnect.edges.right[y].control_permissions.put(0);
        endrule
    end
    for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1) begin
        rule freeze_edges_x;
            hybrid_interconnect.edges.top[x].data_permissions.put(0);
            hybrid_interconnect.edges.bottom[x].data_permissions.put(0);
            hybrid_interconnect.edges.top[x].control_permissions.put(0);
            hybrid_interconnect.edges.bottom[x].control_permissions.put(0);
        endrule
    end
`endif

    function Get#(AddressRequest) io_memory_requests(ReconfigurableIO_3META io) = io.memory_requests;
    function Put#(Tile) io_memory_responses(ReconfigurableIO_3META io) = io.memory_responses;

    // Location is a one-time transaction propagated before any configuration.
    // Constructor arguments above remain static: no Reg is passed through a
    // synthesized module boundary (which Bluesim does not support).
    function Action relocate(UInt#(32) x, UInt#(32) y, UInt#(32) scheduler_x, UInt#(32) scheduler_y);
      action
        if (x > fromInteger(64 - valueOf(HETERO_IC_WIDTH)) ||
            y > fromInteger(64 - valueOf(HETERO_IC_HEIGHT))) begin
            $display("FAIL: chiplet location exceeds coordinate capacity (%0d,%0d)", x, y);
            $finish(1);
        end
        runtime_location <= tagged Valid Location { x: truncate(x), y: truncate(y) };
        location_set <= True;
`ifdef HYBRID_VC
        hybrid_interconnect.set_location(Location{x:truncate(x),y:truncate(y)});
`else
        vc_interconnect.set_topology(x, y, scheduler_x, scheduler_y);
`endif
        for (Integer i=0; i<valueOf(NUM_IO); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(io_x(i)), y: truncate(y) + to_yloc(io_y(i)) };
            io_units[i].set_location(loc);
`ifdef RTL_FREEZE
            io_cells[i].set_bridge_location(loc);
`else
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                io_bridges[i][p].set_location(loc);
`endif
        end
        for (Integer i=0; i<valueOf(NUM_CU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(cu_x(i)), y: truncate(y) + to_yloc(cu_y(i)) };
            compute_units[i].set_location(loc);
`ifdef RTL_FREEZE
            cu_cells[i].set_bridge_location(loc);
`else
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                cu_bridges[i][p].set_location(loc);
`endif
        end
        for (Integer i=0; i<valueOf(NUM_MMU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(mmu_x(i)), y: truncate(y) + to_yloc(mmu_y(i)) };
            matmul_units[i].set_location(loc);
`ifdef RTL_FREEZE
            mmu_cells[i].set_bridge_location(loc);
`else
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                mmu_bridges[i][p].set_location(loc);
`endif
        end
        for (Integer i=0; i<valueOf(NUM_PMU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(pmu_gx(fromInteger(i))), y: truncate(y) + to_yloc(pmu_gy(fromInteger(i))) };
            pmu_units[i].set_location(loc);
`ifdef RTL_FREEZE
            pmu_cells[i].set_bridge_location(loc);
`else
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                pmu_bridges[i][p].set_location(loc);
`endif
        end
      endaction
    endfunction

`ifdef RTL_FREEZE
    Vector#(NUM_SPILL_ENDPOINTS, Vector#(4, FreezeAXIMaster)) pmu_masters = newVector;
    for (Integer e=0; e<valueOf(NUM_SPILL_ENDPOINTS); e=e+1)
        pmu_masters[e] = spill_units[e].memory_masters;
`endif

`ifndef RTL_FREEZE
    interface decoder = instruction_decoder;
`else
    interface host = freeze_host;
    interface pmu_memory = pmu_masters;
    method Bool memory_pending;
        Bool pending = False;
        for (Integer e=0; e<valueOf(NUM_SPILL_ENDPOINTS); e=e+1) pending = pending || spill_units[e].memory_pending;
        return pending;
    endmethod
    method Bool memory_error;
        Bool failed = False;
        for (Integer e=0; e<valueOf(NUM_SPILL_ENDPOINTS); e=e+1) failed = failed || spill_units[e].memory_error;
        for (Integer i=0; i<valueOf(NUM_IO); i=i+1) failed = failed || io_units[i].error;
        return failed;
    endmethod
`endif

    method Action set_location(UInt#(32) x, UInt#(32) y) if (!location_set);
        relocate(x, y, x, y);
    endmethod
`ifndef RTL_FREEZE
    method Action set_topology(UInt#(32) x, UInt#(32) y, UInt#(32) corner_x, UInt#(32) corner_y) if (!location_set);
        relocate(x, y, corner_x, corner_y);
    endmethod
    method Location location = fromMaybe(Location { x: truncate(x_off), y: truncate(y_off) }, runtime_location);

`endif
    method Action write_config(AnyGroupConfig cfg) if (location_set);
        case (cfg) matches
            tagged Tag_IO_3META .c:
                for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].write_config(c, c.ready);
            tagged Tag_COMPUTE_DIRECT .c:
                for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].write_config(c, c.ready);
            tagged Tag_MATMUL_2BUF_1BUF .c:
                for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) matmul_units[i].write_config(c, c.ready);
            tagged Tag_PMU_3META_COMPUTE .c:
                for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) pmu_units[i].write_config(c, c.ready);
            tagged Tag_META_CHAIN_3 .c:
                noAction;
        endcase
    endmethod

    method Action start() if (location_set);
        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) matmul_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) pmu_units[i].start();
    endmethod

    method Bool is_finished();
        Bool b = True;
        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) b = b && io_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) b = b && compute_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) b = b && matmul_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) b = b && pmu_units[i].is_finished();
        return b;
    endmethod

    interface memory_requests = map(io_memory_requests, io_units);
    interface memory_responses = map(io_memory_responses, io_units);

`ifndef RTL_FREEZE
`ifdef HYBRID_VC
    interface hybrid_edge_left = hybrid_interconnect.edges.left;
    interface hybrid_edge_right = hybrid_interconnect.edges.right;
    interface hybrid_edge_top = hybrid_interconnect.edges.top;
    interface hybrid_edge_bottom = hybrid_interconnect.edges.bottom;
`else
    interface data_edge_left   = vc_interconnect.data_edge_left;
    interface data_edge_right  = vc_interconnect.data_edge_right;
    interface data_edge_top    = vc_interconnect.data_edge_top;
    interface data_edge_bottom = vc_interconnect.data_edge_bottom;
    interface credit_edge_left   = vc_interconnect.credit_edge_left;
    interface credit_edge_right  = vc_interconnect.credit_edge_right;
    interface credit_edge_top    = vc_interconnect.credit_edge_top;
    interface credit_edge_bottom = vc_interconnect.credit_edge_bottom;
`endif

    method Bool is_initialized = location_set;

`endif
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(4) peers);
        noc_mesh.set_origin(x, y);
        // Lane side order to PMUDir bits {E, W, S, N}.
        Bit#(4) dirs = {peers[1], peers[0], peers[2], peers[3]};
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
            spill_units[e].set_spill_origin(x, y, spill_cross_flags(e) & dirs);
    endmethod
`ifndef RTL_FREEZE
    interface spill_edge_left = spill_lefts;
    interface spill_edge_right = spill_rights;
    interface spill_edge_top = spill_tops;
    interface spill_edge_bottom = spill_bottoms;

    method Bool is_any_active = rg_act_inject || rg_act_egress_io || rg_act_egress_pmu
                             || rg_act_egress_mmu || rg_act_egress_cu;

    method Action print_all_pmu_stats();
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
            spill_units[e].print_pmu_stats();
    endmethod

`endif
`ifdef OFFCHIP_EXTERNAL_POOL
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_read_wants;
        Bit#(OFFCHIP_HUB_MAX_CLIENTS) w = 0;
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1)
            w[j] = pack(readReg(oc_rd_want[j]));
        return w;
    endmethod
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_write_wants;
        Bit#(OFFCHIP_HUB_MAX_CLIENTS) w = 0;
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1)
            w[j] = pack(readReg(oc_wr_want[j]));
        return w;
    endmethod
    method Action offchip_grants(Bit#(OFFCHIP_HUB_MAX_CLIENTS) reads,
                                 Bit#(OFFCHIP_HUB_MAX_CLIENTS) writes);
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1) begin
            ext_rd_grant[j] <= unpack(reads[j]);
            ext_wr_grant[j] <= unpack(writes[j]);
        end
    endmethod
`endif


endmodule

`ifndef RTL_FREEZE
// [timeout_minutes=0.00001]
module mkModernHeteroSystemTest (Empty);

    ModernHeteroSystem sys <- mkModernHeteroSystem(0, 0);
    rule initialize_location (!sys.is_initialized);
        sys.set_location(0, 0);
    endrule

    Reg#(Bool) rg_executing <- mkReg(False);
    Reg#(UInt#(32)) rg_cycle <- mkReg(0);
    Reg#(UInt#(32)) rg_idle_cycles <- mkReg(0);
    UInt#(32) deadlock_threshold = 5000;
    UInt#(32) status_interval = 10000;

    Bool all_done = sys.is_finished;

    rule count_cycles;
        rg_cycle <= rg_cycle + 1;
    endrule

    rule periodic_status if (rg_executing && !all_done && rg_cycle % status_interval == 0);
        $display("STATUS cycle %0d: finished=%b", rg_cycle, all_done);
    endrule

    rule deadlock_watchdog if (rg_executing && !all_done);
        if (sys.is_any_active)
            rg_idle_cycles <= 0;
        else
            rg_idle_cycles <= rg_idle_cycles + 1;

        // if (rg_idle_cycles >= deadlock_threshold) begin
        //     $display("DEADLOCK DETECTED at cycle %0d: %0d consecutive cycles with no interconnect activity",
        //              rg_cycle, rg_idle_cycles);
        //     $display("  sched_io.is_finished:      %b", sys.sched_io.is_finished);
        //     $display("  sched_compute.is_finished:  %b", sys.sched_compute.is_finished);
        //     $display("  sched_matmul.is_finished:   %b", sys.sched_matmul.is_finished);
        //     $display("  sched_pmu.is_finished:      %b", sys.sched_pmu.is_finished);
        //     $finish(1);
        // end
    endrule

    mkAutoFSM(seq
        while (sys.decoder.hasMore) action
            let cfg <- sys.decoder.readInstruction();
            sys.write_config(cfg);
        endaction

        action
            sys.start();
            rg_executing <= True;
        endaction

        await(all_done);

        repeat (1000) noAction;

`ifndef SYNTHESIS
        action
            sys.print_all_pmu_stats();
        endaction
`endif

        $display("Test complete at cycle %0d", rg_cycle);

        $finish(0);
    endseq);

endmodule

`endif
`else
// Split lower and partitioned-chiplet local workers retain hierarchical routing,
// but own no inline upper endpoint (a dedicated DamUpperNode owns COMM per chiplet).
`ifdef HYBRID_HIERARCHICAL
`ifndef DAM_SPLIT_LOWER
`ifndef DAM_PARTITION_LOCAL
`define DAM_LOCAL_UPPER
`endif
`endif
`endif
`ifdef DAM_SPLIT_GATEWAY
`define DAM_GATEWAY_EDGE
`endif
`ifdef DAM_PARTITION_GATEWAY
`define DAM_GATEWAY_EDGE
`endif
`ifdef HYBRID_PSG_TILES
`ifndef DAM_SPLIT_LOWER
`ifndef DAM_PARTITION_LOCAL
`define DAM_LOCAL_GATEWAY
`elsif DAM_PARTITION_GATEWAY
`define DAM_LOCAL_GATEWAY
`endif
`elsif DAM_SPLIT_GATEWAY
`define DAM_LOCAL_GATEWAY
`endif
`endif
`ifdef HYBRID_PSG_TILES
`define PSG_mkReconfigurablePMU_3META_COMPUTE mkOrdinaryPMUTile
`else
`define PSG_mkReconfigurablePMU_3META_COMPUTE mkReconfigurablePMU_3META_COMPUTE
`endif
`ifdef HYBRID_PSG_TILES
`define PSG_mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors mkOrdinaryMatmulTile
`else
`define PSG_mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors
`endif
`ifdef HYBRID_PSG_TILES
`define PSG_mkReconfigurableCOMPUTE_DIRECT mkOrdinaryTile
`else
`define PSG_mkReconfigurableCOMPUTE_DIRECT mkReconfigurableCOMPUTE_DIRECT
`endif
`ifdef HYBRID_PSG_TILES
`define PSG_mkReconfigurableIO_3META_PMU mkOrdinaryIOTile
`else
`define PSG_mkReconfigurableIO_3META_PMU mkReconfigurableIO_3META_PMU
`endif
`include "ChipletIO.bsvh"
import Interconnect::*;
`ifndef HYBRID_VC
import VCInterconnect::*;
`endif
import NeighborInterconnect::*;
import SynthNeighborMesh::*;
`ifdef HYBRID_PSG_TILES
import OrdinaryTile::*;
import OrdinaryMemoryTiles::*;
import PackedTileSupport::*;
`endif
import PMUSpillPort::*;
`ifdef DAM_SPLIT_LOWER
import DamRemoteSpill::*;
import DamNodeProtocol::*;
`endif
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import BuildVector::*;
import FIFOF::*;
import Configs::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_2BUF_1BUF::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;
import Reconfigurable_IO_3META_PMU::*;
import Routing::*;
import SpecialFIFOs::*;
import FIFONto1::*;
import Connectable::*;
import StmtFSM::*;
import Reconfigurable_Any::*;
import SerDesInstruction::*;
import GetPut::*;
import DReg::*;
import ConfigReg::*;
import RWire::*;
import Parameters::*;
import CommitToFIFO::*;
import CommitIfc::*;
import HandshakeTypes::*;
`ifdef USE_CACHE_MEMORY
import ClientServer::*;
import CacheTypes::*;
import CacheImports::*;

// CACHE_LOCAL_L2 means "this build owns the chip's L2", which is the right
// question rather than "is this a node build". A whole-chip build always owns
// it. A DAM node owns it only when that node IS the chip -- a single-node
// design, where NUM_PMUS_X/Y already describe the whole fabric and
// L2MUX_NUM_PMU is the real PMU count. build_node.py passes it in that case.
// With several nodes none of them may own it, because each sees only its own
// tiles, and the L2 lives in a node of its own instead.
`ifndef NODE_LAYOUT
`define CACHE_LOCAL_L2
`endif
`ifdef CACHE_LOCAL_L2
import CacheSubsystems::*;
`endif
`endif
`ifndef HYBRID_VC
import HandshakeFabricBridge::*;
`endif
import ModernHeteroSystemImports::*;
`ifdef NODE_LAYOUT
import NodeLayout::*;
`endif
`ifndef HYBRID_VC
import SynthInterconnect::*;
`endif
import SynthInvalidationArbiter::*;
import PMUTypes::*;
import OffChipCredit::*;
import AddressStream::*;
`ifdef HYBRID_VC
import HybridSystemFabric::*;
import HybridVCTypes::*;
import HybridVCNode::*;
`ifdef DAM_LOCAL_UPPER
import Reconfigurable_COMM::*;
import HybridUpperVCNode::*;
import HybridUpperVCTransportNode::*;
`endif
import HybridVCMesh::*;
import HybridVCTransportNode::*;
import HybridHandshakeFabricBridge::*;
`endif

// Includes the count header; keep DAM runtime instruction capacity in sync.
typedef 1024 NUM_MAX_INSTRUCTIONS;

interface ModernHeteroSystem;
`ifdef DAM_SPLIT_LOWER
    method Bit#(1024) seam_received;
    method Bit#(1024) seam_sent;
`endif
`ifdef DAM_GATEWAY_EDGE
    interface HybridMeshEdge upper_gateway;
`endif
    // One external memory connection per IO group, indexed like io_units.
    // Use SYNTHESIS or ADDRESS_STREAM_EXTERNAL_MEMORY to disable the file backend.
    interface Vector#(NUM_IO, Get#(AddressRequest)) memory_requests;
    interface Vector#(NUM_IO, Put#(Tile)) memory_responses;
    // A simulation node may be a slice of a chip. Its scheduler corner is
    // independent of its router origin. set_location retains whole-chip semantics.
    method Action set_topology(UInt#(32) x, UInt#(32) y, UInt#(32) corner_x, UInt#(32) corner_y);
    method Action set_location(UInt#(32) x, UInt#(32) y);
    method Location location;
    interface InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) decoder;
    method Action write_config(AnyGroupConfig cfg);
    method Action start();
    method Bool is_finished();
    method Bool is_initialized;
    (* always_ready *)
    method Bool is_any_active;
    method Action print_all_pmu_stats();
`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
    // A DAM node holds only its own tiles, so it cannot own the L2: NUM_PMUS_X/Y
    // come from the generated per-node LAYOUT_* constants and L2MUX_NUM_PMU with
    // them, which would make an in-node mkL2Subsystem a four-port bank rather
    // than the chip's L2. The node therefore publishes its PMUs' line ports and
    // the shared L2 lives in a node of its own. Indexed like spill_units:
    // standalone PMUs first, then each MMU's three embedded buffers.
    interface Vector#(NUM_SPILL_ENDPOINTS, Client#(CacheLineReq#(L1_LINE_SIZE),
                                       CacheLineResp#(L1_LINE_SIZE))) pmu_toL2;
`endif
`endif
`ifdef OFFCHIP_EXTERNAL_POOL
    // One chip cut into DAM nodes has ONE off-chip interface, but each node
    // instantiated its own token bucket, so aggregate bandwidth scaled with the
    // node count (GH #49). Here the node reports its clients' wants and consumes
    // grants arbitrated chip-wide. Client j is IO j for j < NUM_IO, else
    // PMU (j - NUM_IO), matching the local hub's numbering.
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_read_wants;
`ifdef DAM_PHASED_READS
    method Vector#(NUM_IO, Bit#(8)) offchip_read_phases;
    method Action offchip_grant_phases(Vector#(NUM_IO, Bit#(8)) phases);
`endif
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_write_wants;
    method Action offchip_grants(Bit#(OFFCHIP_HUB_MAX_CLIENTS) reads,
                                 Bit#(OFFCHIP_HUB_MAX_CLIENTS) writes);
`endif
    // One chip cut into DAM nodes shares one PMU spill network. The node's
    // neighbor-grid origin and which sides have adjacent nodes (bit0 left,
    // bit1 right, bit2 top, bit3 bottom) arrive with the location.
    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(4) peers);
    interface Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_edge_left;
    interface Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_edge_right;
    interface Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_edge_top;
    interface Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_edge_bottom;
    // Cross-chip boundary edge ports (data + credit), re-exported from the interconnect
    // so mkMultiChipSystem can wire neighbor tiles through FIFOs.
`ifdef HYBRID_VC
    interface Vector#(HETERO_IC_HEIGHT, HybridMeshEdge) hybrid_edge_left;
    interface Vector#(HETERO_IC_HEIGHT, HybridMeshEdge) hybrid_edge_right;
    interface Vector#(HETERO_IC_WIDTH, HybridMeshEdge) hybrid_edge_top;
    interface Vector#(HETERO_IC_WIDTH, HybridMeshEdge) hybrid_edge_bottom;
`else
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(ChannelMessageBits)) data_edge_left;
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(ChannelMessageBits)) data_edge_right;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(ChannelMessageBits)) data_edge_top;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(ChannelMessageBits)) data_edge_bottom;
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(Credit)) credit_edge_left;
    interface Vector#(HETERO_IC_HEIGHT, VCRouterEdge#(Credit)) credit_edge_right;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(Credit)) credit_edge_top;
    interface Vector#(HETERO_IC_WIDTH,  VCRouterEdge#(Credit)) credit_edge_bottom;
`endif
endinterface

`ifdef CHIPLET_IO_PMU
`ifdef HYBRID_PSG_TILES
typedef OrdinaryIOTile IOGroup;
`else
typedef ReconfigurableIO_3META_PMU IOGroup;
`endif
`else
typedef ReconfigurableIO_3META IOGroup;
`endif

Integer n_io  = valueOf(NUM_IO);
Integer n_cu  = valueOf(NUM_CU);
Integer n_mmu = valueOf(NUM_MMU);
Integer n_pmu = valueOf(NUM_PMU);
Integer n_ports = valueOf(NUM_PORTS);
Integer n_resources = valueOf(NUM_RESOURCES);

// x_off/y_off place this tile into the larger multi-chip absolute coordinate grid.
// Interconnect array indices stay local (0..width/height-1); unit identities, bridge
// locations, scheduler reconfig targets, and router coordinates are all absolute.
`ifdef DAM_SPLIT_LOWER
// This constructor takes the parent worker's seam-frame interface and must
// inline into that worker. Individual physical tiles retain their boundaries.
module mkModernHeteroSystemWithSeams #(UInt#(32) x_off, UInt#(32) y_off,
    RWire#(Bit#(2112)) seam_frame) (ModernHeteroSystem);
`else
(* synthesize *)
module mkModernHeteroSystem #(UInt#(32) x_off, UInt#(32) y_off) (ModernHeteroSystem);
`endif

    Reg#(Bool) location_set <- mkReg(False);
    Reg#(Maybe#(Location)) runtime_location <- mkConfigReg(tagged Invalid);

`ifndef NODE_LAYOUT
    Integer n = valueOf(GRID_N);
`endif

    // Add the chip offset to a locally-computed coordinate to get its absolute coordinate.
    function XLoc abs_x(XLoc lx) = lx + truncate(x_off);
    function YLoc abs_y(YLoc ly) = ly + truncate(y_off);
    Integer n_io  = valueOf(NUM_IO);
    Integer n_cu  = valueOf(NUM_CU);
    Integer n_mu  = valueOf(NUM_MU);
    Integer n_mmu = valueOf(NUM_MMU);
    Integer n_pmu = valueOf(NUM_PMU);
    Integer n_ports = valueOf(NUM_PORTS);
    Integer n_resources = valueOf(NUM_RESOURCES);
    Integer n_oci = valueOf(OFFCHIP_CREDIT_CLIENTS);

`ifdef HYBRID_VC
`ifndef HYBRID_PSG_TILES
    HybridSystemFabric hybrid_interconnect <- mkHybridSystemFabric(Location{x:truncate(x_off),y:truncate(y_off)});
`endif
`else
    VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS) vc_interconnect <- mkVCInterconnect_ModernHeteroSystem(x_off, y_off);
`endif
    NeighborMeshIfc#(NEIGHBOR_WIDTH, NEIGHBOR_HEIGHT) noc_mesh <- mkNeighborMesh_PMUGrid;
    // Chip-wide origin of this node's spill slice, for the traffic records.
    Reg#(PMUCoord) rg_spill_origin_x <- mkReg(0);
    Reg#(PMUCoord) rg_spill_origin_y <- mkReg(0);
    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;

    Reg#(Bool) rg_act_inject <- mkDReg(False);
    Reg#(Bool) rg_act_egress_io <- mkDReg(False);
    Reg#(Bool) rg_act_egress_pmu <- mkDReg(False);
    Reg#(Bool) rg_act_egress_mmu <- mkDReg(False);
    Reg#(Bool) rg_act_egress_cu <- mkDReg(False);

    // Shared off-chip credits: sample IO+PMU wants each cycle; arbiter debits pools and drives grants.
`ifdef DAM_PHASED_READS
    Vector#(NUM_IO, Reg#(Bit#(8))) oc_rd_phase <- replicateM(mkConfigReg('1));
    Vector#(NUM_IO, Reg#(Bit#(8))) ext_rd_phase <- replicateM(mkConfigReg('1));
`endif
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) oc_rd_want <- replicateM(mkConfigReg(False));
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) oc_wr_want <- replicateM(mkConfigReg(False));

    function Bool fnOcReadWant(UInt#(8) j);
        Bool b = False;
        for (Integer x = 0; x < valueOf(OFFCHIP_HUB_MAX_CLIENTS); x = x + 1)
            if (j == fromInteger(x))
                b = readReg(oc_rd_want[x]);
        return b;
    endfunction
    function Bool fnOcWriteWant(UInt#(8) j);
        Bool wb = False;
        for (Integer x = 0; x < valueOf(OFFCHIP_HUB_MAX_CLIENTS); x = x + 1)
            if (j == fromInteger(x))
                wb = readReg(oc_wr_want[x]);
        return wb;
    endfunction
    function UInt#(32) fnOcReadCost(UInt#(8) j);
        return fromInteger(valueOf(OFFCHIP_READ_BURST_CREDITS));
    endfunction
    function UInt#(32) fnOcWriteCost(UInt#(8) j);
        return fromInteger(valueOf(OFFCHIP_WRITE_OC_TILE_CREDITS));
    endfunction

`ifdef OFFCHIP_EXTERNAL_POOL
    // Grants land one cycle after the wants that earned them, which is inside
    // the latency the local hub already had: it samples wants into ConfigRegs
    // and publishes grants through more ConfigRegs, so want->grant was never
    // same-cycle here either.
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) ext_rd_grant <- replicateM(mkConfigReg(False));
    Vector#(OFFCHIP_HUB_MAX_CLIENTS, Reg#(Bool)) ext_wr_grant <- replicateM(mkConfigReg(False));
    function Bool ocReadGranted(Integer j) = readReg(ext_rd_grant[j]);
    function Bool ocWriteGranted(Integer j) = readReg(ext_wr_grant[j]);
`else
    OffChipCreditHubIfc oc_hub <- mkOffChipCreditMultiArbiter(
        n_oci,
        fromInteger(valueOf(OFFCHIP_READ_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_WRITE_REFILL_PER_CYCLE)),
        fromInteger(valueOf(OFFCHIP_READ_BUCKET_MAX)),
        fromInteger(valueOf(OFFCHIP_WRITE_BUCKET_MAX)),
        fnOcReadWant,
        fnOcReadCost,
        fnOcWriteWant,
        fnOcWriteCost
    );
    function Bool ocReadGranted(Integer j) = oc_hub.read_granted(fromInteger(j));
    function Bool ocWriteGranted(Integer j) = oc_hub.write_granted(fromInteger(j));
`endif

`ifdef NODE_LAYOUT
    // Grid positions read from the design's tile map (designs/emit_bsv.py).
    // These are local to the node; set_location adds the chip-wide offset, so
    // one compiled class serves every mesh position with the same local shape.
    function XLoc io_x(Integer i)   = fromInteger(layout_io_x(i));
    function YLoc io_y(Integer i)   = fromInteger(layout_io_y(i));
    function XLoc mmu_x(Integer i)  = fromInteger(layout_mmu_x(i));
    function YLoc mmu_y(Integer i)  = fromInteger(layout_mmu_y(i));
    function XLoc mu_x(Integer i)   = fromInteger(layout_mu_x(i));
    function YLoc mu_y(Integer i)   = fromInteger(layout_mu_y(i));
    function XLoc cu_x(Integer i)   = fromInteger(layout_cu_x(i));
    function YLoc cu_y(Integer i)   = fromInteger(layout_cu_y(i));
    // PMU index order follows the neighbour mesh row-major, so that the
    // (i % NUM_PMUS_X, i / NUM_PMUS_X) arithmetic below still names the right
    // mesh cell; designs/emit_bsv.py enforces that ordering.
    function XLoc pmu_gx(Integer i) = fromInteger(layout_pmu_x(i));
    function YLoc pmu_gy(Integer i) = fromInteger(layout_pmu_y(i));
`else
    // Grid position helpers (derived from GRID_N)
    function XLoc io_x(Integer i);
        if (i < n)       return fromInteger(2*i + 1);
        else if (i < 2*n) return 0;
        else              return fromInteger(2*(i - 2*n) + 1);
    endfunction
    function YLoc io_y(Integer i);
        if (i < n)        return 0;
        else if (i < 2*n) return fromInteger(2*(i - n) + 1);
        else              return fromInteger(2*n + 1);
    endfunction

    function XLoc mmu_x(Integer i);  return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mmu_y(Integer i);  return fromInteger(2*(i / n) + 1);  endfunction

    function XLoc mu_x(Integer i);   return fromInteger(2*(i % n) + 1);  endfunction
    function YLoc mu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction

    function XLoc cu_x(Integer i);   return fromInteger(2*(i % n) + 2);  endfunction
    function YLoc cu_y(Integer i);   return fromInteger(2*(i / n) + 2);  endfunction
`endif

    // Memory-neighbor coordinates never change compiler placement coordinates.
`ifdef NODE_LAYOUT
    function Integer spill_x(Integer e) = layout_neighbor_endpoint_x(e);
    function Integer spill_y(Integer e) = layout_neighbor_endpoint_y(e);
    function Integer spill_slot(Integer x, Integer y) = layout_neighbor_slot_endpoint(y * valueOf(NEIGHBOR_WIDTH) + x);
    function Bit#(4) spill_flags(Integer e) = fromInteger(layout_neighbor_flags(e));
    function Bit#(4) spill_cross_flags(Integer e) = fromInteger(layout_neighbor_cross_flags(e));
`else
    // Each MMU and its PMUs form a 3x2 cell, A B P0 / C P1 . , mirroring the
    // tiles: P0 east of the MMU, P1 south of it, the MMU's buffers together.
    // The bottom row's extra PMU sits under P1. Same map as neighbor_topology.
    function Integer spill_x(Integer e);
        if (e < valueOf(NUM_PMU)) begin
            Integer y = e / valueOf(NUM_PMUS_X);
            return 3 * (e % valueOf(NUM_PMUS_X)) + ((y % 2 == 0 && y < 2 * n) ? 2 : 1);
        end
`ifdef CHIPLET_IO_PMU
        else if (e >= valueOf(NUM_PMU) + 3*valueOf(NUM_MMU)) begin
            Integer i = e - valueOf(NUM_PMU) - 3*valueOf(NUM_MMU);
            return i < n ? 3*i : (i < 2*n ? 2 : 3*(i-2*n)+2);
        end
`endif
        else begin
            Integer m = (e - valueOf(NUM_PMU)) / 3;
            Integer b = (e - valueOf(NUM_PMU)) % 3;
            return 3 * (m % n) + (b == 1 ? 1 : 0);
        end
    endfunction
    function Integer spill_y(Integer e);
        if (e < valueOf(NUM_PMU)) return e / valueOf(NUM_PMUS_X);
`ifdef CHIPLET_IO_PMU
        else if (e >= valueOf(NUM_PMU) + 3*valueOf(NUM_MMU)) begin
            Integer i = e - valueOf(NUM_PMU) - 3*valueOf(NUM_MMU);
            return (i >= n && i < 2*n) ? 2*(i-n)+1 : 2*n;
        end
`endif
        else begin
            Integer m = (e - valueOf(NUM_PMU)) / 3;
            Integer b = (e - valueOf(NUM_PMU)) % 3;
            return 2 * (m / n) + (b == 2 ? 1 : 0);
        end
    endfunction
    function Integer spill_slot(Integer x, Integer y);
        Integer found = -1;
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
            if (spill_x(e) == x && spill_y(e) == y) found = e;
        return found;
    endfunction
    function Bit#(4) spill_flags(Integer e);
        Integer x = spill_x(e); Integer y = spill_y(e);
        return {pack(x + 1 < valueOf(NEIGHBOR_WIDTH) && spill_slot(x+1,y) >= 0),
                pack(x > 0 && spill_slot(x-1,y) >= 0),
                pack(y > 0 && spill_slot(x,y-1) >= 0),
                pack(y + 1 < valueOf(NEIGHBOR_HEIGHT) && spill_slot(x,y+1) >= 0)};
    endfunction
    // Chiplets and GRID_N builds keep a node-local spill network.
    function Bit#(4) spill_cross_flags(Integer e) = 0;
`endif

    // IO units (off-chip credit client ids 0 .. n_io-1)
`ifdef CHIPLET_IO_PMU
`ifdef HYBRID_PSG_TILES
    Vector#(NUM_IO, OrdinaryIOTile) io_units = newVector;
`else
    Vector#(NUM_IO, ReconfigurableIO_3META_PMU) io_units = newVector;
`endif
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        Integer e = valueOf(NUM_PMU) + 3*valueOf(NUM_MMU) + i;
        Location io_loc = Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) };
        Location sp_loc = Location { x: fromInteger(spill_x(e)), y: fromInteger(spill_y(e)) };
`ifdef HYBRID_PSG_TILES
        Bool io_bypass = (pack(io_x(i))[0] ^ pack(io_y(i))[0]) == 1'b1;
        io_units[i] <- io_bypass ? mkOrdinaryIOTileBypass(io_loc, sp_loc, spill_flags(e))
                                 : mkOrdinaryIOTile(io_loc, sp_loc, spill_flags(e));
`else
        io_units[i] <- mkReconfigurableIO_3META_PMU(io_loc, sp_loc, spill_flags(e));
`endif
    end
`else
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) });
    end
`endif

    // CU (Compute) units
`ifdef HYBRID_PSG_TILES
    Vector#(NUM_CU, OrdinaryTile) compute_units = newVector;
`else
    Vector#(NUM_CU, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
`endif
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
        Location cu_loc = Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) };
`ifdef HYBRID_PSG_TILES
        Bool cu_bypass = (pack(cu_x(i))[0] ^ pack(cu_y(i))[0]) == 1'b1;
        compute_units[i] <- cu_bypass ? mkOrdinaryTileBypass(cu_loc) : mkOrdinaryTile(cu_loc);
`else
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(cu_loc);
`endif
    end

`ifdef DAM_LOCAL_UPPER
    // Logical chiplet site (0,0): COMM sits directly in the top-left corner,
    // saving a full reserved column per chiplet.
    Location comm_location=Location{x:abs_x(0),y:abs_y(0)};
`ifdef HYBRID_PSG_TILES
    let comm_unit <- mkCollectiveTile(comm_location);
`else
    let comm_unit <- mkReconfigurableCOMM(comm_location);
`endif
`endif

    // MMU (Matmul) units
`ifdef HYBRID_PSG_TILES
    Vector#(NUM_MMU, OrdinaryMatmulTile) matmul_units = newVector;
`else
    Vector#(NUM_MMU, ReconfigurableMATMUL_2BUF_1BUF) matmul_units = newVector;
`endif
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) begin
        Vector#(3, Location) memory_locations = newVector;
        Vector#(3, Bit#(4)) memory_flags = newVector;
        for (Integer b = 0; b < 3; b = b + 1) begin
            Integer e = valueOf(NUM_PMU) + 3*i + b;
            memory_locations[b] = Location {x: fromInteger(spill_x(e)), y: fromInteger(spill_y(e))};
            memory_flags[b] = spill_flags(e);
        end
        Location mmu_loc = Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) };
`ifdef HYBRID_PSG_TILES
        Bool mmu_bypass = (pack(mmu_x(i))[0] ^ pack(mmu_y(i))[0]) == 1'b1;
        matmul_units[i] <- mmu_bypass ? mkOrdinaryMatmulTileBypass(mmu_loc, memory_locations, memory_flags)
                                      : mkOrdinaryMatmulTile(mmu_loc, memory_locations, memory_flags);
`else
        matmul_units[i] <- mkReconfigurableMATMUL_2BUF_1BUF_WithNeighbors(mmu_loc, memory_locations, memory_flags);
`endif
    end

`ifdef HYBRID_PSG_TILES
    Vector#(NUM_MMU,Vector#(3,PMUSpillEndpoint)) matmul_spill=newVector;
    for(Integer i=0;i<valueOf(NUM_MMU);i=i+1)
        matmul_spill[i]=cons(matmul_units[i].memory0,cons(matmul_units[i].memory1,cons(matmul_units[i].memory2,nil)));
`else
    Vector#(NUM_MMU,Vector#(3,PMUSpillEndpoint)) matmul_spill=newVector;
    for(Integer i=0;i<valueOf(NUM_MMU);i=i+1) matmul_spill[i]=matmul_units[i].spill_ports;
`endif
    // PMU units
`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
    // Rewrite each request's stream id to a CHIP-WIDE one on the way out.
    //
    // CachePMU keys its address space on a dense endpoint index over this
    // node's neighbor grid, so every node numbers its endpoints from zero. The
    // L1 is private, so that is harmless inside the unit, but the L2 and
    // off-chip memory are shared: a local id there would make endpoints in
    // different nodes alias each other's tiles -- silently, as wrong values.
    //
    // The chip-wide id is the endpoint's neighbor-grid coordinate folded as
    // gx * LAYOUT_CHIP_NEIGHBOR_HEIGHT + gy. It covers the MMU-embedded buffers
    // as well as standalone PMUs (they sit at distinct grid cells), and stays
    // below 108 on the 12x9 one-chip grid, inside OC_VPN_ID_BITS. The slice
    // origin arrives at runtime with set_spill_origin.
    function StreamID globalEndpointStream(Integer e);
        UInt#(16) gx = zeroExtend(rg_spill_origin_x) + fromInteger(spill_x(e));
        UInt#(16) gy = zeroExtend(rg_spill_origin_y) + fromInteger(spill_y(e));
        return StreamID { id: gx * fromInteger(valueOf(LAYOUT_CHIP_NEIGHBOR_HEIGHT)) + gy,
                          compute_type: ComputeType_PMU };
    endfunction

    function Client#(CacheLineReq#(L1_LINE_SIZE), CacheLineResp#(L1_LINE_SIZE))
        getEndpointToL2(Integer e, PMUSpillEndpoint u);
        return (interface Client;
                    interface Get request;
                        method ActionValue#(CacheLineReq#(L1_LINE_SIZE)) get();
                            let r <- u.toL2.request.get();
                            r.addr = VirtualAddr { stream: globalEndpointStream(e),
                                                   tile_idx: r.addr.tile_idx };
                            return r;
                        endmethod
                    endinterface
                    // Responses carry data only, so nothing to map back.
                    interface response = u.toL2.response;
                endinterface);
    endfunction
`endif
`endif
`ifdef HYBRID_PSG_TILES
    Vector#(NUM_PMU, OrdinaryPMUTile) pmu_units = newVector;
`else
    Vector#(NUM_PMU, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
`endif
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
        Location pmu_loc = Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) };
        Location pmu_sp = Location { x: fromInteger(spill_x(i)), y: fromInteger(spill_y(i)) };
`ifdef HYBRID_PSG_TILES
        Bool pmu_bypass = (pack(pmu_gx(i))[0] ^ pack(pmu_gy(i))[0]) == 1'b1;
        pmu_units[i] <- pmu_bypass ? mkOrdinaryPMUTileBypass(pmu_loc, pmu_sp, spill_flags(i))
                                   : mkOrdinaryPMUTile(pmu_loc, pmu_sp, spill_flags(i));
`else
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(pmu_loc, pmu_sp, spill_flags(i));
`endif
    end
    Vector#(NUM_SPILL_ENDPOINTS, PMUSpillEndpoint) spill_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1)
        spill_units[i] = pmu_units[i].spill_port;
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1)
        for (Integer b = 0; b < 3; b = b + 1)
            spill_units[valueOf(NUM_PMU) + 3*i + b] = matmul_spill[i][b];
`ifdef CHIPLET_IO_PMU
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1)
        spill_units[valueOf(NUM_PMU) + 3*valueOf(NUM_MMU) + i] = io_units[i].spill_port;
`endif

`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
    Vector#(NUM_SPILL_ENDPOINTS, Client#(CacheLineReq#(L1_LINE_SIZE),
                             CacheLineResp#(L1_LINE_SIZE))) pmu_toL2_vec = newVector;
    for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
        pmu_toL2_vec[e] = getEndpointToL2(e, spill_units[e]);
`endif
`endif

`ifdef USE_CACHE_MEMORY
`ifdef CACHE_LOCAL_L2
    // The chip-wide memory hierarchy, instantiated here ONLY when this build is
    // the whole chip. mkL2Subsystem already contains the
    // L2MUX_NUM_PMU-to-L2_NUM_PORTS round-robin mux, so the PMUs' line ports
    // attach directly, and CachePMU holds only its private L1.
    //
    // Under NODE_LAYOUT this must not happen: see pmu_toL2 on the interface.
    L2Subsystem l2sub <- mkL2Subsystem;
    if (valueOf(NUM_SPILL_ENDPOINTS) > valueOf(L2MUX_NUM_PMU))
        error("the local L2 has " + integerToString(valueOf(L2MUX_NUM_PMU))
              + " ports for " + integerToString(valueOf(NUM_SPILL_ENDPOINTS))
              + " memory endpoints; pass -D CACHE_CHIP_NUM_PMU");
    for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
        mkConnection(spill_units[e].toL2, l2sub.pmu_ports[e]);
`endif
`endif

    // One rule per client: sampling all wants in a single rule makes BSC schedule/codegen a
    // cross-product across every PMU (huge VP muxes, multi-GB compile RAM).
    // No fire_when_enabled on samples: they write oc_*_want; offchip_credit_arb reads it —
    // fire_when_enabled on samples can starve the arb (grants stuck, IO/PMU credit-gated).
    for (Integer j = 0; j < n_io; j = j + 1) begin
        rule oc_sample_io_offchip_want;
            oc_rd_want[j] <= io_units[j].offchip_read_credit_wanted();
`ifdef DAM_PHASED_READS
            oc_rd_phase[j] <= io_units[j].offchip_read_phase;
`endif
            oc_wr_want[j] <= io_units[j].offchip_write_credit_wanted();
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule oc_sample_pmu_offchip_want;
            oc_rd_want[n_io + i] <= pmu_units[i].offchip_read_credit_wanted();
            oc_wr_want[n_io + i] <= pmu_units[i].offchip_write_credit_wanted();
        endrule
    end
    // Three embedded PMUs share one external credit client per MMU. Fair
    // local selection preserves the existing eight-client DAM grant envelope.
    for (Integer m = 0; m < n_mmu; m = m + 1) begin
        Reg#(UInt#(2)) read_rr <- mkReg(0);
        Reg#(UInt#(2)) write_rr <- mkReg(0);
        rule oc_sample_mmu_offchip_want;
            Bool rd = False; Bool wr = False;
            for (Integer b = 0; b < 3; b = b + 1) begin
                rd = rd || matmul_spill[m][b].offchip_read_credit_wanted();
                wr = wr || matmul_spill[m][b].offchip_write_credit_wanted();
            end
            oc_rd_want[n_io+n_pmu+m] <= rd;
            oc_wr_want[n_io+n_pmu+m] <= wr;
        endrule
        rule oc_drive_mmu_grants;
            Bool rd_found = False; Bool wr_found = False;
            UInt#(2) rd_choice = 0; UInt#(2) wr_choice = 0;
            for (Integer offset = 0; offset < 3; offset = offset + 1) begin
                UInt#(3) ri = zeroExtend(read_rr) + fromInteger(offset);
                UInt#(3) wi = zeroExtend(write_rr) + fromInteger(offset);
                if (ri >= 3) ri = ri - 3;
                if (wi >= 3) wi = wi - 3;
                for (Integer b = 0; b < 3; b = b + 1) begin
                    if (!rd_found && ri == fromInteger(b) && matmul_spill[m][b].offchip_read_credit_wanted()) begin
                        rd_found = True; rd_choice = fromInteger(b);
                    end
                    if (!wr_found && wi == fromInteger(b) && matmul_spill[m][b].offchip_write_credit_wanted()) begin
                        wr_found = True; wr_choice = fromInteger(b);
                    end
                end
            end
            Bool rg = ocReadGranted(n_io+n_pmu+m) && rd_found;
            Bool wg = ocWriteGranted(n_io+n_pmu+m) && wr_found;
            for (Integer b = 0; b < 3; b = b + 1) begin
                matmul_spill[m][b].offchip_read_credit_grant(rg && rd_choice == fromInteger(b));
                matmul_spill[m][b].offchip_write_credit_grant(wg && wr_choice == fromInteger(b));
            end
            if (rg) read_rr <= rd_choice == 2 ? 0 : rd_choice + 1;
            if (wg) write_rr <= wr_choice == 2 ? 0 : wr_choice + 1;
        endrule
    end
`ifdef USE_CACHE_MEMORY
`ifdef CACHE_LOCAL_L2
    // The shared L2 is the only off-chip client on the cache backend: every
    // memory endpoint reports False, and all their misses funnel through here.
    // It takes the slot after the MMU clients (see OFFCHIP_CREDIT_CLIENTS).
    // Under NODE_LAYOUT the L2 is in another node and registers itself there.
    rule oc_sample_l2_offchip_want;
        oc_rd_want[n_io + n_pmu + n_mmu] <= l2sub.offchip_read_credit_wanted();
        oc_wr_want[n_io + n_pmu + n_mmu] <= l2sub.offchip_write_credit_wanted();
    endrule
`endif
`endif
    // Slots [n_oci .. OFFCHIP_HUB_MAX_CLIENTS) stay False (Reg reset). Do not add per-index
    // clear rules: each would write oc_*_want and conflict with offchip_credit_arb reading
    // the full vector — dozens of fire_when_enabled clears starve the arbiter (grants stuck
    // false; IO read path never opens in sim).

    for (Integer i = 0; i < n_io; i = i + 1) begin
        rule oc_drive_io_grants;
            io_units[i].offchip_read_credit_grant(ocReadGranted(i));
`ifdef DAM_PHASED_READS
            io_units[i].offchip_read_grant_phase(ext_rd_phase[i]);
`endif
            io_units[i].offchip_write_credit_grant(ocWriteGranted(i));
        endrule
    end
    for (Integer i = 0; i < n_pmu; i = i + 1) begin
        rule oc_drive_pmu_grants;
            pmu_units[i].offchip_read_credit_grant(ocReadGranted(n_io + i));
            pmu_units[i].offchip_write_credit_grant(ocWriteGranted(n_io + i));
        endrule
    end
`ifdef USE_CACHE_MEMORY
`ifdef CACHE_LOCAL_L2
    rule oc_drive_l2_grants;
        l2sub.offchip_read_credit_grant(ocReadGranted(n_io + n_pmu + n_mmu));
        l2sub.offchip_write_credit_grant(ocWriteGranted(n_io + n_pmu + n_mmu));
    endrule
`endif
`endif

    Reg#(UInt#(64)) oc_cnt_rd_stall <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_wr_stall <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_rd_grant <- mkReg(0);
    Reg#(UInt#(64)) oc_cnt_wr_grant <- mkReg(0);
    Reg#(UInt#(32)) oc_mon_cc <- mkReg(0);
    rule oc_credit_monitor;
        oc_mon_cc <= oc_mon_cc + 1;
        UInt#(64) rd_s = 0; UInt#(64) wr_s = 0;
        UInt#(64) rd_g = 0; UInt#(64) wr_g = 0;
        for (Integer j = 0; j < n_oci; j = j + 1) begin
            Bool rw = readReg(oc_rd_want[j]);
            Bool ww = readReg(oc_wr_want[j]);
            Bool rg = ocReadGranted(j);
            Bool wg = ocWriteGranted(j);
            if (rw && !rg) rd_s = rd_s + 1;
            if (ww && !wg) wr_s = wr_s + 1;
            if (rg) rd_g = rd_g + 1;
            if (wg) wr_g = wr_g + 1;
        end
        oc_cnt_rd_stall <= oc_cnt_rd_stall + rd_s;
        oc_cnt_wr_stall <= oc_cnt_wr_stall + wr_s;
        oc_cnt_rd_grant <= oc_cnt_rd_grant + rd_g;
        oc_cnt_wr_grant <= oc_cnt_wr_grant + wr_g;
        if (oc_mon_cc % 1024 == 0)
            $display("[OC_CREDIT] cc=%0d rd_grants=%0d rd_stalls=%0d wr_grants=%0d wr_stalls=%0d",
                oc_mon_cc, oc_cnt_rd_grant, oc_cnt_rd_stall, oc_cnt_wr_grant, oc_cnt_wr_stall);
    endrule

    // Wire units into the VC interconnect through per-(unit,port) handshake bridges.
    // Each bridge carries data transparently and additionally injects/intercepts the
    // handshake request/response control packets over the fabric (see mkHandshakeFabricBridge).
`ifdef HYBRID_VC
`ifdef HYBRID_PSG_TILES
    Vector#(HETERO_IC_HEIGHT,Vector#(HybridLocalWidth,TileEdges)) physical=newVector;
    Vector#(HETERO_IC_HEIGHT,Vector#(HybridLocalWidth,BlankTile)) blanks=newVector;
`ifdef DAM_LOCAL_GATEWAY
    let gateway <- mkGatewayTile(Location{x:truncate(x_off),y:truncate(y_off)});
`endif
    function Bool gatewayAt(Integer x,Integer y);
`ifdef DAM_LOCAL_GATEWAY
        return x==0 && y==0;
`else
        return False;
`endif
    endfunction
    function Bool occupied(Integer x,Integer y);
        Bool found=False;
        for(Integer i=0;i<valueOf(NUM_IO);i=i+1) found=found || (io_x(i)==fromInteger(x) && io_y(i)==fromInteger(y));
        for(Integer i=0;i<valueOf(NUM_CU);i=i+1) found=found || (cu_x(i)==fromInteger(x) && cu_y(i)==fromInteger(y));
        for(Integer i=0;i<valueOf(NUM_MMU);i=i+1) found=found || (mmu_x(i)==fromInteger(x) && mmu_y(i)==fromInteger(y));
        for(Integer i=0;i<valueOf(NUM_PMU);i=i+1) found=found || (pmu_gx(i)==fromInteger(x) && pmu_gy(i)==fromInteger(y));
        return found;
    endfunction
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        physical[y]=newVector;blanks[y]=newVector;
        for(Integer x=0;x<valueOf(HybridLocalWidth);x=x+1) begin
            // Occupied slots are assigned to their real unit below. No alias
            // to a gateway is synthesized for non-gateway partitions.
`ifdef DAM_LOCAL_GATEWAY
            if(gatewayAt(x,y)) physical[y][x]=gateway.links;
`endif
            if(!occupied(x,y) && !gatewayAt(x,y)) begin
                Location b_loc = Location{x:abs_x(fromInteger(x)),y:abs_y(fromInteger(y))};
                let blank <- (((x + y) % 2) == 0) ? mkBlankTile(b_loc) : mkBlankTileBypass(b_loc);
                blanks[y][x]=blank;physical[y][x]=blank.links;
            end
        end
    end
    for(Integer i=0;i<valueOf(NUM_IO);i=i+1) begin
        physical[io_y(i)][io_x(i)]=interface TileEdges;
            interface north=io_units[i].north;
            interface south=io_units[i].south;
            interface west=io_units[i].west;
            interface east=io_units[i].east;
        endinterface;
    end
    for(Integer i=0;i<valueOf(NUM_CU);i=i+1) begin
        physical[cu_y(i)][cu_x(i)]=interface TileEdges;
            interface north=compute_units[i].north;
            interface south=compute_units[i].south;
            interface west=compute_units[i].west;
            interface east=compute_units[i].east;
        endinterface;
    end
    for(Integer i=0;i<valueOf(NUM_MMU);i=i+1) begin
        physical[mmu_y(i)][mmu_x(i)]=interface TileEdges;
            interface north=matmul_units[i].north;
            interface south=matmul_units[i].south;
            interface west=matmul_units[i].west;
            interface east=matmul_units[i].east;
        endinterface;
    end
    for(Integer i=0;i<valueOf(NUM_PMU);i=i+1) begin
        physical[pmu_gy(i)][pmu_gx(i)]=interface TileEdges;
            interface north=pmu_units[i].north;
            interface south=pmu_units[i].south;
            interface west=pmu_units[i].west;
            interface east=pmu_units[i].east;
        endinterface;
    end
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1)
        for(Integer x=0;x<valueOf(HybridLocalWidth);x=x+1) begin
            if(x+1<valueOf(HybridLocalWidth)) mkPhysicalPair(physical[y][x].east,physical[y][x+1].west);
            if(y+1<valueOf(HETERO_IC_HEIGHT)) mkPhysicalPair(physical[y][x].south,physical[y+1][x].north);
        end
`ifdef DAM_LOCAL_UPPER
    mkPhysicalPair(gateway.upper,comm_unit.local_mesh);
`endif
    Vector#(HETERO_IC_HEIGHT,HybridMeshEdge) packed_left=newVector;
    Vector#(HETERO_IC_HEIGHT,HybridMeshEdge) packed_right=newVector;
    Vector#(HETERO_IC_WIDTH,HybridMeshEdge) packed_top=newVector;
    Vector#(HETERO_IC_WIDTH,HybridMeshEdge) packed_bottom=newVector;
`ifdef DAM_SPLIT_LOWER
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        packed_left[y]=physical[y][0].west;
        packed_right[y]=physical[y][valueOf(HybridLocalWidth)-1].east;
    end
    for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1) begin
        packed_top[x]=physical[0][x].north;
        packed_bottom[x]=physical[valueOf(HETERO_IC_HEIGHT)-1][x].south;
    end
`elsif DAM_PARTITION_LOCAL
    for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        packed_left[y]=physical[y][0].west;
        packed_right[y]=physical[y][valueOf(HybridLocalWidth)-1].east;
    end
    for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1) begin
        packed_top[x]=physical[0][x].north;
        packed_bottom[x]=physical[valueOf(HETERO_IC_HEIGHT)-1][x].south;
    end
`else
    packed_left[0]=comm_unit.links.west;packed_right[0]=comm_unit.links.east;
    packed_top[0]=comm_unit.links.north;packed_bottom[0]=comm_unit.links.south;
    for(Integer y=1;y<valueOf(HETERO_IC_HEIGHT);y=y+1) begin
        packed_left[y]=physical[y][0].west;packed_right[y]=physical[y][valueOf(HybridLocalWidth)-1].east;
    end
    for(Integer x=1;x<valueOf(HETERO_IC_WIDTH);x=x+1) begin
        packed_top[x]=physical[0][x-1].north;packed_bottom[x]=physical[valueOf(HETERO_IC_HEIGHT)-1][x-1].south;
    end
`endif
    rule packed_progress;
        Bool changed=False;
`ifdef DAM_LOCAL_UPPER
        changed=comm_unit.traffic_active;
`endif
        for(Integer i=0;i<valueOf(NUM_IO);i=i+1) changed=changed || io_units[i].traffic_active;
        for(Integer i=0;i<valueOf(NUM_CU);i=i+1) changed=changed || compute_units[i].traffic_active;
        for(Integer i=0;i<valueOf(NUM_MMU);i=i+1) changed=changed || matmul_units[i].traffic_active;
        for(Integer i=0;i<valueOf(NUM_PMU);i=i+1) changed=changed || pmu_units[i].traffic_active;
        if(changed) rg_act_inject<=True;
    endrule
`else
`ifdef DAM_LOCAL_UPPER
    Vector#(COMM_PORTS,HybridHandshakeBridge) comm_bridges=newVector;
    for(Integer p=0;p<valueOf(COMM_PORTS);p=p+1)
        comm_bridges[p] <- mkHybridHandshakeFabricBridge(comm_location,p,
            comm_unit.sends[p],comm_unit.recvs[p],comm_unit.public_output_handshakes[p],
            comm_unit.get_port_responses[p],comm_unit.scheduler_requests[p],
            hybrid_interconnect.collective.sources[p],hybrid_interconnect.collective.destinations[p]);
    rule collective_transport_idle;
        Bool idle=True;
        for(Integer p=0;p<valueOf(COMM_PORTS);p=p+1) idle=idle && comm_bridges[p].idle;
        comm_unit.transport_idle(idle);
    endrule
`endif
    Vector#(NUM_IO, Vector#(NUM_PORTS, HybridHandshakeBridge)) io_bridges = newVector;
    Vector#(NUM_CU, Vector#(NUM_PORTS, HybridHandshakeBridge)) cu_bridges = newVector;
    Vector#(NUM_MMU, Vector#(NUM_PORTS, HybridHandshakeBridge)) mmu_bridges = newVector;
    Vector#(NUM_PMU, Vector#(NUM_PORTS, HybridHandshakeBridge)) pmu_bridges = newVector;
    for(Integer i=0; i<valueOf(NUM_IO); i=i+1) begin
        Location loc=Location{x:abs_x(io_x(i)),y:abs_y(io_y(i))};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            io_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                io_units[i].sends[p],io_units[i].recvs[p],io_units[i].public_output_handshakes[p],
                io_units[i].get_port_responses[p],io_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[io_y(i)][io_x(i)].sources[p],
                hybrid_interconnect.nodes[io_y(i)][io_x(i)].destinations[p]);
        rule transport_idle;
`ifdef CHIPLET_IO_PMU
            Bool input_idle=True;
            Bool output_idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
                input_idle=input_idle && io_bridges[i][p].input_idle;
                output_idle=output_idle && io_bridges[i][p].output_idle;
            end
            io_units[i].context_transport_idle(input_idle,output_idle);
`else
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && io_bridges[i][p].idle;
            io_units[i].transport_idle(idle);
`endif
        endrule
    end
    for(Integer i=0; i<valueOf(NUM_CU); i=i+1) begin
        Location loc=Location{x:abs_x(cu_x(i)),y:abs_y(cu_y(i))};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            cu_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                compute_units[i].sends[p],compute_units[i].recvs[p],compute_units[i].public_output_handshakes[p],
                compute_units[i].get_port_responses[p],compute_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[cu_y(i)][cu_x(i)].sources[p],
                hybrid_interconnect.nodes[cu_y(i)][cu_x(i)].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && cu_bridges[i][p].idle;
            compute_units[i].transport_idle(idle);
        endrule
    end
    for(Integer i=0; i<valueOf(NUM_MMU); i=i+1) begin
        Location loc=Location{x:abs_x(mmu_x(i)),y:abs_y(mmu_y(i))};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            mmu_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                matmul_units[i].sends[p],matmul_units[i].recvs[p],matmul_units[i].public_output_handshakes[p],
                matmul_units[i].get_port_responses[p],matmul_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[mmu_y(i)][mmu_x(i)].sources[p],
                hybrid_interconnect.nodes[mmu_y(i)][mmu_x(i)].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && mmu_bridges[i][p].idle;
            matmul_units[i].transport_idle(idle);
        endrule
    end
    for(Integer i=0; i<valueOf(NUM_PMU); i=i+1) begin
        XLoc x=pmu_gx(fromInteger(i)); YLoc y=pmu_gy(fromInteger(i));
        Location loc=Location{x:abs_x(x),y:abs_y(y)};
        for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
            pmu_bridges[i][p] <- mkHybridHandshakeFabricBridge(loc,p,
                pmu_units[i].sends[p],pmu_units[i].recvs[p],pmu_units[i].public_output_handshakes[p],
                pmu_units[i].get_port_responses[p],pmu_units[i].scheduler_requests[p],
                hybrid_interconnect.nodes[y][x].sources[p],hybrid_interconnect.nodes[y][x].destinations[p]);
        rule transport_idle;
            Bool idle=True;
            for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) idle=idle && pmu_bridges[i][p].idle;
            pmu_units[i].transport_idle(idle);
        endrule
    end
    // Metadata snapshots count committed arrivals, including identical payloads.
    // A stalled flit never changes these counters and cannot mask a deadlock.
    Vector#(HETERO_IC_HEIGHT,Vector#(HETERO_IC_WIDTH,PulseWire)) hybrid_progress <- replicateM(replicateM(mkPulseWire));
    for(Integer y=0; y<valueOf(HETERO_IC_HEIGHT); y=y+1)
        for(Integer x=0; x<valueOf(HETERO_IC_WIDTH); x=x+1) begin
            Vector#(NUM_PORTS,Reg#(HybridDeliveryStats)) previous <- replicateM(mkReg(unpack(0)));
            rule detect_hybrid_progress;
                Bool changed=False;
                for(Integer p=0; p<valueOf(NUM_PORTS); p=p+1) begin
                    let now=hybrid_interconnect.nodes[y][x].delivery_stats[p];
                    previous[p]<=now;
                    changed=changed || now!=previous[p];
                end
                if(changed) hybrid_progress[y][x].send;
            endrule
        end
`ifdef DAM_LOCAL_UPPER
    Vector#(COMM_PORTS,Reg#(HybridUpperDeliveryStats)) previous_comm <- replicateM(mkReg(unpack(0)));
    PulseWire comm_progress <- mkPulseWire;
    rule detect_comm_progress;
        Bool changed=False;
        for(Integer p=0;p<valueOf(COMM_PORTS);p=p+1) begin
            let now=hybrid_interconnect.collective.delivery_stats[p];
            previous_comm[p]<=now;
            changed=changed || now!=previous_comm[p];
        end
        if(changed) comm_progress.send;
    endrule
`endif
    rule collect_hybrid_progress;
        Bool changed=False;
`ifdef DAM_LOCAL_UPPER
        changed=comm_progress;
`endif
        for(Integer y=0;y<valueOf(HETERO_IC_HEIGHT);y=y+1)
            for(Integer x=0;x<valueOf(HETERO_IC_WIDTH);x=x+1)
                changed=changed || hybrid_progress[y][x];
        if(changed) rg_act_inject<=True;
    endrule
`endif
`ifndef SYNTHESIS
    // Optional per-link context demand sidecar emitted by run_flow / DAM from
    // PackedConfigs.bsv (see hardware/res/hybrid_ctx_demand.py). Absent or
    // empty files load 0 entries, keeping legacy/flat behavior unchanged.
    Reg#(Bool) ctx_demand_opened <- mkReg(False);
    Reg#(Bool) ctx_demand_loaded <- mkReg(False);
    Reg#(File) ctx_demand_file <- mkReg(InvalidFile);

    function Bit#(4) hexNibble(Int#(32) ch);
        if (ch >= 48 && ch <= 57) return truncate(pack(ch - 48));
        else if (ch >= 65 && ch <= 70) return truncate(pack(ch - 55));
        else if (ch >= 97 && ch <= 102) return truncate(pack(ch - 87));
        else return 0;
    endfunction

    function Bool isHexChar(Int#(32) ch);
        return (ch >= 48 && ch <= 57) || (ch >= 65 && ch <= 70) || (ch >= 97 && ch <= 102);
    endfunction

    function Maybe#(HybridDirection) decodeHybridDir(Bit#(3) d);
        case (d)
            3'd0: return tagged Valid HNorth;
            3'd1: return tagged Valid HSouth;
            3'd2: return tagged Valid HWest;
            3'd3: return tagged Valid HEast;
`ifdef HYBRID_HIERARCHICAL
            3'd4: return tagged Valid HGateway;
`endif
            default: return tagged Invalid;
        endcase
    endfunction

    rule open_ctx_demand (location_set && !ctx_demand_opened && !ctx_demand_loaded);
        File f <- $fopen("hybrid_ctx_demand.hex", "r");
        ctx_demand_opened <= True;
        if (f == InvalidFile) begin
            ctx_demand_loaded <= True;
        end else begin
            ctx_demand_file <= f;
        end
    endrule

    rule load_ctx_demand (location_set && ctx_demand_opened && !ctx_demand_loaded);
        Int#(32) c0 <- $fgetc(ctx_demand_file);
        if (c0 == -1) begin
            $fclose(ctx_demand_file);
            ctx_demand_loaded <= True;
        end else if (isHexChar(c0)) begin
            Bit#(32) word = zeroExtend(hexNibble(c0));
            Bool ok = True;
            for (Integer k = 1; k < 8; k = k + 1) begin
                Int#(32) ck <- $fgetc(ctx_demand_file);
                if (isHexChar(ck)) begin
                    word = (word << 4) | zeroExtend(hexNibble(ck));
                end else begin
                    ok = False;
                end
            end
            if (!ok) begin
                $fclose(ctx_demand_file);
                ctx_demand_loaded <= True;
            end else begin
                Int#(32) eol <- $fgetc(ctx_demand_file);
                if (eol == -1) begin
                    $fclose(ctx_demand_file);
                    ctx_demand_loaded <= True;
                end
                UInt#(8) rx = unpack(word[31:24]);
                UInt#(8) ry = unpack(word[23:16]);
                Bool is_upper = (word[15] == 1'b1);
                Bit#(3) dir_code = word[14:12];
                HybridContextID ctx = unpack(word[11:7]);
                HybridContextRemaining cnt = unpack(word[6:1]);
                Location base = fromMaybe(Location { x: truncate(x_off), y: truncate(y_off) }, runtime_location);
                UInt#(8) bx = zeroExtend(base.x);
                UInt#(8) by = zeroExtend(base.y);
                if (decodeHybridDir(dir_code) matches tagged Valid .inc) begin
`ifdef HYBRID_PSG_TILES
                    if (is_upper) begin
`ifdef DAM_LOCAL_UPPER
                        if (rx == bx && ry == by)
                            comm_unit.set_ctx_demand(inc, ctx, cnt);
`endif
                    end else if (rx >= bx && ry >= by) begin
                        UInt#(8) lx = rx - bx;
                        UInt#(8) ly = ry - by;
`ifdef DAM_LOCAL_GATEWAY
                        if (lx == 0 && ly == 0)
                            gateway.set_ctx_demand(inc, ctx, cnt);
`endif
                        for (Integer y = 0; y < valueOf(HETERO_IC_HEIGHT); y = y + 1)
                            for (Integer x = 0; x < valueOf(HybridLocalWidth); x = x + 1)
                                if (!occupied(x, y) && !gatewayAt(x, y) && ly == fromInteger(y) && lx == fromInteger(x))
                                    blanks[y][x].set_ctx_demand(inc, ctx, cnt);
                        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1)
                            if (ly == zeroExtend(io_y(i)) && lx == zeroExtend(io_x(i)))
                                io_units[i].set_ctx_demand(inc, ctx, cnt);
                        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1)
                            if (ly == zeroExtend(cu_y(i)) && lx == zeroExtend(cu_x(i)))
                                compute_units[i].set_ctx_demand(inc, ctx, cnt);
                        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1)
                            if (ly == zeroExtend(mmu_y(i)) && lx == zeroExtend(mmu_x(i)))
                                matmul_units[i].set_ctx_demand(inc, ctx, cnt);
                        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1)
                            if (ly == zeroExtend(pmu_gy(i)) && lx == zeroExtend(pmu_gx(i)))
                                pmu_units[i].set_ctx_demand(inc, ctx, cnt);
                    end
`else
                    if (is_upper) begin
`ifdef DAM_LOCAL_UPPER
                        if (rx == bx && ry == by)
                            hybrid_interconnect.collective.fabric.set_ctx_demand(inc, ctx, cnt);
`endif
                    end else if (rx >= bx && ry >= by) begin
                        UInt#(8) lx = rx - bx;
                        UInt#(8) ly = ry - by;
                        for (Integer y = 0; y < valueOf(HETERO_IC_HEIGHT); y = y + 1)
                            for (Integer x = 0; x < valueOf(HETERO_IC_WIDTH); x = x + 1)
                                if (ly == fromInteger(y) && lx == fromInteger(x))
                                    hybrid_interconnect.nodes[y][x].fabric.set_ctx_demand(inc, ctx, cnt);
                    end
`endif
                end
            end
        end
    endrule
`endif
`else
    Vector#(NUM_IO, Vector#(NUM_PORTS, HandshakeFabricBridge)) io_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1) begin
        io_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            io_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                io_units[i].sends[p], io_units[i].recvs[p],
                io_units[i].public_output_handshakes, io_units[i].get_port_responses[p],
                vc_interconnect.recv[io_y(fromInteger(i))][io_x(fromInteger(i))][p],
                vc_interconnect.get[io_y(fromInteger(i))][io_x(fromInteger(i))][p],
                vc_interconnect.get_ctrl[io_y(fromInteger(i))][io_x(fromInteger(i))][p]);
        end
    end
    Vector#(NUM_CU, Vector#(NUM_PORTS, HandshakeFabricBridge)) cu_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1) begin
        cu_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            cu_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                compute_units[i].sends[p], compute_units[i].recvs[p],
                compute_units[i].public_output_handshakes, compute_units[i].get_port_responses[p],
                vc_interconnect.recv[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p],
                vc_interconnect.get[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p],
                vc_interconnect.get_ctrl[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p]);
        end
    end
    Vector#(NUM_MMU, Vector#(NUM_PORTS, HandshakeFabricBridge)) mmu_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1) begin
        mmu_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            mmu_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                matmul_units[i].sends[p], matmul_units[i].recvs[p],
                matmul_units[i].public_output_handshakes, matmul_units[i].get_port_responses[p],
                vc_interconnect.recv[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p],
                vc_interconnect.get[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p],
                vc_interconnect.get_ctrl[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p]);
        end
    end
    Vector#(NUM_PMU, Vector#(NUM_PORTS, HandshakeFabricBridge)) pmu_bridges = newVector;
    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
        pmu_bridges[i] = newVector;
        Location loc = Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) };
        for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
            pmu_bridges[i][p] <- mkHandshakeFabricBridge(loc, p,
                pmu_units[i].sends[p], pmu_units[i].recvs[p],
                pmu_units[i].public_output_handshakes, pmu_units[i].get_port_responses[p],
                vc_interconnect.recv[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p],
                vc_interconnect.get[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p],
                vc_interconnect.get_ctrl[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p]);
        end
    end

    // IC activity probes for deadlock detection: activity = a port's observable
    // state CHANGED since the last cycle, not mere flit presence (a flit parked
    // at a blocked egress port -- GH #2's stuck MMU-bound data -- presents the
    // same value forever and would read as permanently "active", defeating the
    // watchdog). Every unit/port of every type is covered, not just index 0:
    // sampling only unit-index-0 previously let a placement that simply never
    // routes any live stream through that one tile go dark to the watchdog for
    // its whole steady-state run, even while the rest of the fabric was
    // genuinely still making progress (the tc=1024 false "DEADLOCK DETECTED").
    Vector#(NUM_IO,  Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_io  <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(NUM_PMU, Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_pmu <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(NUM_MMU, Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_mmu <- replicateM(replicateM(mkReg(tagged Invalid)));
    Vector#(NUM_CU,  Vector#(NUM_PORTS, Reg#(Maybe#(ChannelMessageBits)))) rg_prev_probe_cu  <- replicateM(replicateM(mkReg(tagged Invalid)));
    rule detect_io_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_IO)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[io_y(fromInteger(i))][io_x(fromInteger(i))][p].dataout();
                rg_prev_probe_io[i][p] <= cur;
                if (cur != rg_prev_probe_io[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_io <= True;
    endrule
    rule detect_pmu_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[pmu_gy(fromInteger(i))][pmu_gx(fromInteger(i))][p].dataout();
                rg_prev_probe_pmu[i][p] <= cur;
                if (cur != rg_prev_probe_pmu[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_pmu <= True;
    endrule
    rule detect_mmu_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_MMU)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[mmu_y(fromInteger(i))][mmu_x(fromInteger(i))][p].dataout();
                rg_prev_probe_mmu[i][p] <= cur;
                if (cur != rg_prev_probe_mmu[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_mmu <= True;
    endrule
    rule detect_cu_egress;
        Bool changed = False;
        for (Integer i = 0; i < fromInteger(valueOf(NUM_CU)); i = i + 1) begin
            for (Integer p = 0; p < fromInteger(valueOf(NUM_PORTS)); p = p + 1) begin
                let cur = vc_interconnect.get_maybe[cu_y(fromInteger(i))][cu_x(fromInteger(i))][p].dataout();
                rg_prev_probe_cu[i][p] <= cur;
                if (cur != rg_prev_probe_cu[i][p])
                    changed = True;
            end
        end
        if (changed)
            rg_act_egress_cu <= True;
    endrule

`endif
`ifdef DAM_SPLIT_LOWER
    Vector#(LAYOUT_MESH_ENDPOINTS,PMUSpillEndpoint) mesh_units=newVector;
    Vector#(LAYOUT_REMOTE_EXPORTS,DamSpillReport) remote_exports=newVector;
    Vector#(LAYOUT_REMOTE_PROXIES,DamSpillProxy) remote_proxies=newVector;
    for(Integer e=0;e<valueOf(NUM_SPILL_ENDPOINTS);e=e+1) mesh_units[e]=spill_units[e];
    for(Integer r=0;r<valueOf(LAYOUT_REMOTE_EXPORTS);r=r+1)
        remote_exports[r] <- mkDamSpillExport(spill_units[layout_remote_export_endpoint(r)],
            valueOf(DamRemoteLaneBase)+25*r,seam_frame);
    for(Integer r=0;r<valueOf(LAYOUT_REMOTE_PROXIES);r=r+1) begin
        remote_proxies[r] <- mkDamSpillProxy(valueOf(DamRemoteLaneBase)+25*(valueOf(LAYOUT_REMOTE_EXPORTS)+r),seam_frame);
        mesh_units[valueOf(NUM_SPILL_ENDPOINTS)+r]=remote_proxies[r].endpoint;
    end
    function Bool localEndpoint(Integer e)=layout_endpoint_local(e)==1;
`else
    let mesh_units=spill_units;
    function Bool localEndpoint(Integer e)=True;
`endif
    // Every occupied memory endpoint participates, including embedded MMU PMUs.
    // Neighbor traffic: every tile-carrying NoC message, counted once at its
    // sender (stores to a host, load replies, accumulate updates and drains).
    Vector#(NUM_SPILL_ENDPOINTS, Reg#(UInt#(64))) noc_data_sends <- replicateM(mkReg(0));
    for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1) begin
      if(localEndpoint(e)) begin
        rule inject_noc;
            let bits <- spill_units[e].bfs_noc_out.get;
            PMUNocMsg msg = unpack(bits);
            if (msg.operation == NocData || msg.operation == NocAccumUpdate
                || msg.operation == NocAccumDrain || msg.operation == NocAccumRetileDrain)
                noc_data_sends[e] <= noc_data_sends[e] + 1;
            noc_mesh.inject[spill_y(e)][spill_x(e)].put(bits);
        endrule
        mkConnection(noc_mesh.eject[spill_y(e)][spill_x(e)], spill_units[e].bfs_noc_in);
      end
    end
`ifdef DAM_SPLIT_LOWER
    for(Integer r=0;r<valueOf(LAYOUT_REMOTE_PROXIES);r=r+1) begin
        Integer e=valueOf(NUM_SPILL_ENDPOINTS)+r;
        mkConnection(mesh_units[e].bfs_noc_out,noc_mesh.inject[spill_y(e)][spill_x(e)]);
        mkConnection(noc_mesh.eject[spill_y(e)][spill_x(e)],mesh_units[e].bfs_noc_in);
    end
`endif
    for (Integer y = 0; y < valueOf(NEIGHBOR_HEIGHT); y = y + 1) begin
        for (Integer x = 0; x < valueOf(NEIGHBOR_WIDTH); x = x + 1) begin
            Integer e = spill_slot(x,y);
            for (Integer axis = 0; axis < 2; axis = axis + 1) begin
                Integer nx = x + (axis == 0 ? 1 : 0);
                Integer ny = y + (axis == 1 ? 1 : 0);
                Integer other = spill_slot(nx,ny);
                Integer dir = axis == 0 ? 3 : 0;
                Integer rev = axis == 0 ? 2 : 1;
                if (nx < valueOf(NEIGHBOR_WIDTH) && ny < valueOf(NEIGHBOR_HEIGHT) && e >= 0 && other >= 0) begin
                    mkConnection(mesh_units[e].bfs_out_req_space[dir], mesh_units[other].bfs_in_req_space[rev]);
                    mkConnection(mesh_units[other].bfs_out_req_space[rev], mesh_units[e].bfs_in_req_space[dir]);
                    mkConnection(mesh_units[e].bfs_out_rsp_space[dir], mesh_units[other].bfs_in_rsp_space[rev]);
                    mkConnection(mesh_units[other].bfs_out_rsp_space[rev], mesh_units[e].bfs_in_rsp_space[dir]);
                    mkConnection(mesh_units[e].bfs_out_dealloc[dir], mesh_units[other].bfs_in_dealloc[rev]);
                    mkConnection(mesh_units[other].bfs_out_dealloc[rev], mesh_units[e].bfs_in_dealloc[dir]);
                    mkConnection(mesh_units[e].bfs_out_upd[dir], mesh_units[other].bfs_in_upd[rev]);
                    mkConnection(mesh_units[e].bfs_out_accum_ack[dir], mesh_units[other].bfs_in_accum_ack[rev]);
                    mkConnection(mesh_units[other].bfs_out_upd[rev], mesh_units[e].bfs_in_upd[dir]);
                    mkConnection(mesh_units[other].bfs_out_accum_ack[rev], mesh_units[e].bfs_in_accum_ack[dir]);
                    mkConnection(mesh_units[e].bfs_out_req_data[dir], mesh_units[other].bfs_in_req_data[rev]);
                    mkConnection(mesh_units[other].bfs_out_req_data[rev], mesh_units[e].bfs_in_req_data[dir]);
                end
            end
        end
    end
    // An endpoint in an edge slot talks to the adjacent node through that
    // side's direction; its in-node links never use it.
    module mkSpillEdge#(SpillLane#(PMUNocBits) noc_lane, Integer x, Integer y, Integer dir)(SpillEdge);
        Integer e = spill_slot(x, y);
        String name = "(" + integerToString(x) + "," + integerToString(y) + ") dir " + integerToString(dir);
        SpillLane#(PMUReqSpaceBits) req_space_lane;
        SpillLane#(PMURspSpaceBits) rsp_space_lane;
        SpillLane#(PMUDeallocBits) dealloc_lane;
        SpillLane#(PMUUpdBits) upd_lane;
        SpillLane#(PMUAccumCompletionBits) accum_ack_lane;
        SpillLane#(PMUReqDataBits) req_data_lane;
        if (e >= 0) begin
            req_space_lane <- mkSpillLane(mesh_units[e].bfs_in_req_space[dir], mesh_units[e].bfs_out_req_space[dir]);
            rsp_space_lane <- mkSpillLane(mesh_units[e].bfs_in_rsp_space[dir], mesh_units[e].bfs_out_rsp_space[dir]);
            dealloc_lane <- mkSpillLane(mesh_units[e].bfs_in_dealloc[dir], mesh_units[e].bfs_out_dealloc[dir]);
            upd_lane <- mkSpillLane(mesh_units[e].bfs_in_upd[dir], mesh_units[e].bfs_out_upd[dir]);
            accum_ack_lane <- mkSpillLane(mesh_units[e].bfs_in_accum_ack[dir], mesh_units[e].bfs_out_accum_ack[dir]);
            req_data_lane <- mkSpillLane(mesh_units[e].bfs_in_req_data[dir], mesh_units[e].bfs_out_req_data[dir]);
        end else begin
            req_space_lane <- mkUnusedSpillLane(name);
            rsp_space_lane <- mkUnusedSpillLane(name);
            dealloc_lane <- mkUnusedSpillLane(name);
            upd_lane <- mkUnusedSpillLane(name);
            accum_ack_lane <- mkUnusedSpillLane(name);
            req_data_lane <- mkUnusedSpillLane(name);
        end
        interface noc = noc_lane;
        interface req_space = req_space_lane;
        interface rsp_space = rsp_space_lane;
        interface dealloc = dealloc_lane;
        interface upd = upd_lane;
        interface accum_ack = accum_ack_lane;
        interface req_data = req_data_lane;
    endmodule
    Integer nw = valueOf(NEIGHBOR_WIDTH);
    Integer nh = valueOf(NEIGHBOR_HEIGHT);
    Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_lefts = newVector;
    Vector#(NEIGHBOR_HEIGHT, SpillEdge) spill_rights = newVector;
    Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_tops = newVector;
    Vector#(NEIGHBOR_WIDTH, SpillEdge) spill_bottoms = newVector;
    // PMUDir: N is +y (towards the bottom node), S is -y.
    for (Integer y = 0; y < nh; y = y + 1) begin
        spill_lefts[y] <- mkSpillEdge(noc_mesh.edge_left[y], 0, y, 2);
        spill_rights[y] <- mkSpillEdge(noc_mesh.edge_right[y], nw - 1, y, 3);
    end
    for (Integer x = 0; x < nw; x = x + 1) begin
        spill_tops[x] <- mkSpillEdge(noc_mesh.edge_top[x], x, 0, 1);
        spill_bottoms[x] <- mkSpillEdge(noc_mesh.edge_bottom[x], x, nh - 1, 0);
    end

    function Get#(AddressRequest) io_memory_requests(IOGroup io) = io.memory_requests;
    function Put#(Tile) io_memory_responses(IOGroup io) = io.memory_responses;

    // Location is a one-time transaction propagated before any configuration.
    // Constructor arguments above remain static: no Reg is passed through a
    // synthesized module boundary (which Bluesim does not support).
    function Action relocate(UInt#(32) x, UInt#(32) y, UInt#(32) scheduler_x, UInt#(32) scheduler_y);
      action
        if (x > fromInteger(valueOf(IC_MAX_WIDTH) - valueOf(HETERO_IC_WIDTH)) ||
            y > fromInteger(valueOf(IC_MAX_HEIGHT) - valueOf(HETERO_IC_HEIGHT))) begin
            $display("FAIL: chiplet location exceeds coordinate capacity (%0d,%0d)", x, y);
            $finish(1);
        end
        runtime_location <= tagged Valid Location { x: truncate(x), y: truncate(y) };
        location_set <= True;
`ifdef HYBRID_VC
`ifdef HYBRID_PSG_TILES
`ifdef DAM_LOCAL_GATEWAY
        gateway.set_location(Location{x:truncate(x),y:truncate(y)});
`endif
        for(Integer by=0;by<valueOf(HETERO_IC_HEIGHT);by=by+1)
            for(Integer bx=0;bx<valueOf(HybridLocalWidth);bx=bx+1)
                if(!occupied(bx,by) && !gatewayAt(bx,by))
                    blanks[by][bx].set_location(Location{x:truncate(x)+fromInteger(bx),y:truncate(y)+fromInteger(by)});
`else
        hybrid_interconnect.set_location(Location{x:truncate(x),y:truncate(y)});
`endif
`else
        vc_interconnect.set_topology(x, y, scheduler_x, scheduler_y);
`endif
`ifdef DAM_LOCAL_UPPER
        Location relocated_comm=Location{x:truncate(x),y:truncate(y)};
        comm_unit.set_location(relocated_comm);
`ifndef HYBRID_PSG_TILES
        for(Integer p=0;p<valueOf(COMM_PORTS);p=p+1) comm_bridges[p].set_location(relocated_comm);
`endif
`endif
        for (Integer i=0; i<valueOf(NUM_IO); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(io_x(i)), y: truncate(y) + to_yloc(io_y(i)) };
            io_units[i].set_location(loc);
`ifndef HYBRID_PSG_TILES
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                io_bridges[i][p].set_location(loc);
`endif
        end
        for (Integer i=0; i<valueOf(NUM_CU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(cu_x(i)), y: truncate(y) + to_yloc(cu_y(i)) };
            compute_units[i].set_location(loc);
`ifndef HYBRID_PSG_TILES
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                cu_bridges[i][p].set_location(loc);
`endif
        end
        for (Integer i=0; i<valueOf(NUM_MMU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(mmu_x(i)), y: truncate(y) + to_yloc(mmu_y(i)) };
            matmul_units[i].set_location(loc);
`ifndef HYBRID_PSG_TILES
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                mmu_bridges[i][p].set_location(loc);
`endif
        end
        for (Integer i=0; i<valueOf(NUM_PMU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(pmu_gx(fromInteger(i))), y: truncate(y) + to_yloc(pmu_gy(fromInteger(i))) };
            pmu_units[i].set_location(loc);
`ifndef HYBRID_PSG_TILES
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                pmu_bridges[i][p].set_location(loc);
`endif
        end
      endaction
    endfunction

`ifdef DAM_SPLIT_LOWER
    method Bit#(1024) seam_received;
        Bit#(1024) bits=0;
        for(Integer r=0;r<valueOf(LAYOUT_REMOTE_EXPORTS);r=r+1)
            bits=bits | (zeroExtend(remote_exports[r].received) << (valueOf(DamRemoteLaneBase)+25*r));
        for(Integer r=0;r<valueOf(LAYOUT_REMOTE_PROXIES);r=r+1)
            bits=bits | (zeroExtend(remote_proxies[r].report.received) << (valueOf(DamRemoteLaneBase)+25*(valueOf(LAYOUT_REMOTE_EXPORTS)+r)));
        return bits;
    endmethod
    method Bit#(1024) seam_sent;
        Bit#(1024) bits=0;
        for(Integer r=0;r<valueOf(LAYOUT_REMOTE_EXPORTS);r=r+1)
            bits=bits | (zeroExtend(remote_exports[r].sent) << (valueOf(DamRemoteLaneBase)+25*r));
        for(Integer r=0;r<valueOf(LAYOUT_REMOTE_PROXIES);r=r+1)
            bits=bits | (zeroExtend(remote_proxies[r].report.sent) << (valueOf(DamRemoteLaneBase)+25*(valueOf(LAYOUT_REMOTE_EXPORTS)+r)));
        return bits;
    endmethod
`endif
`ifdef HYBRID_VC
`ifndef SYNTHESIS
    Bool ctx_demand_ready = ctx_demand_loaded;
`else
    Bool ctx_demand_ready = True;
`endif
`else
    Bool ctx_demand_ready = True;
`endif

    interface decoder = instruction_decoder;

    method Action set_location(UInt#(32) x, UInt#(32) y) if (!location_set);
        relocate(x, y, x, y);
    endmethod
    method Action set_topology(UInt#(32) x, UInt#(32) y, UInt#(32) corner_x, UInt#(32) corner_y) if (!location_set);
        relocate(x, y, corner_x, corner_y);
    endmethod
    method Location location = fromMaybe(Location { x: truncate(x_off), y: truncate(y_off) }, runtime_location);

    method Action write_config(AnyGroupConfig cfg) if (location_set);
        case (cfg) matches
            tagged Tag_IO_3META .c:
`ifdef CHIPLET_IO_PMU
                for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].write_config(withIOPMU(c), c.ready);
            tagged Tag_IO_3META_PMU .c:
                for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].write_config(c, c.ready);
`else
                for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].write_config(c, c.ready);
            tagged Tag_IO_3META_PMU .c:
                $fatal(1, "IO_3META_PMU requires a chiplet build");
`endif
            tagged Tag_COMM .c:
`ifdef DAM_LOCAL_UPPER
                comm_unit.write_config(c,c.ready);
`elsif DAM_SPLIT_LOWER
                noAction; // Broadcast configuration belongs to the separate upper model.
`else
                $fatal(1,"COMM requires hierarchical interconnect");
`endif
            tagged Tag_COMPUTE_DIRECT .c:
                for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].write_config(c, c.ready);
            tagged Tag_MATMUL_2BUF_1BUF .c:
                for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) matmul_units[i].write_config(c, c.ready);
            tagged Tag_PMU_3META_COMPUTE .c:
                for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) pmu_units[i].write_config(c, c.ready);
            tagged Tag_META_CHAIN_3 .c:
                noAction;
        endcase
    endmethod

    method Action start() if (location_set && ctx_demand_ready);
`ifdef DAM_LOCAL_UPPER
        comm_unit.start();
`endif
        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) matmul_units[i].start();
        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) pmu_units[i].start();
    endmethod

    method Bool is_finished();
        Bool b = True;
`ifdef DAM_LOCAL_UPPER
        b=b && comm_unit.is_finished();
`endif
        for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) b = b && io_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) b = b && compute_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) b = b && matmul_units[i].is_finished();
        for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) b = b && pmu_units[i].is_finished();
        return b;
    endmethod

`ifdef DAM_GATEWAY_EDGE
`ifdef HYBRID_PSG_TILES
    interface upper_gateway = gateway.upper;
`else
    interface upper_gateway = hybrid_interconnect.edges.gateway;
`endif
`endif
    interface memory_requests = map(io_memory_requests, io_units);
    interface memory_responses = map(io_memory_responses, io_units);

`ifdef HYBRID_VC
`ifdef HYBRID_PSG_TILES
    interface hybrid_edge_left = packed_left;
`else
    interface hybrid_edge_left = hybrid_interconnect.edges.left;
`endif
`ifdef HYBRID_PSG_TILES
    interface hybrid_edge_right = packed_right;
`else
    interface hybrid_edge_right = hybrid_interconnect.edges.right;
`endif
`ifdef HYBRID_PSG_TILES
    interface hybrid_edge_top = packed_top;
`else
    interface hybrid_edge_top = hybrid_interconnect.edges.top;
`endif
`ifdef HYBRID_PSG_TILES
    interface hybrid_edge_bottom = packed_bottom;
`else
    interface hybrid_edge_bottom = hybrid_interconnect.edges.bottom;
`endif
`else
    interface data_edge_left   = vc_interconnect.data_edge_left;
    interface data_edge_right  = vc_interconnect.data_edge_right;
    interface data_edge_top    = vc_interconnect.data_edge_top;
    interface data_edge_bottom = vc_interconnect.data_edge_bottom;
    interface credit_edge_left   = vc_interconnect.credit_edge_left;
    interface credit_edge_right  = vc_interconnect.credit_edge_right;
    interface credit_edge_top    = vc_interconnect.credit_edge_top;
    interface credit_edge_bottom = vc_interconnect.credit_edge_bottom;
`endif

    method Bool is_initialized = location_set;

    method Action set_spill_origin(PMUCoord x, PMUCoord y, Bit#(4) peers);
        noc_mesh.set_origin(x, y);
        rg_spill_origin_x <= x;
        rg_spill_origin_y <= y;
        // Lane side order to PMUDir bits {E, W, S, N}.
        Bit#(4) dirs = {peers[1], peers[0], peers[2], peers[3]};
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1)
            spill_units[e].set_spill_origin(x, y, spill_cross_flags(e) & (localEndpoint(e) ? dirs : '1));
    endmethod
    interface spill_edge_left = spill_lefts;
    interface spill_edge_right = spill_rights;
    interface spill_edge_top = spill_tops;
    interface spill_edge_bottom = spill_bottoms;

    method Bool is_any_active = rg_act_inject || rg_act_egress_io || rg_act_egress_pmu
                             || rg_act_egress_mmu || rg_act_egress_cu;

    method Action print_all_pmu_stats();
        for (Integer e = 0; e < valueOf(NUM_SPILL_ENDPOINTS); e = e + 1) begin
            spill_units[e].print_pmu_stats();
            UInt#(64) sends=noc_data_sends[e];
`ifdef DAM_SPLIT_LOWER
            if(!localEndpoint(e)) sends=remote_exports[layout_endpoint_export_slot(e)].data_sends;
`endif
            $display("NEIGHBOR_TRAFFIC {\"x\":%0d,\"y\":%0d,\"neighbor_data_tiles\":%0d}",
                rg_spill_origin_x + fromInteger(spill_x(e)), rg_spill_origin_y + fromInteger(spill_y(e)),
                sends);
        end
    endmethod

`ifdef USE_CACHE_MEMORY
`ifndef CACHE_LOCAL_L2
    // Forwarded untouched. The node does not arbitrate between its own PMUs:
    // mkL2Subsystem's round-robin mux already does that for all of them, and
    // duplicating it per node would make arbitration depend on the partition.
    interface pmu_toL2 = pmu_toL2_vec;
`endif
`endif
`ifdef OFFCHIP_EXTERNAL_POOL
`ifdef DAM_PHASED_READS
    method offchip_read_phases = readVReg(oc_rd_phase);
    method Action offchip_grant_phases(Vector#(NUM_IO, Bit#(8)) phases);
        for (Integer i=0; i<valueOf(NUM_IO); i=i+1) ext_rd_phase[i] <= phases[i];
    endmethod
`endif
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_read_wants;
        Bit#(OFFCHIP_HUB_MAX_CLIENTS) w = 0;
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1)
            w[j] = pack(readReg(oc_rd_want[j]));
        return w;
    endmethod
    method Bit#(OFFCHIP_HUB_MAX_CLIENTS) offchip_write_wants;
        Bit#(OFFCHIP_HUB_MAX_CLIENTS) w = 0;
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1)
            w[j] = pack(readReg(oc_wr_want[j]));
        return w;
    endmethod
    method Action offchip_grants(Bit#(OFFCHIP_HUB_MAX_CLIENTS) reads,
                                 Bit#(OFFCHIP_HUB_MAX_CLIENTS) writes);
        for (Integer j = 0; j < valueOf(OFFCHIP_HUB_MAX_CLIENTS); j = j + 1) begin
            ext_rd_grant[j] <= unpack(reads[j]);
            ext_wr_grant[j] <= unpack(writes[j]);
        end
    endmethod
`endif


endmodule

`ifndef DAM_SPLIT_LOWER
// [timeout_minutes=0.00001]
module mkModernHeteroSystemTest (Empty);

    ModernHeteroSystem sys <- mkModernHeteroSystem(0, 0);
    rule initialize_location (!sys.is_initialized);
        sys.set_location(0, 0);
    endrule

    Reg#(Bool) rg_executing <- mkReg(False);
    Reg#(UInt#(32)) rg_cycle <- mkReg(0);
    Reg#(UInt#(32)) rg_idle_cycles <- mkReg(0);
    UInt#(32) deadlock_threshold = 5000;
    UInt#(32) status_interval = 10000;

    Bool all_done = sys.is_finished;

    rule count_cycles;
        rg_cycle <= rg_cycle + 1;
    endrule

    rule periodic_status if (rg_executing && !all_done && rg_cycle % status_interval == 0);
        $display("STATUS cycle %0d: finished=%b", rg_cycle, all_done);
    endrule

    rule deadlock_watchdog if (rg_executing && !all_done);
        if (sys.is_any_active)
            rg_idle_cycles <= 0;
        else
            rg_idle_cycles <= rg_idle_cycles + 1;

        // if (rg_idle_cycles >= deadlock_threshold) begin
        //     $display("DEADLOCK DETECTED at cycle %0d: %0d consecutive cycles with no interconnect activity",
        //              rg_cycle, rg_idle_cycles);
        //     $display("  sched_io.is_finished:      %b", sys.sched_io.is_finished);
        //     $display("  sched_compute.is_finished:  %b", sys.sched_compute.is_finished);
        //     $display("  sched_matmul.is_finished:   %b", sys.sched_matmul.is_finished);
        //     $display("  sched_pmu.is_finished:      %b", sys.sched_pmu.is_finished);
        //     $finish(1);
        // end
    endrule

    mkAutoFSM(seq
        while (sys.decoder.hasMore) action
            let cfg <- sys.decoder.readInstruction();
            sys.write_config(cfg);
        endaction

        action
            sys.start();
            rg_executing <= True;
        endaction

        await(all_done);

        repeat (1000) noAction;

`ifndef SYNTHESIS
        action
            sys.print_all_pmu_stats();
        endaction
`endif

        $display("Test complete at cycle %0d", rg_cycle);

        $finish(0);
    endseq);

endmodule

`endif // DAM_SPLIT_LOWER standalone test excluded
`endif
