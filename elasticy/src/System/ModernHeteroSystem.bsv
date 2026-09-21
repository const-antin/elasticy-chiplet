import Interconnect::*;
`ifndef HYBRID_VC
import VCInterconnect::*;
`endif
import NeighborInterconnect::*;
import Types::*;
import InterconnectTypes::*;
import Vector::*;
import BuildVector::*;
import FIFOF::*;
import Configs::*;
import Reconfigurable_COMPUTE_DIRECT::*;
import Reconfigurable_MATMUL_0PRE_0POST::*;
import Reconfigurable_PMU_3META_COMPUTE::*;
import Reconfigurable_IO_3META::*;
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
    HybridSystemFabric hybrid_interconnect <- mkHybridSystemFabric(Location{x:truncate(x_off),y:truncate(y_off)});
`else
    VCInterconnectIfc#(HETERO_IC_WIDTH, HETERO_IC_HEIGHT, NUM_PORTS) vc_interconnect <- mkVCInterconnect_ModernHeteroSystem(x_off, y_off);
`endif
    NeighborInterconnectIfc#(NUM_PMUS_X, NUM_PMUS_Y) neighbor_interconnect <- mkNeighborInterconnect_PMUGrid;
    InstructionDecoder#(AnyGroupConfig, NUM_MAX_INSTRUCTIONS) instruction_decoder <- mkInstructionDecoder;

    Reg#(Bool) rg_act_inject <- mkDReg(False);
    Reg#(Bool) rg_act_egress_io <- mkDReg(False);
    Reg#(Bool) rg_act_egress_pmu <- mkDReg(False);
    Reg#(Bool) rg_act_egress_mmu <- mkDReg(False);
    Reg#(Bool) rg_act_egress_cu <- mkDReg(False);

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

    // IO units (off-chip credit client ids 0 .. n_io-1)
    Vector#(NUM_IO, ReconfigurableIO_3META) io_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) begin
        io_units[i] <- mkReconfigurableIO_3META(Location { x: abs_x(to_xloc(io_x(fromInteger(i)))), y: abs_y(to_yloc(io_y(fromInteger(i)))) });
    end

    // CU (Compute) units
    Vector#(NUM_CU, ReconfigurableCOMPUTE_DIRECT) compute_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) begin
        compute_units[i] <- mkReconfigurableCOMPUTE_DIRECT(Location { x: abs_x(to_xloc(cu_x(fromInteger(i)))), y: abs_y(to_yloc(cu_y(fromInteger(i)))) });
    end

    // MMU (Matmul) units
    Vector#(NUM_MMU, ReconfigurableMATMUL_0PRE_0POST) matmul_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_MMU); i = i + 1) begin
        matmul_units[i] <- mkReconfigurableMATMUL_0PRE_0POST(Location { x: abs_x(to_xloc(mmu_x(fromInteger(i)))), y: abs_y(to_yloc(mmu_y(fromInteger(i)))) });
    end

    // PMU units
    Vector#(NUM_PMU, ReconfigurablePMU_3META_COMPUTE) pmu_units = newVector;
    for (Integer i = 0; i < valueOf(NUM_PMU); i = i + 1) begin
        Integer npx = valueOf(NUM_PMUS_X);
        Integer nx_i = i % npx;
        Integer ny_i = i / npx;
        Bool has_n = ny_i < valueOf(NUM_PMUS_Y) - 1;
        Bool has_s = ny_i > 0;
        Bool has_w = nx_i > 0;
        Bool has_e = nx_i < valueOf(NUM_PMUS_X) - 1;
        Vector#(NUM_DIRS, Bool) nflags = newVector;
        nflags[0] = has_n; nflags[1] = has_s; nflags[2] = has_w; nflags[3] = has_e;
        pmu_units[i] <- mkReconfigurablePMU_3META_COMPUTE(
            Location { x: abs_x(to_xloc(pmu_gx(fromInteger(i)))), y: abs_y(to_yloc(pmu_gy(fromInteger(i)))) },
            Location { x: fromInteger(nx_i), y: fromInteger(ny_i) },
            pack(nflags)
        );
    end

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
`ifdef HYBRID_VC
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
    // Wire PMU neighbor ports into the neighbor interconnect.
    // NOTE: NUM_PMU (actual unit count) can be smaller than NUM_PMUS_X*NUM_PMUS_Y (the
    // conceptual full grid the neighbor/BFS fabrics are sized for -- pre-existing since the
    // grid was downsized for faster iteration ahead of this decentralization plan). Guard
    // every pmu_units[] access by the real vector bound; grid cells beyond NUM_PMU simply
    // have no unit to wire and are left unconnected.
    for (Integer grid_y = 0; grid_y < fromInteger(valueOf(NUM_PMUS_Y)); grid_y = grid_y + 1) begin
        for (Integer grid_x = 0; grid_x < fromInteger(valueOf(NUM_PMUS_X)); grid_x = grid_x + 1) begin
            Integer idx = grid_y * valueOf(NUM_PMUS_X) + grid_x;
            if (idx < valueOf(NUM_PMU)) begin
                mkConnection(pmu_units[idx].neighbor_out, neighbor_interconnect.recv[grid_y][grid_x]);
                mkConnection(pmu_units[idx].neighbor_in,  neighbor_interconnect.get[grid_y][grid_x]);
            end
        end
    end

    // Wire BFS channels between adjacent PMU units (same NUM_PMU-vs-grid guard as above).
    for (Integer gy = 0; gy < fromInteger(valueOf(NUM_PMUS_Y)); gy = gy + 1) begin
        for (Integer gx = 0; gx < fromInteger(valueOf(NUM_PMUS_X)); gx = gx + 1) begin
            Integer idx = gy * valueOf(NUM_PMUS_X) + gx;
            if (idx < valueOf(NUM_PMU)) begin
                if (gx + 1 < fromInteger(valueOf(NUM_PMUS_X))) begin
                    Integer n_idx = gy * valueOf(NUM_PMUS_X) + (gx + 1);
                    if (n_idx < valueOf(NUM_PMU)) begin
                        mkConnection(pmu_units[idx].bfs_out_req_space[3], pmu_units[n_idx].bfs_in_req_space[2]);
                        mkConnection(pmu_units[n_idx].bfs_out_req_space[2], pmu_units[idx].bfs_in_req_space[3]);
                        mkConnection(pmu_units[idx].bfs_out_rsp_space[3], pmu_units[n_idx].bfs_in_rsp_space[2]);
                        mkConnection(pmu_units[n_idx].bfs_out_rsp_space[2], pmu_units[idx].bfs_in_rsp_space[3]);
                        mkConnection(pmu_units[idx].bfs_out_dealloc[3], pmu_units[n_idx].bfs_in_dealloc[2]);
                        mkConnection(pmu_units[n_idx].bfs_out_dealloc[2], pmu_units[idx].bfs_in_dealloc[3]);
                        mkConnection(pmu_units[idx].bfs_out_upd[3], pmu_units[n_idx].bfs_in_upd[2]);
                        mkConnection(pmu_units[n_idx].bfs_out_upd[2], pmu_units[idx].bfs_in_upd[3]);
                        mkConnection(pmu_units[idx].bfs_out_req_data[3], pmu_units[n_idx].bfs_in_req_data[2]);
                        mkConnection(pmu_units[n_idx].bfs_out_req_data[2], pmu_units[idx].bfs_in_req_data[3]);
                    end
                end
                if (gy + 1 < fromInteger(valueOf(NUM_PMUS_Y))) begin
                    Integer n_idx = (gy + 1) * valueOf(NUM_PMUS_X) + gx;
                    if (n_idx < valueOf(NUM_PMU)) begin
                        mkConnection(pmu_units[idx].bfs_out_req_space[0], pmu_units[n_idx].bfs_in_req_space[1]);
                        mkConnection(pmu_units[n_idx].bfs_out_req_space[1], pmu_units[idx].bfs_in_req_space[0]);
                        mkConnection(pmu_units[idx].bfs_out_rsp_space[0], pmu_units[n_idx].bfs_in_rsp_space[1]);
                        mkConnection(pmu_units[n_idx].bfs_out_rsp_space[1], pmu_units[idx].bfs_in_rsp_space[0]);
                        mkConnection(pmu_units[idx].bfs_out_dealloc[0], pmu_units[n_idx].bfs_in_dealloc[1]);
                        mkConnection(pmu_units[n_idx].bfs_out_dealloc[1], pmu_units[idx].bfs_in_dealloc[0]);
                        mkConnection(pmu_units[idx].bfs_out_upd[0], pmu_units[n_idx].bfs_in_upd[1]);
                        mkConnection(pmu_units[n_idx].bfs_out_upd[1], pmu_units[idx].bfs_in_upd[0]);
                        mkConnection(pmu_units[idx].bfs_out_req_data[0], pmu_units[n_idx].bfs_in_req_data[1]);
                        mkConnection(pmu_units[n_idx].bfs_out_req_data[1], pmu_units[idx].bfs_in_req_data[0]);
                    end
                end
            end
        end
    end

    // PMU NoC: shared bus with per-destination delivery
    FIFOF#(PMUNocBits) noc_bus <- mkSizedFIFOF(16);
    Vector#(TMul#(NUM_PMUS_X, NUM_PMUS_Y), FIFOF#(PMUNocBits)) noc_dst <- replicateM(mkSizedFIFOF(8));

    for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1) begin
        mkConnection(toGet(noc_dst[i]), pmu_units[i].bfs_noc_in);
        rule noc_src;
            let b <- pmu_units[i].bfs_noc_out.get();
            noc_bus.enq(b);
        endrule
    end

    rule noc_deliver (noc_bus.notEmpty);
        PMUNocMsg msg = unpack(noc_bus.first);
        UInt#(8) idx = extend(msg.hdr.target_y) * fromInteger(valueOf(NUM_PMUS_X)) + extend(msg.hdr.target_x);
        if (noc_dst[idx].notFull) begin
            noc_bus.deq;
            noc_dst[idx].enq(noc_bus.first);
        end
    endrule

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
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                io_bridges[i][p].set_location(loc);
        end
        for (Integer i=0; i<valueOf(NUM_CU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(cu_x(i)), y: truncate(y) + to_yloc(cu_y(i)) };
            compute_units[i].set_location(loc);
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                cu_bridges[i][p].set_location(loc);
        end
        for (Integer i=0; i<valueOf(NUM_MMU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(mmu_x(i)), y: truncate(y) + to_yloc(mmu_y(i)) };
            matmul_units[i].set_location(loc);
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                mmu_bridges[i][p].set_location(loc);
        end
        for (Integer i=0; i<valueOf(NUM_PMU); i=i+1) begin
            Location loc = Location { x: truncate(x) + to_xloc(pmu_gx(fromInteger(i))), y: truncate(y) + to_yloc(pmu_gy(fromInteger(i))) };
            pmu_units[i].set_location(loc);
            for (Integer p=0; p<valueOf(NUM_PORTS); p=p+1)
                pmu_bridges[i][p].set_location(loc);
        end
      endaction
    endfunction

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
                for (Integer i = 0; i < valueOf(NUM_IO); i = i + 1) io_units[i].write_config(c, c.ready);
            tagged Tag_COMPUTE_DIRECT .c:
                for (Integer i = 0; i < valueOf(NUM_CU); i = i + 1) compute_units[i].write_config(c, c.ready);
            tagged Tag_MATMUL_0PRE_0POST .c:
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

    method Bool is_any_active = rg_act_inject || rg_act_egress_io || rg_act_egress_pmu
                             || rg_act_egress_mmu || rg_act_egress_cu;

    method Action print_all_pmu_stats();
        for (Integer i = 0; i < fromInteger(valueOf(NUM_PMU)); i = i + 1)
            pmu_units[i].print_pmu_stats();
    endmethod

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
